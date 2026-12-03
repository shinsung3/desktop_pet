# Desktop Pet 🦌✈️💰🖥

맥 화면 위를 자유롭게 돌아다니는 픽셀 펫 4마리입니다. 펫마다 **서로 다른 앱**이라 원하는 것만 켜도 되고, 다 같이 켜도 됩니다.

| 펫 | 하는 일 | 메뉴바 아이콘 |
|---|---|---|
| **루돌프** (`Rudolph`) | 크리스마스 전용. 클릭하면 크리스마스 D-day | 🦌 |
| **여행 비행기** (`TravelPlane`) | 클릭하면 내가 정한 여행 날짜까지 D-day | ✈️ |
| **월급 만 원** (`PaydayPet`) | 다리 달린 만 원짜리. 클릭하면 돈이 우수수 떨어지면서 월급날 D-day | 💰 |
| **데브몬** (`DevMon`) | 개발 PC 프로세스 감시. CPU·메모리 급증, 중복 서버, 빌드 찌꺼기를 찾아 PID를 알려 주고 kill -9 | 🖥 |

### 루돌프
![루돌프](previews/rudolph.png)

### 여행 비행기
![여행 비행기](previews/travel.png)

### 월급 만 원
![월급 만 원](previews/payday.png)

### 데브몬
![데브몬](previews/devmon.png)

---

## 준비물

- macOS 13 이상
- Swift 컴파일러: Xcode나 Command Line Tools가 있으면 됩니다. 없으면 아래 명령으로 설치하세요.

```bash
xcode-select --install
```

## 빌드

```bash
./build.sh            # 모든 펫 빌드
./build.sh rudolph    # 루돌프만
./build.sh travel     # 여행 비행기만
./build.sh payday     # 월급 만 원만
./build.sh devmon     # 데브몬만
```

빌드한 앱은 `build/` 폴더에 생깁니다.

```
build/Rudolph.app
build/TravelPlane.app
build/PaydayPet.app
build/DevMon.app
```

## 실행

각각 따로 실행하면 됩니다.

```bash
open build/Rudolph.app       # 루돌프
open build/TravelPlane.app   # 여행 비행기
open build/PaydayPet.app     # 월급 만 원
open build/DevMon.app        # 데브몬
```

Finder에서 `build` 폴더에 있는 앱을 더블클릭해도 됩니다. Dock 아이콘은 없고, 메뉴바에 🦌 / ✈️ / 💰 / 🖥 아이콘이 생깁니다.

**종료하기**: 메뉴바 아이콘 → `종료`. 터미널에서는 아래처럼 끌 수도 있습니다.

```bash
pkill -x Rudolph
pkill -x TravelPlane
pkill -x PaydayPet
pkill -x DevMon
```

## 사용법

### 같이 쓰는 조작

| 동작 | 결과 |
|---|---|
| 그냥 두기 | 화면 어디든 옆으로, 위아래로, 대각선으로 날아다니다가 가끔 멈춰서 구름 위에서 쉬거나 잠을 잡니다 |
| **클릭** | 하트가 나오고 D-day 말풍선이 4초 동안 뜹니다 |
| **드래그** | 들어서 옮길 수 있습니다. 휙 던지면 미끄러지듯 날아갑니다 |
| **우클릭** | 재우기/깨우기, "…로 보내기 (삭제)"(펫 하나 없애기) |
| 메뉴바 → 추가 | 펫을 한 마리 더 불러옵니다 |
| 메뉴바 → 모두 불러오기 | 다른 화면에 가 있는 펫들이 마우스 커서 쪽으로 날아옵니다 |

### 🦌 루돌프

- 클릭하면 **크리스마스(12/25)까지 남은 날**을 보여 줍니다. 24일에는 "내일이에요", 25일에는 "메리 크리스마스!"라고 나옵니다.
- 빨간 코가 은은하게 빛납니다.
- 루돌프를 추가할 때마다 목걸이 색이 바뀝니다.

### ✈️ 여행 비행기

1. 메뉴바 ✈️ → **`여행 D-day 설정…`**을 누릅니다. 처음 실행할 때는 이 창이 자동으로 뜹니다.
2. 여행 이름(예: `제주도 여행`, 10자까지)을 쓰고, 달력에서 날짜를 고른 뒤 **저장**을 누릅니다.
3. 비행기를 클릭하면 `제주도 여행(12/20)까지 D-17`처럼 남은 날을 알려 줍니다.

