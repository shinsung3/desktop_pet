#!/bin/zsh
# 데스크톱 펫 빌드
#   ./build.sh            → 모든 펫 빌드
#   ./build.sh rudolph    → 루돌프만
#   ./build.sh travel     → 여행 비행기만
#   ./build.sh payday     → 월급 돈주머니만
# 결과물: build/Rudolph.app, build/TravelPlane.app, build/PaydayPet.app
set -e
cd "$(dirname "$0")"
mkdir -p build

build_app() {
  local src=$1 exe=$2 display=$3 bundle_id=$4
  local app="build/$exe.app"
  rm -rf "$app"
  mkdir -p "$app/Contents/MacOS"
  swiftc -O -swift-version 5 -framework AppKit "$src/main.swift" -o "$app/Contents/MacOS/$exe"
  cat > "$app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$exe</string>
  <key>CFBundleDisplayName</key><string>$display</string>
  <key>CFBundleIdentifier</key><string>$bundle_id</string>
  <key>CFBundleExecutable</key><string>$exe</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
EOF
  codesign --force --sign - "$app" >/dev/null 2>&1 || true
  echo "빌드 완료: $(pwd)/$app"
}

target=${1:-all}
case $target in
  rudolph) build_app Rudolph Rudolph "루돌프" local.desktoppet.rudolph ;;
  travel)  build_app TravelPlane TravelPlane "여행 비행기" local.desktoppet.travel ;;
  payday)  build_app PaydayPet PaydayPet "월급 돈주머니" local.desktoppet.payday ;;
  all)
    build_app Rudolph Rudolph "루돌프" local.desktoppet.rudolph
    build_app TravelPlane TravelPlane "여행 비행기" local.desktoppet.travel
    build_app PaydayPet PaydayPet "월급 돈주머니" local.desktoppet.payday
    ;;
  *) echo "사용법: ./build.sh [rudolph|travel|payday]"; exit 1 ;;
esac
