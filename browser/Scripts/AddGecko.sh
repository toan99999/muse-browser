#!/bin/sh

set -eu

GECKO_DIST_BIN="${GECKO_DIST}/bin"
APP_BUNDLE="${TARGET_BUILD_DIR}/${WRAPPER_NAME}"
FRAMEWORKS_DIR="${APP_BUNDLE}/Frameworks"
GECKOVIEW_FW="${FRAMEWORKS_DIR}/GeckoView.framework"
GECKOVIEW_FW_FRAMEWORKS="${GECKOVIEW_FW}/Frameworks"

SIGN_IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:-}"
if [ "${CODE_SIGNING_ALLOWED:-YES}" = "NO" ] || [ -z "${SIGN_IDENTITY}" ]; then
	SIGN_IDENTITY=-
fi

# B.2: default-theme đọc từ thư mục Prebuilt trước (khi build app-only,
# GECKO_DIST trỏ vào engine/prebuilt/gecko-prebuilt-<ENGINE_ID>/dist nên
# ${GECKO_DIST}/../default-theme tồn tại). Nếu không có prebuilt thì rơi
# về đường dẫn source cũ trong engine/firefox.
if [ -d "${GECKO_DIST}/../default-theme" ]; then
	DEFAULT_THEME_SRC="${GECKO_DIST}/../default-theme"
else
	DEFAULT_THEME_SRC="${SRCROOT}/../engine/firefox/toolkit/mozapps/extensions/default-theme"
fi

# B.6: runtime omni.ja đã stage (nếu có). Build.yml chỉ đặt OMNIJA_PATH khi
# job stage-omnijar chạy thành công (opt-in); mặc định không có file này
# thì bước chép bên dưới bỏ qua, runtime giữ nguyên dạng file lẻ như cũ.
# U12: KHÔNG tự suy ra đường dẫn mặc định ${GECKO_DIST}/../omni.ja — một
# file omni.ja cũ nằm cạnh dist (prebuilt/objdir) sẽ bị chép nhầm ngay cả
# khi build_omnijar=false. Chỉ chép khi OMNIJA_PATH được đặt tường minh.
OMNIJA_PATH="${OMNIJA_PATH:-}"

mkdir -p "${FRAMEWORKS_DIR}"
mkdir -p "${GECKOVIEW_FW_FRAMEWORKS}"

# copy dylibs and XUL, then sign
cp -fL "${GECKO_DIST_BIN}/"*.dylib "${FRAMEWORKS_DIR}/"
cp -fL "${GECKO_DIST_BIN}/XUL" "${FRAMEWORKS_DIR}/XUL"

# QUY TẮC CỨNG MuSe (26/12/2026): CẤM STRIP.
# Bản 0.26.1 có strip T6 đã được chứng minh gây thoát app sau ~15 giây trên
# máy thật (iPhone 14, iOS 16.6 TrollStore); bản không strip ổn định.
# Từ chối cứng nếu có biến môi trường nào vô tình bật STRIP_GECKO_SYMBOLS=1.
STRIP_GECKO_SYMBOLS="${STRIP_GECKO_SYMBOLS:-0}"
if [ "${STRIP_GECKO_SYMBOLS}" != "0" ]; then
	echo "AddGecko.sh: ERROR: STRIP_GECKO_SYMBOLS=${STRIP_GECKO_SYMBOLS} bị chặn cứng trên MuSe (strip gây thoát app sau ~15s ở bản 0.26.1)." >&2
	exit 1
fi

# Giữ nguyên vòng codesign wildcard đã nghiệm thu (GPT review Phase 1:
# thu hẹp phạm vi ký nằm ngoài kế hoạch, không thêm biến số hồi quy).
for file in "${FRAMEWORKS_DIR}/XUL" "${FRAMEWORKS_DIR}/"*.dylib; do
	if [ -f "${file}" ]; then
		codesign --force --sign "${SIGN_IDENTITY}" --preserve-metadata=identifier,entitlements "${file}"
	fi
done

# copy the rest of the files, excluding the ones we already copied, test files,
# and dev-only sentinel `.purgecaches` (nếu lọt vào bundle read-only trên iOS,
# Gecko sẽ xóa startupCache/ScriptPreloader ở MỌI lần mở app).
# Bỏ cờ -v để không xả ~2.690 dòng log vào pipe của xcodebuild.
rsync -ptrlL --delete --delete-excluded \
	--exclude "XUL" --exclude "*.dylib" --exclude "Test*" --exclude "test_*" --exclude "*_unittest" \
	--exclude "certutil" --exclude "pk12util" --exclude "pingsender" --exclude "xpcshell" \
	--exclude ".lldbinit" --exclude "*.gtest" --exclude "gmp-fake*" --exclude ".mkdir.done" \
	--exclude ".purgecaches" \
	"${GECKO_DIST_BIN}/" "${GECKOVIEW_FW_FRAMEWORKS}"

