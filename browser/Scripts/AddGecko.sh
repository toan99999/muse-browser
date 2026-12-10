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

# B.5 — STRIP_GECKO_SYMBOLS (mặc định 0 = TẮT).
# Chỉ strip theo allowlist, ngay sau cp -fL và TRƯỚC vòng lặp codesign.
# Không strip toàn bộ wildcard: vòng lặp duyệt cả dylib đã có sẵn trong
# Frameworks, strip bừa có thể chạm tới thư viện ngoài Gecko.
# Allowlist (GPT phê duyệt, theo kết quả A.3: phía browser không có code
# nào đọc LC_SYMTAB; 3 chỗ dlsym đều là symbol hệ thống, strip -x không
# chạm dynamic symbol):
#   thử đầu tiên: XUL; thử sau: libGLESv2, libgkcodecs, libmozavcodec;
#   thử nếu giữ ML: libmozinference.
#   KHÔNG strip: libswift_Concurrency, Reynard, app extension, thư viện NSS.
# Kỳ vọng có điều kiện (chưa benchmark trên 0.24.2; thử nghiệm chạy trước
#   trên 0.24.2, chưa đo lại trên 0.24.3): giảm 8–11 MB TIPA.
# TIÊU CHÍ NGHIỆM THU (GPT yêu cầu, phải đo đủ trước khi bật mặc định):
#   1. Dung lượng: đo TIPA, XUL và symbol table trước/sau.
#   2. Metadata: bảo toàn các dữ liệu Mach-O cần thiết.
#   3. Chữ ký: kiểm tra binary đã sửa và kết quả ký sau strip.
#   4. TrollStore: cài mới và cập nhật thành công trên thiết bị thật.
#   5. JIT: hoạt động đúng khi duyệt web nặng.
#   6. WebExtensions: không lỗi hồi quy.
#   7. Crash reporting: có khả năng phân tích bằng artifact tương ứng
#      (dSYM / gói gecko-debug-<ENGINE_ID>).
# Chỉ bật mặc định sau khi người dùng chấp thuận thay đổi chính sách giữ
# symbol ngày 13/11/2026.
STRIP_GECKO_SYMBOLS="${STRIP_GECKO_SYMBOLS:-0}"
# T5 (10/12/2026): allowlist riêng (giống track ChatGPT) để lần thử đầu CHỈ
# strip XUL. Trước đây case cứng trong vòng lặp ký strip cả XUL + 4 dylib
# khi cờ bật (đó là phạm vi T6, không phải T5). T6 mở rộng bằng cách đặt
# STRIP_GECKO_ALLOWLIST="XUL libGLESv2.dylib libgkcodecs.dylib
# libmozavcodec.dylib libmozinference.dylib" — không sửa script.
STRIP_GECKO_ALLOWLIST="${STRIP_GECKO_ALLOWLIST:-XUL}"
if [ "${STRIP_GECKO_SYMBOLS}" = "1" ]; then
	stripped=0
	for strip_file in ${STRIP_GECKO_ALLOWLIST}; do
		if [ -f "${FRAMEWORKS_DIR}/${strip_file}" ]; then
			echo "AddGecko.sh: strip -x ${strip_file}"
			xcrun strip -x "${FRAMEWORKS_DIR}/${strip_file}" || { echo "AddGecko.sh: ERROR: strip failed for ${strip_file}"; exit 1; }
			stripped=$((stripped + 1))
		else
			echo "AddGecko.sh: ERROR: strip target missing: ${strip_file}"
			exit 1
		fi
	done
	if [ "${stripped}" = "0" ]; then
		echo "AddGecko.sh: ERROR: STRIP_GECKO_SYMBOLS=1 but nothing was stripped"
		exit 1
	fi
fi

for file in "${FRAMEWORKS_DIR}/XUL" "${FRAMEWORKS_DIR}/"*.dylib; do
	if [ -f "${file}" ]; then
		codesign --force --sign "${SIGN_IDENTITY}" --preserve-metadata=identifier,entitlements "${file}"
	fi
done

# copy the rest of the files, excluding the ones we already copied and the test files
# B.4: thêm --delete-excluded (chỉ scope trong ${GECKOVIEW_FW_FRAMEWORKS},
# trước bước chép default-theme) để dọn file cũ đã nằm trong thư mục đích
# nhưng nay thuộc diện exclude. Mở rộng --exclude theo kết quả A.3:
#   certutil, pk12util: 0 tham chiếu trong XUL — loại an toàn.
#   xpcshell (14 chuỗi, toàn text usage/test harness), pingsender (1 chuỗi
#   tên): file binary không chạy được trên iOS jailed — loại được.
#   .lldbinit, *.gtest, gmp-fake*, .mkdir.done: file test/debug — loại.
#   GIỮ plugin-container (1 tham chiếu tên tiến trình con, chưa chứng minh
#   xong) — KHÔNG đưa vào exclude.
# Kỳ vọng có điều kiện: giảm khoảng 0,15–0,30 MB TIPA (GPT hiệu chỉnh;
# 4 CLI đã nén trong TIPA 0.24.1 chỉ 130.821 byte).
rsync -pvtrlL --delete --delete-excluded \
	--exclude "XUL" --exclude "*.dylib" --exclude "Test*" --exclude "test_*" --exclude "*_unittest" \
	--exclude "certutil" --exclude "pk12util" --exclude "pingsender" --exclude "xpcshell" \
	--exclude ".lldbinit" --exclude "*.gtest" --exclude "gmp-fake*" --exclude ".mkdir.done" \
	"${GECKO_DIST_BIN}/" "${GECKOVIEW_FW_FRAMEWORKS}"

# B.6: chép runtime omni.ja đã stage vào GeckoView.framework/Frameworks/
# (chỉ khi file tồn tại; vòng thử đầu giữ default-theme/ BÊN NGOÀI omni.ja).
if [ -n "${OMNIJA_PATH}" ] && [ -f "${OMNIJA_PATH}" ]; then
	cp -fL "${OMNIJA_PATH}" "${GECKOVIEW_FW_FRAMEWORKS}/omni.ja"
fi

# default theme missing error fix
mkdir -p "${GECKOVIEW_FW_FRAMEWORKS}/default-theme"
cp -RfL "${DEFAULT_THEME_SRC}/" "${GECKOVIEW_FW_FRAMEWORKS}/default-theme/"
# B.4: grep -qF trước khi ghi để không nhân đôi dòng resource khi chạy lại
# trên cùng thư mục đích (GPT cảnh báo).
if ! grep -qF "resource default-theme file:default-theme/" "${GECKOVIEW_FW_FRAMEWORKS}/chrome.manifest" 2>/dev/null; then
	echo "resource default-theme file:default-theme/" >> "${GECKOVIEW_FW_FRAMEWORKS}/chrome.manifest"
fi

# sign the GeckoView.framework
codesign --force --sign "${SIGN_IDENTITY}" "${GECKOVIEW_FW}"
