#!/bin/sh
# B.1 — Đóng gói objdir exact-hit thành prebuilt engine (chưa strip).
# Chạy trên runner macOS, từ repo đã checkout + objdir hoàn chỉnh.
# Script này CHỈ đóng gói, KHÔNG publish (publish do workflow
# .github/workflows/publish-engine.yml gọi `gh release create`).
#
# Điều kiện bắt buộc trước khi publish (GPT — script tự kiểm tra, fail
# nhanh nếu thiếu):
#   1. Nguồn objdir là build HOÀN CHỈNH, không phải partial cache:
#      - bắt buộc --require-exact-cache-hit: caller (publish workflow)
#        chỉ gọi script khi actions/cache/restore báo cache-hit=true trên
#        key exact (không phải restore-keys fallback).
#      - script kiểm tra nội dung tối thiểu: dist/bin/XUL tồn tại,
#        dist/include chứa ErrorList.h (bài học run #5: cache dist-only
#        thiếu header này), dist/bin không rỗng.
#   2. Đối chiếu Gecko commit / patch set / cấu hình / toolchain:
#      - ENGINE_ID được tính lại từ cùng công thức như resolve-engine
#        (Gecko HEAD commit + hash patches/** + mozconfig chuẩn hóa +
#        build_args + toolchain pin) và phải khớp --engine-id truyền vào
#        (nếu truyền); nếu không truyền thì dùng giá trị tính lại.
#      - manifest.json ghi lại toàn bộ đầu vào + toolchain thực
#        (rustc -Vv, clang, Xcode) để job build đối chiếu khi tải về.
#   3. Symlink: dist/include được materialize bằng cp -RL (follow symlink)
#      để artifact độc lập, rồi kiểm tra lại ErrorList.h sau khi copy.
#   4. dist/bin KHÔNG strip (giữ binary gốc); debug symbols lưu riêng
#      trong gói gecko-debug-<ENGINE_ID>.tar.zst (XUL gốc + UUID Mach-O).
#      KHÔNG gọi binary chưa strip là dSYM (GPT).
#   5. Mỗi asset release < 2 GiB; tag engine-<ENGINE_ID> không ghi đè
#      (publish workflow fail nếu release đã tồn tại).
#
# Cách dùng:
#   tools/release/export-engine.sh --objdir engine/firefox/obj-aarch64-apple-ios \
#       --variant standard --build-args '--use-sccache --auto-clobber' \
#       [--engine-id <id>] [--out-dir dist/engine-export]
# Kết quả trong --out-dir:
#   gecko-prebuilt-<ENGINE_ID>.tar.zst (+ .sha256 detached)
#   gecko-debug-<ENGINE_ID>.tar.zst   (+ .sha256 detached)
#   manifest.json                     (cũng nằm trong prebuilt tarball)
set -eu

OBJDIR=""
VARIANT="standard"
BUILD_ARGS=""
ENGINE_ID_ARG=""
OUT_DIR="dist/engine-export"

while [ $# -gt 0 ]; do
	case "$1" in
		--objdir) OBJDIR="$2"; shift 2 ;;
		--variant) VARIANT="$2"; shift 2 ;;
		--build-args) BUILD_ARGS="$2"; shift 2 ;;
		--engine-id) ENGINE_ID_ARG="$2"; shift 2 ;;
		--out-dir) OUT_DIR="$2"; shift 2 ;;
		*) echo "Unknown argument: $1" >&2; exit 1 ;;
	esac
done

if [ -z "$OBJDIR" ]; then
	echo "Missing --objdir" >&2
	exit 1
fi

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
ROOT_DIR="$(CDPATH= cd -- "$SCRIPT_DIR/../.." && pwd)"
cd "$ROOT_DIR"

command -v zstd >/dev/null 2>&1 || { echo "zstd is required (macOS runner has it preinstalled)" >&2; exit 1; }
command -v shasum >/dev/null 2>&1 || { echo "shasum is required" >&2; exit 1; }

# --- 1. Nguồn objdir phải hoàn chỉnh (không phải partial) ---
if [ ! -f "$OBJDIR/dist/bin/XUL" ]; then
	echo "ERROR: $OBJDIR/dist/bin/XUL missing — objdir is not a complete build (possibly a partial cache). Refusing to export." >&2
	exit 1
