#!/bin/sh

set -eu

CLANG_PATH="$(xcrun --sdk iphoneos --find clang)"
SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path)"
SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
ROOT_DIR="$(CDPATH= cd -- "$SCRIPT_DIR/../.." && pwd)"
ARCHIVE_DIR="$ROOT_DIR/dist/Reynard.xcarchive"
APP_DIR="$ARCHIVE_DIR/Products/Applications"
WORK_DIR="$ROOT_DIR/dist/Reynard"

BUILD_TYPE="${1:-normal}"
case "$BUILD_TYPE" in
	--trollstore)
		OUTPUT_NAME="Muse-TrollStore.tipa"
		PTRACE_JIT_NAME="ts_ptrace_jit"
		;;
	--jailbroken)
		OUTPUT_NAME="Muse-Jailbroken.ipa"
		PTRACE_JIT_NAME="jb_ptrace_jit"
		;;
	*)
		BUILD_TYPE="normal"
		OUTPUT_NAME="Muse.ipa"
		;;
esac

cd "$ROOT_DIR"

if [ ! -d "$APP_DIR" ]; then
	echo "Missing archive output at $APP_DIR"
	echo "Run tools/release/build-app.sh first."
	exit 1
fi

APP_PATH="$(find "$APP_DIR" -maxdepth 1 -type d -name '*.app' | head -n 1)"
if [ -z "$APP_PATH" ]; then
	echo "No .app found in $APP_DIR"
	exit 1
fi

rm -rf "$WORK_DIR" "$ROOT_DIR/dist/$OUTPUT_NAME"
mkdir -p "$WORK_DIR/Payload"
cp -R "$APP_PATH" "$WORK_DIR/Payload/"

# B.4: sửa Bundle ID trên BẢN SAO staging trong $WORK_DIR/Payload, SAU bước
# copy .app — giữ .xcarchive gốc nguyên vẹn để làm đối chứng và đóng gói
# lại nhiều biến thể từ 1 archive. (Trước đây plutil sửa thẳng $APP_PATH.)
STAGED_APP="$WORK_DIR/Payload/$(basename "$APP_PATH")"
# I absolutely hate Apple for this
# Why is my bundle identifier just become unavailable for no reason?
plutil -replace CFBundleIdentifier -string "ai.muse.browser" "$STAGED_APP/Info.plist"
plutil -replace CFBundleIdentifier -string "ai.muse.browser.Helper" "$STAGED_APP/PlugIns/Reynard Helper.appex/Info.plist"
plutil -replace CFBundleIdentifier -string "ai.muse.browser.OpenIn" "$STAGED_APP/PlugIns/OpenIn.appex/Info.plist"

# B.4: tách .dSYM khỏi TIPA — stage các .dSYM của target Xcode ra
# dist/dSYMs/ để workflow đính kèm riêng vào Release (không bắt buộc
# publish công khai, không nhét vào TIPA).
# CHƯA XÁC MINH: tên/đủ 4 target .dSYM — staging không liệt kê được dSYM
# của archive; script copy tất cả *.dSYM tìm thấy, cảnh báo nếu không có.
DSYM_DIR="$ROOT_DIR/dist/dSYMs"
rm -rf "$DSYM_DIR"
mkdir -p "$DSYM_DIR"
if [ -d "$ARCHIVE_DIR/dSYMs" ]; then
	for dsym in "$ARCHIVE_DIR/dSYMs/"*.dSYM; do
		[ -d "$dsym" ] || continue
		cp -R "$dsym" "$DSYM_DIR/"
	done
fi
if [ -z "$(find "$DSYM_DIR" -maxdepth 1 -name '*.dSYM' -print -quit)" ]; then
	echo "WARNING: no .dSYM found in $ARCHIVE_DIR/dSYMs (expected 4 Xcode targets — CHƯA XÁC MINH)"
fi

cd "$WORK_DIR"

if [ "$BUILD_TYPE" != "normal" ]; then
	PTRACE_JIT_SRC="$ROOT_DIR/browser/Reynard/JIT/Unsandboxed/ptrace_jit.c"
	PTRACE_JIT_OUT="Payload/Reynard.app/$PTRACE_JIT_NAME"

	"$CLANG_PATH" \
		-arch arm64 \
		-isysroot "$SDK_PATH" \
		-miphoneos-version-min=13.0 \
		-Os \
		"$PTRACE_JIT_SRC" \
		-o "$PTRACE_JIT_OUT"

	chmod 0755 "$PTRACE_JIT_OUT"
	ldid -S"$ROOT_DIR/browser/Reynard/JIT/Unsandboxed/ptrace_jit.entitlements" "$PTRACE_JIT_OUT"
	ldid -S"$ROOT_DIR/browser/Reynard/Entitlements/Reynard.private.entitlements" "Payload/Reynard.app/Reynard"
	ldid -S"$ROOT_DIR/browser/Helper/Entitlements/Reynard-Helper.private.entitlements" "Payload/Reynard.app/PlugIns/Reynard Helper.appex/Reynard Helper"
fi

if [ "$BUILD_TYPE" = "--jailbroken" ]; then
	# Since releases are now built on GitHub Actions, and it does not have proper signing yet (i believe it
	# requires a paid Apple developer account because of using the free one we would have to replace the
	# provisioning profile once every 7 days?). So this is a workaround for the issue where libhooker-based
	# jailbreaks just refuse to load the adhoc signed dylib and cause the app to crash.
	curl --location --output "Reynard-0.10.0.ipa" "https://github.com/minh-ton/reynard-browser/releases/download/0.10.0/Reynard.ipa" # 0.10.0 is the last one that is properly signed
	unzip -p "Reynard-0.10.0.ipa" "Payload/Reynard.app/Frameworks/libswift_Concurrency.dylib" > "Payload/Reynard.app/Frameworks/libswift_Concurrency.dylib"
fi

zip -r -9 -D "../$OUTPUT_NAME" Payload -x "._*" -x ".DS_Store" -x "__MACOSX"
