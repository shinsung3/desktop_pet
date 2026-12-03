#!/bin/bash
# 데브몬 설치: Finder에서 더블클릭하면 됨
# 하는 일: DevMon.app을 응용 프로그램 폴더로 복사 → 서명 경고 풀기 → 실행 → (원하면) 로그인할 때 자동 실행
set -e
SRC="$(cd "$(dirname "$0")" && pwd)"
APP="DevMon.app"

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  데브몬 설치"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

if [ ! -d "$SRC/$APP" ]; then
  echo "❌ $APP 가 이 파일과 같은 폴더에 없어요. zip을 풀고 그 폴더에서 실행하세요."
  read -n 1 -s -r -p "아무 키나 누르면 닫혀요"; exit 1
fi

# 1) 설치 위치: /Applications에 쓸 수 있으면 거기, 아니면 ~/Applications
DEST="/Applications"
[ -w "$DEST" ] || { DEST="$HOME/Applications"; mkdir -p "$DEST"; }

# 2) 이미 실행 중이면 끄고 덮어쓰기
pkill -x DevMon 2>/dev/null && sleep 0.5 || true
rm -rf "$DEST/$APP"
cp -R "$SRC/$APP" "$DEST/"
echo "✅ $DEST/$APP 에 복사"

# 3) 인터넷에서 받은 표시 지우기 → "확인되지 않은 개발자" 경고 없이 열림
xattr -cr "$DEST/$APP" 2>/dev/null || true
echo "✅ 서명 경고 풀기"

# 4) 실행
open "$DEST/$APP"
echo "✅ 실행! 화면 아래에 데브몬이 나타나고, 메뉴바에 🖥 아이콘이 생겨요."
echo "   (알림 허용 창이 뜨면 '허용'을 눌러 주세요)"

# 5) 로그인할 때 자동 실행 (선택)
echo ""
read -r -p "맥을 켤 때 데브몬도 자동으로 켤까요? [y/N] " yn
if [[ "$yn" =~ ^[Yy] ]]; then
  if osascript -e "tell application \"System Events\" to make login item at end with properties {path:\"$DEST/$APP\", hidden:false}" >/dev/null 2>&1; then
    echo "✅ 로그인 항목에 추가 (끄려면: 시스템 설정 → 일반 → 로그인 항목)"
  else
    echo "⚠️  자동 추가에 실패했어요. 시스템 설정 → 일반 → 로그인 항목 → + 에서 $DEST/$APP 을 추가하세요."
  fi
fi

echo ""
echo "🎉 설치 완료!"
echo "   - 펫 클릭: 상태 패널 (kill -9)"
echo "   - 오른쪽 클릭: 대시보드 보기, 경고 끄기, 데브몬 삭제(종료)"
echo ""
read -n 1 -s -r -p "아무 키나 누르면 닫혀요" || true
exit 0
