#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Rocky"
BUNDLE_ID="com.rocky.gesturecontrol"
VERSION="1.0"
BUILD="1"

BUILD_DIR="$ROOT/.build"
BIN_DIR="$BUILD_DIR/bin"
MODCACHE="$BUILD_DIR/modcache_v2"
APP_BUNDLE="$ROOT/dist/${APP_NAME}.app"

mkdir -p "$BIN_DIR" "$MODCACHE" "$BUILD_DIR/vfs" "$ROOT/dist"

# Workaround for Command Line Tools having both legacy module.modulemap and bridging.modulemap
VFS_FLAGS=()
if [[ -f /Library/Developer/CommandLineTools/usr/include/swift/module.modulemap && -f /Library/Developer/CommandLineTools/usr/include/swift/bridging.modulemap ]]; then
  : > "$BUILD_DIR/vfs/empty.modulemap"
  cat > "$BUILD_DIR/vfs/overlay.yaml" <<EOF
version: 0
roots:
  - name: /Library/Developer/CommandLineTools/usr/include/swift
    type: directory
    contents:
      - name: module.modulemap
        type: file
        external-contents: $BUILD_DIR/vfs/empty.modulemap
EOF
  VFS_FLAGS=(-vfsoverlay "$BUILD_DIR/vfs/overlay.yaml" -Xcc -ivfsoverlay -Xcc "$BUILD_DIR/vfs/overlay.yaml")
fi

echo "==> Building RockyCore..."
swiftc "${VFS_FLAGS[@]}" \
  -module-cache-path "$MODCACHE" \
  -swift-version 5 \
  -O \
  -target arm64-apple-macosx14.0 \
  -module-name RockyCore \
  -emit-module -emit-library -parse-as-library \
  "$ROOT"/Sources/RockyCore/*.swift \
  -o "$BIN_DIR/libRockyCore.dylib" \
  -emit-module-path "$BIN_DIR/RockyCore.swiftmodule"

install_name_tool -id "@rpath/libRockyCore.dylib" "$BIN_DIR/libRockyCore.dylib"

echo "==> Building & running RockySelfTest..."
swiftc "${VFS_FLAGS[@]}" \
  -module-cache-path "$MODCACHE" \
  -swift-version 5 \
  -target arm64-apple-macosx14.0 \
  -I "$BIN_DIR" -L "$BIN_DIR" -lRockyCore \
  -Xlinker -rpath -Xlinker "$BIN_DIR" \
  "$ROOT"/Tests/RockySelfTest/main.swift \
  -o "$BIN_DIR/RockySelfTest"

"$BIN_DIR/RockySelfTest"

echo "==> Building RockyEvaluator CLI..."
swiftc "${VFS_FLAGS[@]}" \
  -module-cache-path "$MODCACHE" \
  -swift-version 5 \
  -O \
  -target arm64-apple-macosx14.0 \
  -I "$BIN_DIR" -L "$BIN_DIR" -lRockyCore \
  -Xlinker -rpath -Xlinker "$BIN_DIR" \
  "$ROOT"/Sources/RockyEvaluator/main.swift \
  -o "$BIN_DIR/RockyEvaluator"

echo "==> Building ${APP_NAME} app binary..."
APP_SOURCES=()
while IFS= read -r f; do APP_SOURCES+=("$f"); done < <(find "$ROOT/Sources/Rocky" -name '*.swift' | sort)

swiftc "${VFS_FLAGS[@]}" \
  -module-cache-path "$MODCACHE" \
  -swift-version 5 \
  -O \
  -target arm64-apple-macosx14.0 \
  -I "$BIN_DIR" -L "$BIN_DIR" -lRockyCore \
  -Xlinker -rpath -Xlinker "@executable_path/../Frameworks" \
  -framework AppKit \
  -framework SwiftUI \
  -framework Combine \
  -framework AVFoundation \
  -framework Vision \
  -framework CoreAudio \
  -framework AudioToolbox \
  -framework Carbon \
  -framework ServiceManagement \
  -framework UniformTypeIdentifiers \
  "${APP_SOURCES[@]}" \
  -o "$BIN_DIR/$APP_NAME"

echo "==> Packaging ${APP_BUNDLE}..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Frameworks" "$APP_BUNDLE/Contents/Resources"

cp "$BIN_DIR/$APP_NAME" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
cp "$BIN_DIR/libRockyCore.dylib" "$APP_BUNDLE/Contents/Frameworks/libRockyCore.dylib"

cat > "$APP_BUNDLE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>${APP_NAME}</string>
  <key>CFBundleIdentifier</key>
  <string>${BUNDLE_ID}</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>${APP_NAME}</string>
  <key>CFBundleDisplayName</key>
  <string>${APP_NAME}</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${BUILD}</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSCameraUsageDescription</key>
  <string>Rocky uses the camera only while gesture mode, setup, or practice mode is active to recognise hand gestures on device. Video is never recorded or uploaded.</string>
  <key>NSAppleEventsUsageDescription</key>
  <string>Rocky uses Apple Events to seek accurately inside Apple Music and Spotify when you swipe left or right.</string>
</dict>
</plist>
EOF

echo "==> Ad-hoc code signing ${APP_BUNDLE}..."
codesign --force --deep --sign - "$APP_BUNDLE"

echo "==> Done! Built: $APP_BUNDLE"
