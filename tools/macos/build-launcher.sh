#!/bin/sh
# Build the optional MacBox Launcher and assemble its .app bundle.
set -eu
cd "$(dirname "$0")/../.."
ROOT="$PWD"
APP="$ROOT/target/MacBox Launcher.app"
SCRATCH="$ROOT/target/launcher-build"
PACKAGE="$ROOT/tools/macos/launcher"

swift build -c release --package-path "$PACKAGE" --scratch-path "$SCRATCH"
BIN_DIR=$(swift build -c release --package-path "$PACKAGE" --scratch-path "$SCRATCH" --show-bin-path 2>/dev/null | tail -n 1)
EXE="$BIN_DIR/MacBoxLauncher"
[ -x "$EXE" ] || { echo "launcher executable not found at $EXE" >&2; exit 1; }

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$EXE" "$APP/Contents/MacOS/MacBoxLauncher"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleIdentifier</key>
	<string>com.macbox-gdk.launcher</string>
	<key>CFBundleName</key>
	<string>MacBox Launcher</string>
	<key>CFBundleDisplayName</key>
	<string>MacBox Launcher</string>
	<key>CFBundleExecutable</key>
	<string>MacBoxLauncher</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>1.0</string>
	<key>CFBundleVersion</key>
	<string>1</string>
	<key>LSMinimumSystemVersion</key>
	<string>15.0</string>
</dict>
</plist>
PLIST
plutil -insert MacBoxRoot -string "$ROOT" "$APP/Contents/Info.plist"

SDK_VERSION=$(xcrun --sdk macosx --show-sdk-version)
BUNDLE_EXE="$APP/Contents/MacOS/MacBoxLauncher"
TMP_EXE="$BUNDLE_EXE.vtool"
vtool -set-build-version macos 15.0 "$SDK_VERSION" -replace -output "$TMP_EXE" "$BUNDLE_EXE"
mv "$TMP_EXE" "$BUNDLE_EXE"

MINOS=$(otool -l "$BUNDLE_EXE" | awk '/LC_BUILD_VERSION/ { found=1 } found && /minos/ { print $2; exit }')
SDK_STAMP=$(otool -l "$BUNDLE_EXE" | awk '/LC_BUILD_VERSION/ { found=1 } found && /sdk/ { print $2; exit }')
[ "$MINOS" = 15.0 ] || { echo "launcher minos is $MINOS, expected 15.0" >&2; exit 1; }
[ "$SDK_STAMP" = "$SDK_VERSION" ] || { echo "launcher sdk is $SDK_STAMP, expected $SDK_VERSION" >&2; exit 1; }

codesign -f -s - "$APP" > /dev/null
codesign --verify "$APP"
plutil -lint "$APP/Contents/Info.plist"
echo "built: $APP"
