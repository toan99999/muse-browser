#!/bin/sh
# export-engine.sh — B.1: Đóng gói objdir exact-hit thành Prebuilt Engine.
#
# Tạo trong $OUT (mặc định dist/engine-export):
#   gecko-prebuilt-<ENGINE_ID>.tar.zst   (dist/ chưa strip, default-theme/, manifest, checksums)
#   gecko-debug-<ENGINE_ID>.tar.zst      (XUL gốc + thông tin UUID/symbol — RIÊNG)
#   manifest.json                        (metadata đầy đủ, gồm sha256 từng tarball)
#   checksums.sha256                     (sha256 của mọi file BÊN TRONG gói prebuilt)
#
# ĐIỀU KIỆN BẮT BUỘC TRƯỚC KHI PUBLISH (script tự kiểm tra, thiếu là exit 1):
#   1. Nguồn objdir là build HOÀN CHỈNH, không phải partial cache: bắt buộc
#      có dist/bin/XUL + dist/include/ErrorList.h (đã materialize symlink)
#      + ít nhất 1 .dylib + headers thật trong dist/include.
#   2. Đối chiếu Gecko commit / patch set / cấu hình / toolchain: ENGINE_ID
#      được tính lại bằng tools/release/engine-id.sh và phải khớp --engine-id
#      (nếu truyền vào); manifest.json ghi lại toàn bộ các đầu vào này.
#   3. Symlink được materialize (-L) để artifact độc lập với objdir gốc.
#   4. dist/bin CHƯA strip — script KHÔNG strip gì cả; XUL trong gói là
#      binary gốc. (Strip chỉ xảy ra ở B.5, trong AddGecko.sh, trên bản copy.)
#
# Script này CHỈ đóng gói, KHÔNG publish. Publish do workflow chuyên biệt
# .github/workflows/publish-engine.yml thực hiện (gh release create
# Published Pre-release, tag engine-<ENGINE_ID>).
#
# Cách dùng (trên runner macOS sau khi restore objdir exact-hit):
#   tools/release/export-engine.sh --variant standard \
#       --build-args '' [--engine-id <id>]
#
# ĐÃ XÁC MINH (dry-run #4/#5/#6):
#   - zstd có sẵn qua brew tại /opt/homebrew/bin/zstd (v1.6.0); NHƯNG
#     `tar -I zstd` / `tar --zstd` đều fail ("Couldn't open zstd") dù
#     zstd có trên PATH — script dùng dạng pipe + đường dẫn tuyệt đối.
#   - Kích thước tarball so với giới hạn 2 GiB/asset của GitHub Releases
#     (chưa có objdir thật để đo — script in kích thước ra để đối chiếu).
#   - Chưa có dSYM đầy đủ của XUL: gói debug chỉ bảo toàn binary gốc chưa
#     strip + UUID/sha256. KHÔNG gọi binary chưa strip là dSYM.
set -eu

VARIANT="standard"
BUILD_ARGS=""
ENGINE_ID=""
OBJDIR=""
GECKO_DIR=""
OUT_DIR=""
DEFAULT_THEME_DIR=""

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
ROOT_DIR="$(CDPATH= cd -- "$SCRIPT_DIR/../.." && pwd)"

while [ $# -gt 0 ]; do
	case "$1" in
		--variant) VARIANT="$2"; shift 2 ;;
		--build-args) BUILD_ARGS="$2"; shift 2 ;;
		--engine-id) ENGINE_ID="$2"; shift 2 ;;
		--objdir) OBJDIR="$2"; shift 2 ;;
		--gecko-dir) GECKO_DIR="$2"; shift 2 ;;
		--out) OUT_DIR="$2"; shift 2 ;;
		--default-theme-dir) DEFAULT_THEME_DIR="$2"; shift 2 ;;
		*) echo "export-engine.sh: tham số lạ: $1" >&2; exit 2 ;;
	esac
