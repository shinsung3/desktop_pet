#!/bin/zsh
# 루돌프 데스크톱 펫 빌드 → DesktopPet.app 생성
set -e
cd "$(dirname "$0")"

APP=DesktopPet.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"

swiftc -O -swift-version 5 -framework AppKit Sources/main.swift -o "$APP/Contents/MacOS/DesktopPet"

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>DesktopPet</string>
  <key>CFBundleDisplayName</key><string>루돌프</string>
  <key>CFBundleIdentifier</key><string>local.desktoppet.rudolph</string>
  <key>CFBundleExecutable</key><string>DesktopPet</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
EOF

codesign --force --sign - "$APP" >/dev/null 2>&1 || true
echo "빌드 완료: $(pwd)/$APP"
