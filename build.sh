#!/bin/zsh
# 데스크톱 펫 빌드
#   ./build.sh            → 모든 펫 빌드
#   ./build.sh rudolph    → 루돌프만
#   ./build.sh travel     → 여행 비행기만
#   ./build.sh payday     → 월급 만 원만
#   ./build.sh devmon     → 데브몬만
# 결과물: build/Rudolph.app, build/TravelPlane.app, build/PaydayPet.app, build/DevMon.app
set -e
cd "$(dirname "$0")"
mkdir -p build

build_app() {
  local src=$1 exe=$2 display=$3 bundle_id=$4
  local app="build/$exe.app"
  rm -rf "$app"
  mkdir -p "$app/Contents/MacOS"
  if [[ -n "$UNIVERSAL" ]]; then
    # 애플 실리콘 + 인텔 맥 모두에서 돌아가는 유니버설 앱 (배포용)
    local tmp=$(mktemp -d)
    swiftc -O -swift-version 5 -framework AppKit -target arm64-apple-macos13 "$src/main.swift" -o "$tmp/arm64"
    swiftc -O -swift-version 5 -framework AppKit -target x86_64-apple-macos13 "$src/main.swift" -o "$tmp/x86_64"
    lipo -create "$tmp/arm64" "$tmp/x86_64" -output "$app/Contents/MacOS/$exe"
    rm -rf "$tmp"
  else
    swiftc -O -swift-version 5 -framework AppKit "$src/main.swift" -o "$app/Contents/MacOS/$exe"
  fi
  # 같이 들어갈 파일 (예: DevMon/dashboard.py → 앱 Resources)
  for res in "$src"/*.py(N); do
    mkdir -p "$app/Contents/Resources"
    cp "$res" "$app/Contents/Resources/"
  done
  # 앱 아이콘: 펫 폴더에 AppIcon.png(1024px)가 있으면 .icns로 만들어 넣음 (알림·Finder에 보임)
  local icon_key=""
  if [[ -f "$src/AppIcon.png" ]]; then
    local iconset=$(mktemp -d)/AppIcon.iconset
    mkdir -p "$iconset" "$app/Contents/Resources"
    # 가장 큰 건 512px 한 장만 (256@2x). 1024px와 같은 크기 중복을 빼서 용량 절약
    for sz in 16 32 128 256; do
      sips -z $sz $sz "$src/AppIcon.png" --out "$iconset/icon_${sz}x${sz}.png" >/dev/null
      sips -z $((sz*2)) $((sz*2)) "$src/AppIcon.png" --out "$iconset/icon_${sz}x${sz}@2x.png" >/dev/null
    done
    iconutil -c icns "$iconset" -o "$app/Contents/Resources/AppIcon.icns"
    rm -rf "$(dirname "$iconset")"
    icon_key="<key>CFBundleIconFile</key><string>AppIcon</string>"
  fi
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
  $icon_key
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
  payday)  build_app PaydayPet PaydayPet "월급 만 원" local.desktoppet.payday ;;
  devmon)  build_app DevMon DevMon "데브몬" local.desktoppet.devmon ;;
  all)
    build_app Rudolph Rudolph "루돌프" local.desktoppet.rudolph
    build_app TravelPlane TravelPlane "여행 비행기" local.desktoppet.travel
    build_app PaydayPet PaydayPet "월급 만 원" local.desktoppet.payday
    build_app DevMon DevMon "데브몬" local.desktoppet.devmon
    ;;
  *) echo "사용법: ./build.sh [rudolph|travel|payday|devmon]"; exit 1 ;;
esac