done

[ -n "$OBJDIR" ] || OBJDIR="$ROOT_DIR/engine/firefox/obj-aarch64-apple-ios"
[ -n "$GECKO_DIR" ] || GECKO_DIR="$ROOT_DIR/engine/firefox"
[ -n "$OUT_DIR" ] || OUT_DIR="$ROOT_DIR/dist/engine-export"
if [ -z "$BUILD_ARGS" ]; then
	case "$VARIANT" in
		nojemalloc) BUILD_ARGS="--disable-jemalloc" ;;
		*) BUILD_ARGS="" ;;
	esac
fi

# sha256 di động (macOS: shasum; Linux: sha256sum).
sha256_file() {
	if command -v sha256sum >/dev/null 2>&1; then
		sha256sum "$1" | cut -d ' ' -f 1
	else
		shasum -a 256 "$1" | cut -d ' ' -f 1
	fi
}

command -v python3 >/dev/null 2>&1 || { echo "export-engine.sh: thiếu python3" >&2; exit 1; }
# zstd: phân giải đường dẫn TUYỆT ĐỐI một lần, dùng cho cả nén (§5) và
# kiểm tra lại (§6). `tar -I zstd` / `tar --zstd` đã fail 3 lần trên
# runner này (dry-run #4/#5/#6: "tar: Couldn't open zstd") dù `command -v
# zstd` tìm thấy /opt/homebrew/bin/zstd và `zstd --version` chạy được —
# tar tự exec zstd qua execvp không mở được; shell exec trực tiếp bằng
# đường dẫn tuyệt đối thì chắc chắn. Dạng pipe này cũng là dạng script
# MuSe đã chạy thành công (publish run #4).
ZSTD_BIN="$(command -v zstd 2>/dev/null || echo /opt/homebrew/bin/zstd)"
if [ ! -x "$ZSTD_BIN" ]; then
	echo "export-engine.sh: không tìm thấy zstd (cần brew install zstd)" >&2
	exit 1
fi

# --- 1. Kiểm tra objdir HOÀN CHỈNH (không phải partial cache) ---
[ -f "$OBJDIR/dist/bin/XUL" ] || {
	echo "export-engine.sh: THIẾU $OBJDIR/dist/bin/XUL — objdir chưa build xong hoặc là partial cache. DỪNG." >&2
	exit 1
}
# ErrorList.h là header sinh ra trong quá trình build; test -f đi theo symlink.
[ -f "$OBJDIR/dist/include/ErrorList.h" ] || {
	echo "export-engine.sh: THIẾU $OBJDIR/dist/include/ErrorList.h — dist/include chưa đầy đủ (lỗi từng gặp ở run #5: cache dist-only thiếu header). DỪNG." >&2
	exit 1
}
DYLIB_COUNT="$(find "$OBJDIR/dist/bin" -maxdepth 1 -name '*.dylib' | wc -l | tr -d ' ')"
[ "$DYLIB_COUNT" -gt 0 ] || { echo "export-engine.sh: dist/bin không có .dylib nào." >&2; exit 1; }
HEADER_COUNT="$(find "$OBJDIR/dist/include" -type f | wc -l | tr -d ' ')"
[ "$HEADER_COUNT" -gt 0 ] || { echo "export-engine.sh: dist/include không có file header nào." >&2; exit 1; }
echo "Objdir OK: XUL + ErrorList.h + $DYLIB_COUNT dylib + $HEADER_COUNT file trong dist/include."