fi
if [ -z "$(find "$OBJDIR/dist/bin" -type f -print -quit 2>/dev/null)" ]; then
	echo "ERROR: $OBJDIR/dist/bin is empty — refusing to export." >&2
	exit 1
fi
if ! find "$OBJDIR/dist/include" -name 'ErrorList.h' -print -quit 2>/dev/null | grep -q .; then
	echo "ERROR: ErrorList.h not found under $OBJDIR/dist/include — objdir incomplete (cf. run #5). Refusing to export." >&2
	exit 1
fi

# --- 2. Đối chiếu Gecko commit / patch set / cấu hình / toolchain ---
RELEASE_TAG="$(tr -d '\000\r' < engine/release.txt | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
if [ -z "$RELEASE_TAG" ]; then
	echo "ERROR: engine/release.txt is empty" >&2
	exit 1
fi
if [ ! -d engine/firefox/.git ] && [ ! -f engine/firefox/.git ]; then
	echo "ERROR: engine/firefox submodule is not checked out — cannot verify Gecko commit." >&2
	exit 1
fi
GECKO_COMMIT="$(git -C engine/firefox rev-parse HEAD)"
PATCH_HASH="$(find patches -type f | LC_ALL=C sort | xargs shasum -a 256 | shasum -a 256 | cut -d' ' -f1)"
MOZCONFIG_NORM="$(grep -o 'ac_add_options --[^"]*' tools/development/build-gecko.sh | LC_ALL=C sort | tr '\n' ';')"
TOOLCHAIN_PIN="xcode-26.6/macos-26/rust-stable"
FINGERPRINT="$(printf 'gecko-commit=%s\npatches-sha256=%s\nmozconfig-normalized=%s build_args=%s\ntoolchain=%s\nrelease-tag=%s\n' "$GECKO_COMMIT" "$PATCH_HASH" "$MOZCONFIG_NORM" "$BUILD_ARGS" "$TOOLCHAIN_PIN" "$RELEASE_TAG")"
ENGINE_ID_COMPUTED="$(printf '%s' "$FINGERPRINT" | shasum -a 256 | cut -d' ' -f1)"
if [ -n "$ENGINE_ID_ARG" ] && [ "$ENGINE_ID_ARG" != "$ENGINE_ID_COMPUTED" ]; then
	echo "ERROR: --engine-id $ENGINE_ID_ARG does not match recomputed ENGINE_ID $ENGINE_ID_COMPUTED." >&2
	echo "The objdir does not correspond to the requested fingerprint — refusing to export." >&2
	exit 1
fi
ENGINE_ID="$ENGINE_ID_COMPUTED"
echo "ENGINE_ID=$ENGINE_ID (gecko=$GECKO_COMMIT, tag=$RELEASE_TAG, variant=$VARIANT)"

RUSTC_VERSION="$(rustc --version 2>/dev/null || echo "unknown")"
RUSTC_VERBOSE="$(rustc -Vv 2>/dev/null | tr '\n' ';' || echo "unknown")"
CLANG_VERSION="$(clang --version 2>/dev/null | head -n 1 || echo "unknown")"
XCODE_VERSION="$(xcodebuild -version 2>/dev/null | tr '\n' ' ' || echo "unknown")"

# F2 (2026-12-07): probe Clang bootstrap thật — Clang hiệu dụng của Gecko
# build đến từ ~/.mozbuild (bootstrap), không phải clang trên PATH (brew
# llvm). Chỉ ghi bằng chứng vào log + manifest; KHÔNG đổi ENGINE_ID
# (formula B không chứa Clang).
if [ -x "$HOME/.mozbuild/clang/bin/clang" ]; then
	BOOTSTRAP_CLANG_VER="$("$HOME/.mozbuild/clang/bin/clang" --version 2>/dev/null | head -n 1)"
else
	BOOTSTRAP_CLANG_VER="not-found"