# B.6/opt3test: omni.ja (opt-in qua OMNIJA_PATH tuong minh).
# OMNIJA_PATH dat ma file khong ton tai la FAIL CUNG (khong fallback
# am tham ban file le). Khi omni ON: default-theme nam TRONG jar
# (dang ky resource trong chrome.manifest noi bo), khong chep ban le
# va khong tao chrome.manifest le. Khi omni OFF: giu nguyen hanh vi
# opt2test (theme le + dong resource trong chrome.manifest le).
if [ -n "${OMNIJA_PATH}" ]; then
	if [ ! -f "${OMNIJA_PATH}" ]; then
		echo "AddGecko.sh: ERROR: OMNIJA_PATH=${OMNIJA_PATH} khong ton tai (omni.ja bat buoc khi da dat bien)." >&2
		exit 1
	fi
	cp -fL "${OMNIJA_PATH}" "${GECKOVIEW_FW_FRAMEWORKS}/omni.ja"
	# B4: xac minh omni.ja truoc khi xoa bat ky file le nao: entry bat
	# buoc (greprefs.js, chrome.manifest co resource default-theme,
	# default-theme/*) va SHA-256 tung entry khop file le tuong ung
	# (tru chrome.manifest da bo sung dong default-theme va
	# default-theme/* khong co ban le trong dist). Chi xoa dung cac
	# file le da xac minh nam trong jar, khong rm -rf theo danh sach
	# thu muc hardcode. defaults/pref/ duoc tao lai ben duoi cho
	# 00-muse-prefs.js (nam NGOAI omni.ja).
	OMNIJA_DEST="${GECKOVIEW_FW_FRAMEWORKS}/omni.ja" \
	GRE_DIR="${GECKOVIEW_FW_FRAMEWORKS}" python3 - <<'PYEOF'
import hashlib, os, sys, zipfile
gre = os.environ["GRE_DIR"]
omni = os.environ["OMNIJA_DEST"]
def fail(msg):
    print(f"AddGecko.sh: ERROR: omni.ja verify: {msg}", file=sys.stderr)
    sys.exit(1)
with zipfile.ZipFile(omni) as jar:
    names = [n for n in jar.namelist() if not n.endswith("/")]
    for required in ("greprefs.js", "chrome.manifest"):
        if required not in names:
            fail(f"missing {required}")
    if not any(n.startswith("default-theme/") for n in names):
        fail("missing default-theme/* entries")
    manifest = jar.read("chrome.manifest")
    if b"resource default-theme default-theme/" not in manifest:
        fail("chrome.manifest lacks resource default-theme line")
    verified_loose = []
    for name in names:
        if name == "chrome.manifest" or name.startswith("default-theme/"):
            continue
        loose = os.path.join(gre, name)
        if not os.path.isfile(loose):
            fail(f"entry {name} has no loose counterpart to verify")
        digest = hashlib.sha256()
        with open(loose, "rb") as f:
            for chunk in iter(lambda: f.read(1024 * 1024), b""):
                digest.update(chunk)
        if hashlib.sha256(jar.read(name)).hexdigest() != digest.hexdigest():
            fail(f"sha256 mismatch for {name}")
        verified_loose.append(loose)
for loose in verified_loose:
    os.remove(loose)
# chrome.manifest le khong con tac dung khi GRE omnijar nap (chi doc
# ban trong jar); xoa de khong tro toi file le da xoa.
loose_manifest = os.path.join(gre, "chrome.manifest")
if os.path.isfile(loose_manifest):
    os.remove(loose_manifest)
# Don thu muc rong con lai sau khi xoa file le da xac minh.
for dirpath, dirnames, filenames in os.walk(gre, topdown=False):
    if dirpath == gre:
        continue
    if not os.listdir(dirpath):
        os.rmdir(dirpath)
print(f"AddGecko.sh: omni.ja verified, removed {len(verified_loose)} loose duplicates.")
PYEOF
else
	# default theme missing error fix (omni OFF, hanh vi opt2test)
	mkdir -p "${GECKOVIEW_FW_FRAMEWORKS}/default-theme"
	cp -RfL "${DEFAULT_THEME_SRC}/" "${GECKOVIEW_FW_FRAMEWORKS}/default-theme/"
	# B.4: grep -qF truoc khi ghi de khong nhan doi dong resource.
	if ! grep -qF "resource default-theme file:default-theme/" "${GECKOVIEW_FW_FRAMEWORKS}/chrome.manifest" 2>/dev/null; then
		echo "resource default-theme file:default-theme/" >> "${GECKOVIEW_FW_FRAMEWORKS}/chrome.manifest"
	fi
fi

# Phase 2 opt2test (26/12/2026): chép pref riêng của MuSe vào
# defaults/pref/ SAU rsync --delete (rsync sẽ xóa file lạ trong đích) và
# TRƯỚC codesign cuối. File nguồn nằm ngoài patches/** và engine/**
# (browser/Configs/, SRCROOT = browser/) nên ENGINE_ID không đổi.
# Tên đích 00-muse-prefs.js: Gecko nạp defaults/pref/*.js theo thứ tự
# alphabet giảm dần (Z->A) sau greprefs.js (GPT đối chiếu source 162.0.2),
# nên 00- được nạp SAU mobile.js/PdfJsDefaultPrefs.js và thắng khi trùng
# pref; zz- sẽ ngược lại.
# Fail cứng nếu thiếu file nguồn: build thiếu prefs lặng lẽ còn tệ hơn
# build fail rõ ràng. defaults/pref/ đã có sẵn từ dist (mobile.js) nhưng
# mkdir -p cho chắc khi dist đổi layout.
MUSE_PREFS_SRC="${SRCROOT}/Configs/muse-prefs.js"
if [ ! -f "${MUSE_PREFS_SRC}" ]; then
	echo "AddGecko.sh: ERROR: không thấy ${MUSE_PREFS_SRC} (Phase 2 muse-prefs.js)." >&2
	exit 1
fi
mkdir -p "${GECKOVIEW_FW_FRAMEWORKS}/defaults/pref"
cp -f "${MUSE_PREFS_SRC}" "${GECKOVIEW_FW_FRAMEWORKS}/defaults/pref/00-muse-prefs.js"

# sign the GeckoView.framework
codesign --force --sign "${SIGN_IDENTITY}" "${GECKOVIEW_FW}"