# --- 2. Đối chiếu ENGINE_ID ---
COMPUTED="$(sh "$SCRIPT_DIR/engine-id.sh" --variant "$VARIANT" --build-args "$BUILD_ARGS")"
COMPUTED_ID="$(printf '%s\n' "$COMPUTED" | sed -n 's/^ENGINE_ID=//p')"
COMPUTED_FULL="$(printf '%s\n' "$COMPUTED" | sed -n 's/^ENGINE_ID_FULL=//p')"
COMPUTED_GECKO="$(printf '%s\n' "$COMPUTED" | sed -n 's/^GECKO_COMMIT=//p')"
if [ -n "$ENGINE_ID" ] && [ "$ENGINE_ID" != "$COMPUTED_ID" ]; then
	echo "export-engine.sh: --engine-id ($ENGINE_ID) KHÔNG KHỚP engine-id.sh tính lại ($COMPUTED_ID). DỪNG — không gán ENGINE_ID cho objdir lạ." >&2
	exit 1
fi
ENGINE_ID="$COMPUTED_ID"
ENGINE_ID_FULL="$COMPUTED_FULL"

RELEASE_TAG="$(tr -d '\000\r' < "$ROOT_DIR/engine/release.txt" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
GECKO_COMMIT="$(git -C "$GECKO_DIR" rev-parse HEAD 2>/dev/null || echo "unknown")"
# Đối chiếu: commit của checkout local phải khớp commit trong fingerprint
# (update-gecko.sh checkout đúng tag). Lệch là dừng — objdir không thuộc
# về Gecko revision mà ENGINE_ID đang fingerprint.
if [ "$GECKO_COMMIT" != "unknown" ] && [ "$GECKO_COMMIT" != "$COMPUTED_GECKO" ]; then
	echo "export-engine.sh: checkout local ($GECKO_COMMIT) KHÔNG KHỚP Gecko commit trong fingerprint ($COMPUTED_GECKO). DỪNG." >&2
	exit 1
fi
PATCHES_HASH="$(
	{
		cd "$ROOT_DIR/patches" && find . -type f | sort | while IFS= read -r f; do
			echo "$(sha256_file "$f")  $f"
		done
	} | { if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi; } | cut -d ' ' -f 1
)"
if command -v rustc >/dev/null 2>&1; then
	RUSTC_VER="$(rustc -Vv 2>/dev/null | tr '\n' ';')"
else
	RUSTC_VER="unknown"
fi
if command -v clang >/dev/null 2>&1; then
	CLANG_VER="$(clang --version 2>/dev/null | head -n 1)"
else
	CLANG_VER="unknown"
fi
if command -v xcodebuild >/dev/null 2>&1; then
	XCODE_VER="$(xcodebuild -version 2>/dev/null | tr '\n' ';')"
else
	XCODE_VER="xcode-27.2-pinned"
fi

# F2 (2026-12-07): probe Clang bootstrap thật (~/.mozbuild) — Clang hiệu
# dụng của Gecko build đến từ bootstrap, không phải clang trên PATH (brew
# llvm). Chỉ ghi bằng chứng vào log + manifest; KHÔNG đổi ENGINE_ID
# (formula B không chứa Clang).
if [ -x "$HOME/.mozbuild/clang/bin/clang" ]; then
	BOOTSTRAP_CLANG_VER="$("$HOME/.mozbuild/clang/bin/clang" --version 2>/dev/null | head -n 1)"
else
	BOOTSTRAP_CLANG_VER="not-found"
fi
BOOTSTRAP_CLANG_PATH="$(command -v clang 2>/dev/null || echo "not-found")"
echo "Bootstrap Clang: $BOOTSTRAP_CLANG_VER (path clang: $BOOTSTRAP_CLANG_PATH; PATH clang: $CLANG_VER)"

# --- default-theme: lấy từ source Gecko (vòng đầu giữ BÊN NGOÀI omni.ja) ---
if [ -z "$DEFAULT_THEME_DIR" ]; then
	DEFAULT_THEME_DIR="$GECKO_DIR/toolkit/mozapps/extensions/default-theme"
fi
[ -d "$DEFAULT_THEME_DIR" ] || {
	echo "export-engine.sh: không tìm thấy default-theme tại $DEFAULT_THEME_DIR" >&2
	exit 1
}