fi
BOOTSTRAP_CLANG_PATH="$(command -v clang 2>/dev/null || echo "not-found")"
echo "Bootstrap Clang: $BOOTSTRAP_CLANG_VER (path clang: $BOOTSTRAP_CLANG_PATH; PATH clang: $CLANG_VERSION)"
#!/bin/sh
# B.1 — Đóng gói objdir exact-hit thành prebuilt engine (chưa strip).
# Chạy trên runner macOS, từ repo đã checkout + objdir hoàn chỉnh.
# Script này CHỈ đóng gói, KHÔNG publish (publish do workflow
# .github/workflows/publish-engine.yml gọi `gh release create`).
#
# Điều kiện bắt buộc trước khi publish (GPT — script tự kiểm tra, fail
# nhanh nếu thiếu):
#   1. Nguồn objdir là build HOÀN CHỈNH, không phải partial cache:
#      - bắt buộc --require-exact-cache-hit: caller (publish workflow)
#        chỉ gọi script khi actions/cache/restore báo cache-hit=true trên
#        key exact (không phải restore-keys fallback).
#      - script kiểm tra nội dung tối thiểu: dist/bin/XUL tồn tại,
#        dist/include chứa ErrorList.h (bài học run #5: cache dist-only
#        thiếu header này), dist/bin không rỗng.
#   2. Đối chiếu Gecko commit / patch set / cấu hình / toolchain:
#      - ENGINE_ID được tính lại từ cùng công thức như resolve-engine
#        (Gecko HEAD commit + hash patches/** + mozconfig chuẩn hóa +
#        build_args + toolchain pin) và phải khớp --engine-id truyền vào
#        (nếu truyền); nếu không truyền thì dùng giá trị tính lại.
#      - manifest.json ghi lại toàn bộ đầu vào + toolchain thực
#        (rustc -Vv, clang, Xcode) để job build đối chiếu khi tải về.
#   3. Symlink: dist/include được materialize bằng cp -RL (follow symlink)
#      để artifact độc lập, rồi kiểm tra lại ErrorList.h sau khi copy.
#   4. dist/bin KHÔNG strip (giữ binary gốc); debug symbols lưu riêng
#      trong gói gecko-debug-<ENGINE_ID>.tar.zst (XUL gốc + UUID Mach-O).
#      KHÔNG gọi binary chưa strip là dSYM (GPT).
#   5. Mỗi asset release < 2 GiB; tag engine-<ENGINE_ID> không ghi đè
#      (publish workflow fail nếu release đã tồn tại).
#
# Cách dùng:
#   tools/release/export-engine.sh --objdir engine/firefox/obj-aarch64-apple-ios \
#       --variant standard --build-args '--use-sccache --auto-clobber' \
#       [--engine-id <id>] [--out-dir dist/engine-export]
# Kết quả trong --out-dir:
#   gecko-prebuilt-<ENGINE_ID>.tar.zst (+ .sha256 detached)
#   gecko-debug-<ENGINE_ID>.tar.zst   (+ .sha256 detached)
#   manifest.json                     (cũng nằm trong prebuilt tarball)
set -eu

OBJDIR=""
VARIANT="standard"
BUILD_ARGS=""
ENGINE_ID_ARG=""
OUT_DIR="dist/engine-export"

while [ $# -gt 0 ]; do
	case "$1" in
		--objdir) OBJDIR="$2"; shift 2 ;;
		--variant) VARIANT="$2"; shift 2 ;;
		--build-args) BUILD_ARGS="$2"; shift 2 ;;
		--engine-id) ENGINE_ID_ARG="$2"; shift 2 ;;
		--out-dir) OUT_DIR="$2"; shift 2 ;;
		*) echo "Unknown argument: $1" >&2; exit 1 ;;
	esac
done

if [ -z "$OBJDIR" ]; then
	echo "Missing --objdir" >&2
	exit 1
fi

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
ROOT_DIR="$(CDPATH= cd -- "$SCRIPT_DIR/../.." && pwd)"
cd "$ROOT_DIR"

command -v zstd >/dev/null 2>&1 || { echo "zstd is required (macOS runner has it preinstalled)" >&2; exit 1; }
command -v shasum >/dev/null 2>&1 || { echo "shasum is required" >&2; exit 1; }

