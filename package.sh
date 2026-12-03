#!/bin/zsh
# 친구들에게 나눠줄 파일 만들기 → dist/
#   dist/Rudolph-mac.zip        루돌프 (맥, 애플 실리콘 + 인텔)
#   dist/TravelPlane-mac.zip    여행 비행기 (맥)
#   dist/PaydayPet-mac.zip      월급 만 원 (맥)
#   dist/DevMon-mac.zip         데브몬 (맥, 개발 PC 프로세스 감시)
#   dist/Rudolph-windows.zip    루돌프 (윈도우, Rudolph.exe 하나)
set -e
cd "$(dirname "$0")"
rm -rf dist && mkdir -p dist

# 맥: 유니버설로 빌드해서 zip (ditto는 앱 묶음을 망가뜨리지 않고 압축함)
UNIVERSAL=1 ./build.sh all
for exe in Rudolph TravelPlane PaydayPet DevMon; do
  stage=$(mktemp -d)
  cp -R "build/$exe.app" "$stage/"
  cp "dist-readme/맥에서-처음-여는-법.txt" "$stage/"
  [[ $exe == DevMon ]] && cp "dist-readme/데브몬-사용법.txt" "dist-readme/데브몬-설치.command" "$stage/"
  ditto -c -k --norsrc --noextattr "$stage" "dist/$exe-mac.zip"
  rm -rf "$stage"
done

# 윈도우: dotnet이 있으면 새로 빌드, 없으면 이미 만들어 둔 exe 사용
WIN_DIR=Windows/Rudolph
if command -v dotnet >/dev/null 2>&1; then
  (cd $WIN_DIR && dotnet publish -c Release -r win-x64 --self-contained -p:PublishSingleFile=true -o publish)
fi
if [[ -f $WIN_DIR/publish/Rudolph.exe ]]; then
  stage=$(mktemp -d)
  cp $WIN_DIR/publish/Rudolph.exe "$stage/"
  cp dist-readme/windows-README.txt "$stage/README.txt"   # 윈도우는 zip 속 한글 파일명이 깨질 수 있어 영문 이름
  ditto -c -k --norsrc --noextattr "$stage" dist/Rudolph-windows.zip
  rm -rf "$stage"
else
  echo "⚠️  Rudolph.exe 없음: .NET 8 SDK 설치 후 다시 실행하세요 (brew install --cask dotnet-sdk)"
fi

echo
ls -lh dist