- 메뉴바 ✈️ 메뉴 맨 위에서도 남은 날을 바로 볼 수 있습니다.
- 여행 당일에는 "출발!", 여행이 지나면 `D+3`처럼 지난 날짜를 보여 줍니다.
- 설정 창의 **삭제** 버튼으로 여행 날짜를 지울 수 있습니다.
- 클릭하면 하트와 함께 폴짝 뛰고, 날 때는 프로펠러가 돌면서 꼬리에 작은 구름이 남습니다.

### 💰 월급 만 원

1. 메뉴바 💰 → **`월급날 설정…`**을 누릅니다. 처음 실행할 때는 이 창이 자동으로 뜹니다.
2. 매달 월급날(1~31일)을 고르고 저장합니다. 그 달에 없는 날(예: 31일)이면 말일로 계산합니다.
3. **주말이면 금요일로 앞당기기**를 켜 두면, 월급날이 토요일이나 일요일일 때 그 앞 금요일을 월급날로 칩니다. 공휴일은 따지지 않습니다.
4. 만 원을 클릭하면 하트와 함께 폴짝 뛰면서 **동전과 지폐가 우수수 떨어지고**, `월급날(12/25)까지 D-22`처럼 남은 날을 알려 줍니다.

- 초록색 만 원짜리 지폐가 다리로 뚜벅뚜벅 화면 여기저기를 걸어다니다가, 가끔 동전을 흘립니다.
- 멈추면 앉아서 쉬거나 잠을 잡니다. 다른 펫보다 크기가 작습니다.
- **월급날 당일**에는 하루 종일 돈이 쏟아지고, 말풍선에 "월급날!"이 나옵니다.
- 메뉴바 💰 메뉴 맨 위에서도 다음 월급날과 남은 날을 볼 수 있습니다.

### 🖥 데브몬

개발 PC를 돌아다니며 내 프로세스를 지켜보다가 문제가 생기면 알려 주는 펫입니다. 다른 펫과 달리 날지 않고 화면 아래를 걸어다닙니다.

| 펫 모습 | 뜻 |
|---|---|
| 평소 (걷기·앉기·졸기) | 다 괜찮음 |
| 🔴 빨간 경고등 + 점프 + 땀 | CPU·메모리를 갑자기 많이 먹는 프로세스가 있음. macOS 알림도 한 번 옴 |
| 🟡 두리번 | 같은 서버(같은 Java main class)가 여러 개 떠 있음. 예: 8080 중복 |
| ⚪ 정리할 거 | IDE 빌드가 끝났는데 남은 javac 같은 고아 프로세스 (PPID 1) |
| 초록 반짝 | 문제 해결 |

- **클릭**하면 상태 패널이 뜹니다. 지금 문제, CPU 그래프(최근 2분), 급증·중복·고아 목록, CPU·메모리 상위 5개를 보여 줍니다.
  - 줄마다 **kill -9** → 그 자리에서 "정말 끌까요?"를 한 번 더 누르면 바로 꺼집니다.
  - 중복·고아는 **전체 kill**로 한 번에 끌 수 있습니다.
  - 내 계정 프로세스만 끌 수 있고, PID 1과 데브몬 자신은 버튼이 꺼져 있습니다. 자동으로 끄는 일은 없습니다.
- **우클릭**: 상태 보기, 대시보드 보기(브라우저, python3 필요), 재우기, 경고 30분 끄기, 데브몬 삭제(종료)
- **메뉴바 🖥**: 아이콘이 상태에 따라 🖥 / 🧹 / ⚠️ / 🔥 / 🔕로 바뀝니다. 알림 받기를 켜고 끌 수 있습니다.

감지 기준 (`DevMon/main.swift`의 `Config`에서 바꿀 수 있음)

| 경고 | 기준 |
|---|---|
| CPU 급증 | 1분 평균 40% 미만이던 프로세스가 3번(약 9초) 연속 95% 이상 |
| CPU 계속 높음 | 300% 이상 1분, 또는 95% 이상 5분 |
| 메모리 급증 | 1분 사이 +1GB 이상 (5분 동안 경고 유지) |
| 메모리 과다 | 16GB 이상 |
| 중복 서버 | 같은 main class가 2개 이상이고, 포트 없는 인스턴스가 있거나 같은 포트를 같이 씀 (서로 다른 포트면 일부러 띄운 걸로 봄) |

- 뜬 지 30초 안 된 프로세스는 급증으로 안 봅니다 (기동 직후 튐 무시).
- Gradle·javac 같은 빌드 도구는 급증으로 안 보고, 10분 넘게 계속 높을 때만 경고합니다.