# --- 1. Nguồn objdir phải hoàn chỉnh (không phải partial) ---
if [ ! -f "$OBJDIR/dist/bin/XUL" ]; then
	echo "ERROR: $OBJDIR/dist/bin/XUL missing — objdir is not a complete build (possibly a partial cache). Refusing to export." >&2
	exit 1
fi
if [ -z "$(find "$OBJDIR/dist/bin" -type f -print -quit 2>/dev/null)" ]; then
	echo "ERROR: $OBJDIR/dist/bin is empty — refusing to export." >&2
	exit 1
fi
if ! find "$OBJDIR/dist/include" -name 'ErrorList.h' -print -quit 2>/dev/null | grep -q .; then
	echo "ERROR: ErrorList.h not found under $OBJDIR/dist/include — objdir incomplete (cf. run #5). Refusing to export." >&2
	exit 1
fi

# --- 2. Đối chiếu Gecko commit / patch set / cấu hình / toolchain ---
RELEASE_TAG="$(tr -d '\000\r' < engine/release.txt | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
if [ -z "$RELEASE_TAG" ]; then
	echo "ERROR: engine/release.txt is empty" >&2
	exit 1
fi
if [ ! -d engine/firefox/.git ] && [ ! -f engine/firefox/.git ]; then
	echo "ERROR: engine/firefox submodule is not checked out — cannot verify Gecko commit." >&2
	exit 1
fi
GECKO_COMMIT="$(git -C engine/firefox rev-parse HEAD)"
PATCH_HASH="$(find patches -type f | LC_ALL=C sort | xargs shasum -a 256 | shasum -a 256 | cut -d' ' -f1)"
MOZCONFIG_NORM="$(grep -o 'ac_add_options --[^"]*' tools/development/build-gecko.sh | LC_ALL=C sort | tr '\n' ';')"
TOOLCHAIN_PIN="xcode-26.6/macos-26/rust-stable"
FINGERPRINT="$(printf 'gecko-commit=%s\npatches-sha256=%s\nmozconfig-normalized=%s build_args=%s\ntoolchain=%s\nrelease-tag=%s\n' "$GECKO_COMMIT" "$PATCH_HASH" "$MOZCONFIG_NORM" "$BUILD_ARGS" "$TOOLCHAIN_PIN" "$RELEASE_TAG")"
ENGINE_ID_COMPUTED="$(printf '%s' "$FINGERPRINT" | shasum -a 256 | cut -d' ' -f1)"
if [ -n "$ENGINE_ID_ARG" ] && [ "$ENGINE_ID_ARG" != "$ENGINE_ID_COMPUTED" ]; then
	echo "ERROR: --engine-id $ENGINE_ID_ARG does not match recomputed ENGINE_ID $ENGINE_ID_COMPUTED." >&2
	echo "The objdir does not correspond to the requested fingerprint — refusing to export." >&2
	exit 1
fi
ENGINE_ID="$ENGINE_ID_COMPUTED"
echo "ENGINE_ID=$ENGINE_ID (gecko=$GECKO_COMMIT, tag=$RELEASE_TAG, variant=$VARIANT)"

RUSTC_VERSION="$(rustc --version 2>/dev/null || echo "unknown")"
RUSTC_VERBOSE="$(rustc -Vv 2>/dev/null | tr '\n' ';' || echo "unknown")"
CLANG_VERSION="$(clang --version 2>/dev/null | head -n 1 || echo "unknown")"
XCODE_VERSION="$(xcodebuild -version 2>/dev/null | tr '\n' ' ' || echo "unknown")"

# F2 (2026-12-07): probe Clang bootstrap thật — Clang hiệu dụng của Gecko
# build đến từ ~/.mozbuild (bootstrap), không phải clang trên PATH (brew
# llvm). Chỉ ghi bằng chứng vào log + manifest; KHÔNG đổi ENGINE_ID
# (formula B không chứa Clang).
if [ -x "$HOME/.mozbuild/clang/bin/clang" ]; then
	BOOTSTRAP_CLANG_VER="$("$HOME/.mozbuild/clang/bin/clang" --version 2>/dev/null | head -n 1)"
else
	BOOTSTRAP_CLANG_VER="not-found"
