#!/bin/sh
# engine-id.sh — Tính ENGINE_ID (fingerprint duy nhất của Prebuilt Engine).
#
# Công thức B (quyết định D1, 2026-12-07 — thống nhất cho cả 2 track):
# fingerprint 6 dòng, toolchain PIN cố định, KHÔNG đo live rustc/xcode/
# clang — byte-chính-xác giống công thức trong
#   - .github/workflows/build.yml (job resolve-engine, chạy trên Ubuntu)
#   - tools/release/export-engine.sh (chạy trên macOS)
# nên 2 job tính ra cùng 1 ID. Thành phần:
#   gecko-commit, patches-sha256, mozconfig-normalized, build_args,
#   toolchain=xcode-27.2/xcode-27/rust-stable, release-tag
# ID = sha256 đầy đủ 64 ký tự.
#
# Công thức A cũ (10 dòng, trước 2026-12-07) ĐÃ NGHỈ DÙNG: nó đo live
# `rustc -Vv` (dòng host: khác nhau giữa Ubuntu x86_64 và macOS aarch64)
# và Xcode fallback ("xcode-26.6-pinned" trên Ubuntu vs "Xcode 26.6" trên
# macOS) nên job resolve và job export tính ra 2 ID khác nhau — B.2 sẽ
# miss vĩnh viễn (gh release view engine-<ID_A> không bao giờ thấy
# release engine-<ID_B>). ID cũ 94b43851… KHÔNG dùng để tag prebuilt nào.
# Clang hiệu dụng KHÔNG nằm trong fingerprint (chỉ là bằng chứng): đo bằng
# probe F2 trong export-engine.sh (~/.mozbuild/clang/bin/clang --version),
# ghi vào manifest.json.
#
# Cách dùng (giữ nguyên giao diện CLI cũ để build.yml không đổi):
#   tools/release/engine-id.sh --variant standard \
#       --build-args ''
# In ra stdout (chỉ 3 dòng này):
#   ENGINE_ID=<sha256 đầy đủ 64 ký tự>
#   ENGINE_ID_FULL=<sha256 đầy đủ 64 ký tự>   (giữ để tương thích)
#   GECKO_COMMIT=<sha commit của tag>
# Mọi chẩn đoán khác in ra stderr.
#
# Kiểm chứng local: git ls-remote cần mạng ra ngoài; đặt
# ENGINE_ID_GECKO_COMMIT=<sha> để bỏ qua bước đó (chỉ dùng khi kiểm chứng
# trên máy không có mạng — CI không bao giờ đặt biến này).
set -eu

VARIANT=""
BUILD_ARGS=""
ROOT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)"
FIREFOX_URL="https://github.com/mozilla-firefox/firefox"

while [ $# -gt 0 ]; do
	case "$1" in
		--variant) VARIANT="$2"; shift 2 ;;
		--build-args) BUILD_ARGS="$2"; shift 2 ;;
		*) echo "engine-id.sh: tham số lạ: $1" >&2; exit 2 ;;
	esac
done

[ -n "$VARIANT" ] || { echo "engine-id.sh: thiếu --variant" >&2; exit 2; }

# sha256 di động: macOS có shasum, Ubuntu có sha256sum (và thường cả shasum).
sha256_stdin() {
	if command -v sha256sum >/dev/null 2>&1; then
		sha256sum | cut -d ' ' -f 1
	else
		shasum -a 256 | cut -d ' ' -f 1
	fi
}
sha256_file() {
	if command -v sha256sum >/dev/null 2>&1; then
		sha256sum "$1" | cut -d ' ' -f 1
	else
		shasum -a 256 "$1" | cut -d ' ' -f 1
	fi
}

# 1. Gecko HEAD commit — từ tag trong engine/release.txt, KHÔNG cần checkout
#    submodule (resolve-engine chạy trên Ubuntu không checkout engine/firefox).
RELEASE_TAG="$(tr -d '\000\r' < "$ROOT_DIR/engine/release.txt" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
[ -n "$RELEASE_TAG" ] || { echo "engine-id.sh: engine/release.txt rỗng" >&2; exit 1; }

if [ -n "${ENGINE_ID_GECKO_COMMIT:-}" ]; then
	GECKO_COMMIT="$ENGINE_ID_GECKO_COMMIT"
else
	GECKO_COMMIT="$(git ls-remote "$FIREFOX_URL" "refs/tags/${RELEASE_TAG}^{}" 2>/dev/null | cut -f 1 || true)"
	if [ -z "$GECKO_COMMIT" ]; then
		GECKO_COMMIT="$(git ls-remote "$FIREFOX_URL" "refs/tags/${RELEASE_TAG}" 2>/dev/null | cut -f 1 || true)"
	fi
	if [ -z "$GECKO_COMMIT" ] && [ -d "$ROOT_DIR/engine/firefox/.git" ]; then
		GECKO_COMMIT="$(git -C "$ROOT_DIR/engine/firefox" rev-parse HEAD 2>/dev/null || true)"
	fi
fi
[ -n "$GECKO_COMMIT" ] || { echo "engine-id.sh: không xác định được Gecko commit cho tag $RELEASE_TAG" >&2; exit 1; }

# 2. Hash toàn bộ patches/** — đường dẫn patches/... từ ROOT_DIR, giống hệt
#    cách build.yml tính (find patches -type f | sort | xargs sha256sum).
PATCHES_HASH="$(
	{
		cd "$ROOT_DIR" && find patches -type f | LC_ALL=C sort | while IFS= read -r f; do
			echo "$(sha256_file "$f")  $f"
		done
	} | sha256_stdin
)"

# 3. Normalized mozconfig — chỉ các dòng ac_add_options trong
#    tools/development/build-gecko.sh (grep thô, sort, nối bằng ';'),
#    giống hệt build.yml và export-engine.sh.
MOZCONFIG_NORM="$(grep -o 'ac_add_options --[^"]*' "$ROOT_DIR/tools/development/build-gecko.sh" | LC_ALL=C sort | tr '\n' ';')"

# 4. Toolchain PIN cố định — không đo live (rustc -Vv / xcodebuild đổi theo
#    runner sẽ làm ID lệch giữa job resolve và job export).
TOOLCHAIN_PIN="xcode-27.2/xcode-27/rust-stable"

FINGERPRINT="$(printf 'gecko-commit=%s\npatches-sha256=%s\nmozconfig-normalized=%s build_args=%s\ntoolchain=%s\nrelease-tag=%s\n' \
	"$GECKO_COMMIT" \
	"$PATCHES_HASH" \
	"$MOZCONFIG_NORM" \
	"$BUILD_ARGS" \
	"$TOOLCHAIN_PIN" \
	"$RELEASE_TAG"
)"
echo "Fingerprint ENGINE_ID (formula B; gecko=$GECKO_COMMIT, tag=$RELEASE_TAG, variant=$VARIANT):" >&2
printf '%s\n' "$FINGERPRINT" >&2

FULL="$(printf '%s' "$FINGERPRINT" | sha256_stdin)"
echo "ENGINE_ID=$FULL"
echo "ENGINE_ID_FULL=$FULL"
echo "GECKO_COMMIT=$GECKO_COMMIT"