![데브몬 상태 패널](previews/devmon-panel.png)

개발용 명령

```bash
./build/DevMon.app/Contents/MacOS/DevMon --dump          # 지금 판정 결과를 JSON으로
./build/DevMon.app/Contents/MacOS/DevMon --selftest      # 판정 규칙 자체 테스트
DEVMON_DEBUG=1 ./build/DevMon.app/Contents/MacOS/DevMon  # 상태 바뀔 때마다 로그
```

## 친구들에게 나눠주기

```bash
./package.sh
```

`dist/` 폴더에 보낼 파일이 만들어집니다. zip 하나씩 카카오톡, 메일, AirDrop 등으로 보내면 됩니다. 각 zip 안에 받는 사람용 안내문이 들어 있습니다.

| 파일 | 대상 | 크기 |
|---|---|---|
| `Rudolph-mac.zip` | 맥 (애플 실리콘 + 인텔) | 약 150KB |
| `TravelPlane-mac.zip` | 맥 | 약 150KB |
| `PaydayPet-mac.zip` | 맥 | 약 170KB |
| `DevMon-mac.zip` | 맥 (사용법 안내문 포함) | 약 1.3MB |
| `Rudolph-windows.zip` | 윈도우 10/11 (64비트) | 약 58MB |

**받는 사람이 처음 열 때**

- **맥**: 애플 개발자 서명이 없어서 처음엔 "확인되지 않은 개발자" 경고가 뜹니다. 앱을 **오른쪽 클릭 → 열기 → 열기**를 누르면 됩니다. 안 되면 시스템 설정 → 개인정보 보호 및 보안에서 **그래도 열기**를 누르세요.
- **윈도우**: "Windows의 PC 보호" 창이 뜨면 **추가 정보 → 실행**을 누르세요. .NET은 따로 설치하지 않아도 됩니다.

**참고**

- 윈도우 버전은 지금 루돌프만 있습니다. 코드는 `Windows/Rudolph/`, 빌드 방법은 [Windows/README.md](Windows/README.md)를 보세요. `dotnet`이 설치돼 있으면 `package.sh`가 exe를 새로 빌드하고, 없으면 `Windows/Rudolph/publish/Rudolph.exe`에 이미 있는 파일을 씁니다.
- 경고 없이 바로 열리게 하려면 서명이 필요합니다. 맥은 Apple Developer Program(연 $99) 가입 후 공증(notarize)을, 윈도우는 코드 서명 인증서를 받아야 합니다.
- 카카오톡이 큰 파일(58MB)을 막으면 Google Drive나 GitHub Releases에 올리고 링크를 보내세요.

## 로그인할 때 자동으로 켜기

시스템 설정 → 일반 → 로그인 항목 → `+`를 눌러 `build/` 안에서 원하는 펫 앱을 추가하세요. 원하는 앱만 추가하면 됩니다.

## 프로젝트 구조

```
Rudolph/main.swift       루돌프 (AppKit, 파일 하나)
TravelPlane/main.swift   여행 비행기 (AppKit, 파일 하나)
PaydayPet/main.swift     월급 만 원 (AppKit, 파일 하나)
DevMon/main.swift        데브몬 (AppKit, 파일 하나 + 대시보드 dashboard.py, 앱 아이콘 AppIcon.png)
build.sh                 빌드 스크립트 → build/*.app
package.sh               나눠줄 zip 만들기 → dist/
dist-readme/             zip에 같이 넣는 받는 사람용 안내문
Windows/Rudolph/         루돌프 윈도우 버전 (C# WinForms)
previews/                README용 미리보기 이미지
```

- 그림은 각 파일의 `Sprites.body`에 글자로 그려져 있습니다. 글자를 바꾸면 모양이 바뀌고, 외곽선은 코드가 자동으로 둘러 줍니다.
- 속도, 크기, 말풍선 시간 같은 값은 각 파일 위쪽의 `Config`에서 바꿀 수 있습니다.
- 그림을 바꾼 뒤 미리보기 이미지를 다시 만들려면 아래 명령을 쓰세요.

```bash
./build/Rudolph.app/Contents/MacOS/Rudolph --render previews/rudolph.png
./build/TravelPlane.app/Contents/MacOS/TravelPlane --render previews/travel.png
./build/PaydayPet.app/Contents/MacOS/PaydayPet --render previews/payday.png
./build/DevMon.app/Contents/MacOS/DevMon --render previews/devmon.png
./build/DevMon.app/Contents/MacOS/DevMon --render-panel previews/devmon-panel.png
```