# --- Giấy phép: ghi kèm nếu có trong source checkout; thiếu thì ghi chú, không fail ---
LICENSE_NOTE="licenses: not found in source checkout"
LICENSE_FILES=""
for lic in LICENSE LICENSE.txt MPL-2.0.txt; do
	if [ -f "$GECKO_DIR/$lic" ]; then
		LICENSE_FILES="$LICENSE_FILES $lic"
	fi
done
[ -n "$LICENSE_FILES" ] && LICENSE_NOTE="licenses included:$LICENSE_FILES"

# --- 3. Stage thư mục gói (materialize symlink ở dist/include bằng cp -RL) ---
WORK_TMP="$(mktemp -d)"
trap 'rm -rf "$WORK_TMP"' EXIT
PKG_DIR="gecko-prebuilt-$ENGINE_ID"
STAGE="$WORK_TMP/$PKG_DIR"
mkdir -p "$STAGE/dist" "$OUT_DIR"

cp -RL "$OBJDIR/dist/include" "$STAGE/dist/include"
# dist/bin giữ nguyên binary gốc, CHƯA strip (cp -R, không -L ép buộc ngoài symlink vốn có).
cp -RL "$OBJDIR/dist/bin" "$STAGE/dist/bin"
cp -R "$DEFAULT_THEME_DIR" "$STAGE/default-theme"

# --- mozpack-tools: bộ công cụ đóng gói omni.ja (B.6) của ĐÚNG Gecko revision ---
# (Bổ sung khi tổng hợp gói — track ChatGPT thiếu phần này, track MuSe đã có.
# CHƯA XÁC MINH tập file mozpack tối thiểu cho 161.0.1; thiếu thì cảnh báo +
# ghi vào manifest, stage-omnijar.py sẽ fail rõ ràng thay vì lặng lẽ dùng
# mozpack khác.)
MOZPACK_SRC="$GECKO_DIR/python/mozbuild/mozpack"
MOZPACK_INCLUDED="false"
if [ -d "$MOZPACK_SRC" ]; then
	mkdir -p "$STAGE/mozpack-tools"
	cp -R "$MOZPACK_SRC" "$STAGE/mozpack-tools/mozpack"
	MOZPACK_INCLUDED="true"
else
	echo "WARNING: mozpack not found at $MOZPACK_SRC — B.6 cannot run from this prebuilt until verified." >&2
fi
mkdir -p "$STAGE/licenses"
for lic in $LICENSE_FILES; do
	cp "$GECKO_DIR/$lic" "$STAGE/licenses/" 2>/dev/null || true
done

# checksums.sha256 — sha256 của mọi file BÊN TRONG gói prebuilt.
# (Loại chính file checksums.sha256 ra — redirect tạo file trước khi find
# chạy, nếu không nó sẽ tự liệt kê chính mình và self-check luôn fail.)
if command -v sha256sum >/dev/null 2>&1; then
	(cd "$STAGE" && find . -type f ! -name checksums.sha256 -exec sha256sum {} + | sort -k 2 > "$STAGE/checksums.sha256")
else
	(cd "$STAGE" && find . -type f ! -name checksums.sha256 -exec shasum -a 256 {} + | sort -k 2 > "$STAGE/checksums.sha256")
fi
(cd "$STAGE" && { if command -v sha256sum >/dev/null 2>&1; then sha256sum -c checksums.sha256; else shasum -a 256 -c checksums.sha256; fi; } >/dev/null) || {
	echo "export-engine.sh: tự kiểm tra checksums.sha256 THẤT BẠI." >&2; exit 1
}