fi
BOOTSTRAP_CLANG_PATH="$(command -v clang 2>/dev/null || echo "not-found")"
echo "Bootstrap Clang: $BOOTSTRAP_CLANG_VER (path clang: $BOOTSTRAP_CLANG_PATH; PATH clang: $CLANG_VERSION)"

# --- 3. Staging: dist (include materialize -L, bin CHƯA strip) ---
STAGE_ROOT="$OUT_DIR/stage"
PKG_DIR="$STAGE_ROOT/gecko-prebuilt-$ENGINE_ID"
rm -rf "$STAGE_ROOT" "$OUT_DIR/gecko-prebuilt-$ENGINE_ID.tar.zst" "$OUT_DIR/gecko-debug-$ENGINE_ID.tar.zst"
mkdir -p "$PKG_DIR" "$OUT_DIR"

# dist/include: materialize symlink (-L) để artifact độc lập.
mkdir -p "$PKG_DIR/dist"
cp -RL "$OBJDIR/dist/include" "$PKG_DIR/dist/include"
if ! find "$PKG_DIR/dist/include" -name 'ErrorList.h' -print -quit 2>/dev/null | grep -q .; then
	echo "ERROR: ErrorList.h lost while materializing dist/include symlinks." >&2
	exit 1
fi
# dist/bin: copy nguyên, KHÔNG strip.
cp -R "$OBJDIR/dist/bin" "$PKG_DIR/dist/bin"

# default-theme/ (B.2: AddGecko.sh đọc từ ${GECKO_DIST}/../default-theme).
DEFAULT_THEME_SRC="engine/firefox/toolkit/mozapps/extensions/default-theme"
if [ -d "$DEFAULT_THEME_SRC" ]; then
	cp -RL "$DEFAULT_THEME_SRC" "$PKG_DIR/default-theme"
else
	echo "WARNING: default-theme source not found at $DEFAULT_THEME_SRC — prebuilt will lack default-theme (AddGecko.sh falls back to source path, which also fails without a Gecko checkout)." >&2
fi

# mozpack + manifest đóng gói của ĐÚNG Gecko revision (cho B.6).
# CHƯA XÁC MINH: tập file mozpack tối thiểu cho 161.0.1 (engine/firefox
# trong staging rỗng nên chưa đối chiếu được). Script copy cả thư mục
# python/mozbuild/mozpack nếu có; thiếu thì cảnh báo + ghi vào manifest,
# stage-omnijar.py sẽ fail rõ ràng thay vì lặng lẽ dùng mozpack khác.
MOZPACK_SRC="engine/firefox/python/mozbuild/mozpack"
if [ -d "$MOZPACK_SRC" ]; then
	mkdir -p "$PKG_DIR/mozpack-tools"
	cp -R "$MOZPACK_SRC" "$PKG_DIR/mozpack-tools/mozpack"
	MOZPACK_INCLUDED="true"
else
	echo "WARNING: mozpack not found at $MOZPACK_SRC — B.6 cannot run from this prebuilt until verified." >&2
	MOZPACK_INCLUDED="false"
fi

# licenses: copy nếu có, cảnh báo nếu không (không bịa giấy phép).
LICENSES_FOUND="false"
mkdir -p "$PKG_DIR/licenses"
for lic in engine/firefox/LICENSE engine/firefox/LICENSE.txt engine/firefox/LICENCE engine/firefox/toolkit/content/license.html; do
	if [ -f "$lic" ]; then
		cp "$lic" "$PKG_DIR/licenses/"
		LICENSES_FOUND="true"
	fi
done
if [ "$LICENSES_FOUND" = "false" ]; then
	echo "WARNING: no LICENSE file found under engine/firefox — licenses/ is empty; verify before distributing." >&2
fi

# --- manifest.json + checksums.sha256 ---
CREATED_AT="$(date -u +%FT%TZ)"
python3 - "$PKG_DIR/manifest.json" <<EOF
import json, sys
manifest = {
    "engine_id": "$ENGINE_ID",
    "variant": "$VARIANT",
    "gecko_commit": "$GECKO_COMMIT",
    "release_tag": "$RELEASE_TAG",
    "patches_sha256": "$PATCH_HASH",
    "mozconfig_normalized": "$MOZCONFIG_NORM",
    "build_args": "$BUILD_ARGS",
    "toolchain_pin": "$TOOLCHAIN_PIN",
    "toolchain": {
        "rustc": "$RUSTC_VERSION",
        "rustc_verbose": "$RUSTC_VERBOSE",
        "clang": "$CLANG_VERSION",
        "clang_bootstrap": "$BOOTSTRAP_CLANG_VER",
        "clang_path": "$BOOTSTRAP_CLANG_PATH",
        "xcode": "$XCODE_VERSION",
    },
    "mozpack_tools_included": "$MOZPACK_INCLUDED" == "true",
    "licenses_found": "$LICENSES_FOUND" == "true",
    "created_at_utc": "$CREATED_AT",
    "contents": {
        "dist_include": "materialized symlinks (-L), ErrorList.h verified",
        "dist_bin": "unstripped originals (XUL + dylibs + runtime)",
        "default_theme": "outside omni.ja (first round, per B.6)",
    },
    "notes": "Prebuilt engine, unstripped. Not a dSYM. Verify checksums.sha256 after download.",
}
with open(sys.argv[1], "w") as f:
    json.dump(manifest, f, indent=2, sort_keys=True)
    f.write("\n")
EOF
cp "$PKG_DIR/manifest.json" "$OUT_DIR/manifest.json"

# checksums.sha256: mọi file trong gói, đường dẫn tương đối từ PKG_DIR.
(cd "$PKG_DIR" && find . -type f ! -name 'checksums.sha256' | LC_ALL=C sort | xargs shasum -a 256 > checksums.sha256)

# --- tarballs (mỗi asset < 2 GiB — kiểm tra sau khi nén) ---
tar -cf - -C "$STAGE_ROOT" "gecko-prebuilt-$ENGINE_ID" | zstd -19 --threads=0 -o "$OUT_DIR/gecko-prebuilt-$ENGINE_ID.tar.zst"
(cd "$OUT_DIR" && shasum -a 256 "gecko-prebuilt-$ENGINE_ID.tar.zst" > "gecko-prebuilt-$ENGINE_ID.tar.zst.sha256")

# --- gói debug riêng: XUL gốc (chưa strip) + UUID Mach-O ---
DEBUG_DIR="$STAGE_ROOT/gecko-debug-$ENGINE_ID"
mkdir -p "$DEBUG_DIR"
cp -L "$OBJDIR/dist/bin/XUL" "$DEBUG_DIR/XUL"
if command -v dwarfdump >/dev/null 2>&1; then
	dwarfdump --uuid "$OBJDIR/dist/bin/XUL" > "$DEBUG_DIR/uuid.txt" 2>/dev/null || echo "uuid unavailable" > "$DEBUG_DIR/uuid.txt"
else
	echo "uuid unavailable (dwarfdump not found)" > "$DEBUG_DIR/uuid.txt"
fi
cp "$PKG_DIR/manifest.json" "$DEBUG_DIR/manifest.json"
echo "Debug package preserves the UNSTRIPPED XUL binary + Mach-O UUID for symbolication. It is NOT a dSYM." > "$DEBUG_DIR/README.txt"
tar -cf - -C "$STAGE_ROOT" "gecko-debug-$ENGINE_ID" | zstd -19 --threads=0 -o "$OUT_DIR/gecko-debug-$ENGINE_ID.tar.zst"
(cd "$OUT_DIR" && shasum -a 256 "gecko-debug-$ENGINE_ID.tar.zst" > "gecko-debug-$ENGINE_ID.tar.zst.sha256")

# --- kiểm tra kích thước asset (< 2 GiB) ---
for asset in "$OUT_DIR/gecko-prebuilt-$ENGINE_ID.tar.zst" "$OUT_DIR/gecko-debug-$ENGINE_ID.tar.zst"; do
	size="$(stat -f%z "$asset" 2>/dev/null || stat -c%s "$asset")"
	if [ "$size" -ge 2147483648 ]; then
		echo "ERROR: asset $asset is $size bytes (>= 2 GiB GitHub release limit)." >&2
		exit 1
	fi
	echo "$(basename "$asset"): $size bytes"