# --- 4. Gói debug RIÊNG: XUL gốc + UUID/sha256 (không phải dSYM đầy đủ) ---
DEBUG_DIR="gecko-debug-$ENGINE_ID"
DSTAGE="$WORK_TMP/$DEBUG_DIR"
mkdir -p "$DSTAGE/bin"
cp "$OBJDIR/dist/bin/XUL" "$DSTAGE/bin/XUL"
XUL_SHA="$(sha256_file "$OBJDIR/dist/bin/XUL")"
XUL_SIZE="$(wc -c < "$OBJDIR/dist/bin/XUL" | tr -d ' ')"
XUL_UUID="$(xcrun dwarfdump --uuid "$OBJDIR/dist/bin/XUL" 2>/dev/null | head -n 1 || echo "uuid-unknown")"
cat > "$DSTAGE/debug-manifest.json" <<EOF
{
  "engine_id": "$ENGINE_ID",
  "note": "Binary goc XUL chua strip + thong tin UUID/sha256. KHONG phai dSYM day du (xem GPT sign-off B.1).",
  "xul": {"sha256": "$XUL_SHA", "size_bytes": $XUL_SIZE, "uuid": "$XUL_UUID"},
  "gecko_commit": "$GECKO_COMMIT",
  "release_tag": "$RELEASE_TAG"
}
EOF

# --- 5. Nén .tar.zst ---
# Dạng pipe: tar ghi ra stdout, zstd (đường dẫn tuyệt đối $ZSTD_BIN) nén
# vào file .tmp. KHÔNG dùng `tar -I zstd` / `tar --zstd`: tar tự exec
# zstd đã fail 3 lần trên runner này (dry-run #4/#5/#6) dù zstd có trên
# PATH và chạy được — pipe qua shell thì chắc chắn (script MuSe dùng
# đúng dạng này và đã publish thành công run #4).
# Ghi ra file .tmp rồi mv khi xong để không để lại tarball rỗng khi lỗi.
compress_tar() {
	_src_dir="$1"
	_out="$2"
	# Dạng pipe y hệt script MuSe (đã publish thành công run #4):
	# tar ghi ra stdout, zstd (đường dẫn tuyệt đối) nén vào file .tmp.
	# set -e bắt lỗi zstd (lệnh cuối pipeline); lỗi tar (lệnh đầu) mà
	# zstd vẫn nén được phần dữ liệu partial sẽ bị §6 bắt (đọc lại +
	# đếm entry). Không dùng PIPESTATUS (bashism — /bin/sh trên Linux
	# là dash, sẽ lỗi "Bad substitution").
	tar -cf - -C "$WORK_TMP" "$_src_dir" | "$ZSTD_BIN" -19 --threads=0 -o "$_out.tmp"
	mv "$_out.tmp" "$_out"
}
PREBUILT_TAR="gecko-prebuilt-$ENGINE_ID.tar.zst"
DEBUG_TAR="gecko-debug-$ENGINE_ID.tar.zst"
compress_tar "$PKG_DIR" "$OUT_DIR/$PREBUILT_TAR" || exit 1
compress_tar "$DEBUG_DIR" "$OUT_DIR/$DEBUG_TAR" || exit 1

PREBUILT_SHA="$(sha256_file "$OUT_DIR/$PREBUILT_TAR")"
PREBUILT_SIZE="$(wc -c < "$OUT_DIR/$PREBUILT_TAR" | tr -d ' ')"
DEBUG_SHA="$(sha256_file "$OUT_DIR/$DEBUG_TAR")"
DEBUG_SIZE="$(wc -c < "$OUT_DIR/$DEBUG_TAR" | tr -d ' ')"
CREATED_UTC="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"