done

echo "Export done: $OUT_DIR"
ls -la "$OUT_DIR"

# --- 3. Staging: dist (include materialize -L, bin CHƯA strip) ---
STAGE_ROOT="$OUT_DIR/stage"
PKG_DIR="$STAGE_ROOT/gecko-prebuilt-$ENGINE_ID"
rm -rf "$STAGE_ROOT" "$OUT_DIR/gecko-prebuilt-$ENGINE_ID.tar.zst" "$OUT_DIR/gecko-debug-$ENGINE_ID.tar.zst"
mkdir -p "$PKG_DIR" "$OUT_DIR"

# dist/include: materialize symlink (-L) để artifact độc lập.
mkdir -p "$PKG_DIR/dist"
cp -RL "$OBJDIR/dist/include" "$PKG_DIR/dist/include"
if ! find "$PKG_DIR/dist/include" -name 'ErrorList.h' -print -quit 2>/dev/null | grep -q .; then
	echo "ERROR: ErrorList.h lost while materializing dist/include symlinks." >&2
	exit 1
fi
# dist/bin: copy nguyên, KHÔNG strip.
cp -R "$OBJDIR/dist/bin" "$PKG_DIR/dist/bin"

# default-theme/ (B.2: AddGecko.sh đọc từ ${GECKO_DIST}/../default-theme).
DEFAULT_THEME_SRC="engine/firefox/toolkit/mozapps/extensions/default-theme"
if [ -d "$DEFAULT_THEME_SRC" ]; then
	cp -RL "$DEFAULT_THEME_SRC" "$PKG_DIR/default-theme"
else
	echo "WARNING: default-theme source not found at $DEFAULT_THEME_SRC — prebuilt will lack default-theme (AddGecko.sh falls back to source path, which also fails without a Gecko checkout)." >&2
fi

# mozpack + manifest đóng gói của ĐÚNG Gecko revision (cho B.6).
# CHƯA XÁC MINH: tập file mozpack tối thiểu cho 161.0.1 (engine/firefox
# trong staging rỗng nên chưa đối chiếu được). Script copy cả thư mục
# python/mozbuild/mozpack nếu có; thiếu thì cảnh báo + ghi vào manifest,
# stage-omnijar.py sẽ fail rõ ràng thay vì lặng lẽ dùng mozpack khác.
MOZPACK_SRC="engine/firefox/python/mozbuild/mozpack"
if [ -d "$MOZPACK_SRC" ]; then
	mkdir -p "$PKG_DIR/mozpack-tools"
	cp -R "$MOZPACK_SRC" "$PKG_DIR/mozpack-tools/mozpack"
	MOZPACK_INCLUDED="true"
else
	echo "WARNING: mozpack not found at $MOZPACK_SRC — B.6 cannot run from this prebuilt until verified." >&2
	MOZPACK_INCLUDED="false"
fi

# licenses: copy nếu có, cảnh báo nếu không (không bịa giấy phép).
LICENSES_FOUND="false"
mkdir -p "$PKG_DIR/licenses"
for lic in engine/firefox/LICENSE engine/firefox/LICENSE.txt engine/firefox/LICENCE engine/firefox/toolkit/content/license.html; do
	if [ -f "$lic" ]; then
		cp "$lic" "$PKG_DIR/licenses/"
		LICENSES_FOUND="true"
	fi
done
if [ "$LICENSES_FOUND" = "false" ]; then
	echo "WARNING: no LICENSE file found under engine/firefox — licenses/ is empty; verify before distributing." >&2
fi

# --- manifest.json + checksums.sha256 ---
CREATED_AT="$(date -u +%FT%TZ)"
python3 - "$PKG_DIR/manifest.json" <<EOF
import json, sys
manifest = {
    "engine_id": "$ENGINE_ID",
    "variant": "$VARIANT",
    "gecko_commit": "$GECKO_COMMIT",
    "release_tag": "$RELEASE_TAG",
    "patches_sha256": "$PATCH_HASH",
    "mozconfig_normalized": "$MOZCONFIG_NORM",
    "build_args": "$BUILD_ARGS",
    "toolchain_pin": "$TOOLCHAIN_PIN",
    "toolchain": {
        "rustc": "$RUSTC_VERSION",
        "rustc_verbose": "$RUSTC_VERBOSE",
        "clang": "$CLANG_VERSION",
        "clang_bootstrap": "$BOOTSTRAP_CLANG_VER",
        "clang_path": "$BOOTSTRAP_CLANG_PATH",
        "xcode": "$XCODE_VERSION",
    },
    "mozpack_tools_included": $MOZPACK_INCLUDED,
    "licenses_found": $LICENSES_FOUND,
    "created_at_utc": "$CREATED_AT",
    "contents": {
        "dist_include": "materialized symlinks (-L), ErrorList.h verified",
        "dist_bin": "unstripped originals (XUL + dylibs + runtime)",
        "default_theme": "outside omni.ja (first round, per B.6)",
    },
    "notes": "Prebuilt engine, unstripped. Not a dSYM. Verify checksums.sha256 after download.",
}
with open(sys.argv[1], "w") as f:
    json.dump(manifest, f, indent=2, sort_keys=True)
    f.write("\n")
EOF
cp "$PKG_DIR/manifest.json" "$OUT_DIR/manifest.json"

# checksums.sha256: mọi file trong gói, đường dẫn tương đối từ PKG_DIR.
(cd "$PKG_DIR" && find . -type f ! -name 'checksums.sha256' | LC_ALL=C sort | xargs shasum -a 256 > checksums.sha256)

# --- tarballs (mỗi asset < 2 GiB — kiểm tra sau khi nén) ---
tar -cf - -C "$STAGE_ROOT" "gecko-prebuilt-$ENGINE_ID" | zstd -19 --threads=0 -o "$OUT_DIR/gecko-prebuilt-$ENGINE_ID.tar.zst"
(cd "$OUT_DIR" && shasum -a 256 "gecko-prebuilt-$ENGINE_ID.tar.zst" > "gecko-prebuilt-$ENGINE_ID.tar.zst.sha256")

# --- gói debug riêng: XUL gốc (chưa strip) + UUID Mach-O ---
DEBUG_DIR="$STAGE_ROOT/gecko-debug-$ENGINE_ID"
mkdir -p "$DEBUG_DIR"
cp -L "$OBJDIR/dist/bin/XUL" "$DEBUG_DIR/XUL"
if command -v dwarfdump >/dev/null 2>&1; then
	dwarfdump --uuid "$OBJDIR/dist/bin/XUL" > "$DEBUG_DIR/uuid.txt" 2>/dev/null || echo "uuid unavailable" > "$DEBUG_DIR/uuid.txt"
else
	echo "uuid unavailable (dwarfdump not found)" > "$DEBUG_DIR/uuid.txt"
fi
cp "$PKG_DIR/manifest.json" "$DEBUG_DIR/manifest.json"
echo "Debug package preserves the UNSTRIPPED XUL binary + Mach-O UUID for symbolication. It is NOT a dSYM." > "$DEBUG_DIR/README.txt"
tar -cf - -C "$STAGE_ROOT" "gecko-debug-$ENGINE_ID" | zstd -19 --threads=0 -o "$OUT_DIR/gecko-debug-$ENGINE_ID.tar.zst"
(cd "$OUT_DIR" && shasum -a 256 "gecko-debug-$ENGINE_ID.tar.zst" > "gecko-debug-$ENGINE_ID.tar.zst.sha256")

# --- kiểm tra kích thước asset (< 2 GiB) ---
for asset in "$OUT_DIR/gecko-prebuilt-$ENGINE_ID.tar.zst" "$OUT_DIR/gecko-debug-$ENGINE_ID.tar.zst"; do
	size="$(stat -f%z "$asset" 2>/dev/null || stat -c%s "$asset")"
	if [ "$size" -ge 2147483648 ]; then
		echo "ERROR: asset $asset is $size bytes (>= 2 GiB GitHub release limit)." >&2
		exit 1
	fi
	echo "$(basename "$asset"): $size bytes"
done

echo "Export done: $OUT_DIR"
ls -la "$OUT_DIR"