# manifest.json (ghi cả sha256 tarball để job tải về đối chiếu).
python3 - "$OUT_DIR/manifest.json" <<EOF
import json, sys
manifest = {
    "engine_id": "$ENGINE_ID",
    "engine_id_full": "$ENGINE_ID_FULL",
    "gecko_commit": "$GECKO_COMMIT",
    "release_tag": "$RELEASE_TAG",
    "patches_sha256": "$PATCHES_HASH",
    "variant": "$VARIANT",
    "build_args": "$BUILD_ARGS",
    "toolchain": {"rustc": "$RUSTC_VER", "clang": "$CLANG_VER", "xcode": "$XCODE_VER",
                  "clang_bootstrap": "$BOOTSTRAP_CLANG_VER", "clang_path": "$BOOTSTRAP_CLANG_PATH",
                  "clang_note": "clang_bootstrap = Clang tu ~/.mozbuild bootstrap (do luong bang probe F2); clang = clang tren PATH (brew llvm)"},
    "created_utc": "$CREATED_UTC",
    "completeness_checks": {
        "xul_present": True,
        "errorlist_h_present": True,
        "dylib_count": $DYLIB_COUNT,
        "header_count": $HEADER_COUNT,
        "default_theme_included": True,
        "mozpack_included": "$MOZPACK_INCLUDED" == "true",
        "dist_bin_stripped": False
    },
    "licenses_note": "$LICENSE_NOTE",
    "artifacts": {
        "$PREBUILT_TAR": {"sha256": "$PREBUILT_SHA", "size_bytes": $PREBUILT_SIZE},
        "$DEBUG_TAR": {"sha256": "$DEBUG_SHA", "size_bytes": $DEBUG_SIZE}
    },
    "source_repo": "toan99999/muse-browser"
}
with open(sys.argv[1], "w", encoding="utf-8") as f:
    json.dump(manifest, f, indent=2, sort_keys=True)
    f.write("\n")
EOF
cp "$STAGE/checksums.sha256" "$OUT_DIR/checksums.sha256"

# --- 6. Kiểm tra vòng tròn: giải nén lại và đếm entry ---
# Dùng pipe qua $ZSTD_BIN thay vì `tar -tf FILE` trực tiếp: libarchive
# trên runner này chưa chắc tự giải nén .zst được (cùng nguyên nhân
# tar -I fail — nó cũng cần exec zstd). Đặt pipeline trong `if` để
# set -e không thoát trước khi kịp báo lỗi; đếm entry để bắt tarball
# rỗng/cụt (tar fail giữa chừng mà zstd vẫn nén được phần partial).
# Ngưỡng tối thiểu theo từng gói (prebuilt có hàng nghìn file;
# debug chỉ có đúng 4 entry: thư mục gốc, bin/, bin/XUL,
# debug-manifest.json — dry-run #7 fail vì ngưỡng cũ 5 là sai).
verify_tarball() {
	_label="$1"; _file="$2"; _min="$3"
	if "$ZSTD_BIN" -dc "$_file" 2>/dev/null | tar -tf - > "$WORK_TMP/verify-$_label.txt" 2>/dev/null; then
		_count="$(wc -l < "$WORK_TMP/verify-$_label.txt" | tr -d ' ')"
		if [ -z "$_count" ] || [ "$_count" -lt "$_min" ]; then
			echo "export-engine.sh: tarball $_label không đọc lại được (entries: ${_count:-0}, cần ≥ $_min)." >&2; exit 1
		fi
	else
		echo "export-engine.sh: tarball $_label không đọc lại được." >&2; exit 1
	fi
}
verify_tarball "prebuilt" "$OUT_DIR/$PREBUILT_TAR" 100
verify_tarball "debug" "$OUT_DIR/$DEBUG_TAR" 4

echo "XONG. ENGINE_ID=$ENGINE_ID"
echo "  $OUT_DIR/$PREBUILT_TAR ($PREBUILT_SIZE byte, sha256 $PREBUILT_SHA)"
echo "  $OUT_DIR/$DEBUG_TAR ($DEBUG_SIZE byte, sha256 $DEBUG_SHA)"
echo "  $OUT_DIR/manifest.json + checksums.sha256"
echo "LƯU Ý: kiểm tra kích thước tarball so với giới hạn 2 GiB/asset của GitHub Releases trước khi publish."
