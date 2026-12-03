import AppKit

// 월급 D-day 돈주머니 펫
// 날개 달린 돈주머니가 화면을 날아다니며 가끔 동전을 흘림.
// 클릭하면 하트 + 폴짝 + 동전·지폐가 우수수 + 월급날 D-day 말풍선.
// 월급날 당일엔 하루 종일 돈이 쏟아짐. 월급날은 메뉴바 💰 → "월급날 설정…" 에서 정함.

// MARK: - 설정값

enum Config {
    static let px: CGFloat = 3                               // 픽셀 1칸 = 화면 3pt
    static let windowSize = CGSize(width: 220, height: 250)  // 펫 창 크기 (돈 떨어질 공간 + 말풍선)
    static let flySpeed: ClosedRange<CGFloat> = 70...150     // 날아다니는 속도 (pt/s)
    static let maxThrow: CGFloat = 2200                      // 던지기 최대 속도
    static let fps: Double = 60
    static let bubbleDuration: CGFloat = 4                   // 말풍선 표시 시간 (초)
    static let hopHeight: CGFloat = 26                       // 클릭했을 때 폴짝 높이
    static let hopTime: CGFloat = 0.5
}

enum PetState { case fly, hover, rest, sleep, glide, dragged }

// MARK: - 픽셀 스프라이트

enum Sprites {
    // 정면을 보는 돈주머니 (21 x 19). 외곽선과 날개는 코드에서 그려줌.
    // Y 주머니  y 그림자  T 끈  E 눈  C 볼  M 입  G ₩ 기호
    static let body: [String] = [
        "........Y.Y.Y........",
        ".......YYYYYYY.......",
        "........TTTTT........",
        ".........YYY.........",
        "......YYYYYYYYY......",
        "....YYYYYYYYYYYYY....",
        "...YYYYYYYYYYYYYYY...",
        "..YYYYYEYYYYYEYYYYY..",
        "..YYYYYEYYYYYEYYYYY..",
        ".YYYYCYYYYMYYYYCYYYY.",
        ".YYYYYYYYYYYYYYYYYYY.",
        ".YYYYYYGYYYYYGYYYYYY.",
        ".YYYYYYGGGGGGGYYYYYY.",
        ".YYYYYYYGYGYGYYYYYYY.",
        ".YYYYYYGGGGGGGYYYYYY.",
        "..YYYYYYYGYGYYYYYYY..",
        "..yyYYYYYYYYYYYYYyy..",
        "...yyyyyyyyyyyyyyy...",
        ".....yyyyyyyyyyy.....",
    ]

    // 왼쪽 날개 (5 x 5). 오른쪽은 좌우 반전.
    static let wingUp = ["W....", "WW...", "WWW..", "wWWW.", ".wWWW"]
    static let wingDown = [".wWWW", "wWWW.", "WWW..", "WW...", "W...."]

    static let wingW = 5
    static let cols = 21 + wingW * 2 + 2   // 몸 + 양쪽 날개 + 외곽선 여백
    static let rows = 19 + 2
    static var width: CGFloat { CGFloat(cols) * Config.px }
    static var height: CGFloat { CGFloat(rows) * Config.px }

    struct Pose {
        var wingsUp = true
        var eyesClosed = false
    }

    private static var cache: [String: [[Character]]] = [:]

    static func frame(_ p: Pose) -> [[Character]] {
        let key = "\(p.wingsUp)\(p.eyesClosed)"
        if let g = cache[key] { return g }

        var g = Array(repeating: Array(repeating: Character("."), count: cols), count: rows)
        let top = 1, left = 1 + wingW

        // 날개 (몸 양옆, 위로 펄럭 / 아래로 펄럭)
        let wing = p.wingsUp ? wingUp : wingDown
        let wingTop = top + (p.wingsUp ? 3 : 7)
        for (r, line) in wing.enumerated() {
            for (c, ch) in line.enumerated() where ch != "." {
                g[wingTop + r][1 + c] = ch                          // 왼쪽
                g[wingTop + r][cols - 2 - c] = ch                   // 오른쪽 (반전)
            }
        }

        for (r, line) in body.enumerated() {
            for (c, ch) in line.enumerated() where ch != "." { g[r + top][c + left] = ch }
        }

        if p.eyesClosed {
            for ex in [7, 13] {
                g[top + 7][left + ex] = "Y"
                g[top + 8][left + ex] = "Y"
                for dx in -1...1 { g[top + 8][left + ex + dx] = "k" }
            }
        }

        // 자동 외곽선
        let src = g
        for r in 0..<rows {
            for c in 0..<cols where src[r][c] == "." {
                let nb = [(r - 1, c), (r + 1, c), (r, c - 1), (r, c + 1)]
                if nb.contains(where: { $0.0 >= 0 && $0.0 < rows && $0.1 >= 0 && $0.1 < cols && src[$0.0][$0.1] != "." }) {
                    g[r][c] = "K"
                }
            }
        }
        cache[key] = g
        return g
    }

    static func color(_ ch: Character) -> NSColor? {
        switch ch {
        case "K": return hex(0x5A3A12)
        case "Y": return hex(0xF0C24B)
        case "y": return hex(0xC9962E)
        case "T": return hex(0x8A5A2B)
        case "E", "k": return hex(0x1B1B1B)
        case "C": return hex(0xFF9AA8)
        case "M": return hex(0x7A3B1A)
        case "G": return hex(0x3E8E3E)
        case "W": return hex(0xFFFFFF)
        case "w": return hex(0xD9E4F0)
        default: return nil
        }
    }

    // 쉬거나 잘 때 올라타는 구름 (30 x 8)
    static let cloud: [String] = {
        func w(_ n: Int) -> String { String(repeating: "W", count: n) }
        func s(_ n: Int) -> String { String(repeating: "S", count: n) }
        return [
            ".........OOOO.........OOO.....",
            "...OOO..OWWWWO..OOO..OWWWO....",
            "..OWWWOOWWWWWWOOWWWOOWWWWWOO..",
            ".O" + w(26) + "O.",
            "O" + w(28) + "O",
            "OSS" + w(23) + "SSSO",
            ".O" + s(26) + "O.",
            ".." + String(repeating: "O", count: 26) + "..",
        ]
    }()

    static func cloudColor(_ ch: Character) -> NSColor? {
        switch ch {
        case "O": return hex(0x8A9BB5)
        case "W": return hex(0xFFFFFF)
        case "S": return hex(0xDCE5F2)
        default: return nil
        }
    }

    // 파티클
    static let heart = ["XX.XX", "XXXXX", "XXXXX", ".XXX.", "..X.."]
    static let zzz = ["XXXX", "..X.", ".X..", "XXXX"]
    static let sparkle = ["..X..", "..X..", "XXXXX", "..X..", "..X.."]
    static let coin = [".ooo.", "oXhXo", "oXXXo", "oXXXo", ".ooo."]
    static let bill = ["ooooooooo", "oXXXXXXXo", "oXXhhhXXo", "oXXXXXXXo", "ooooooooo"]

    static let coinPalette: [Character: NSColor] = ["o": hex(0xB07A14), "X": hex(0xFFD54A), "h": hex(0xFFF3B0)]
    static let billPalette: [Character: NSColor] = ["o": hex(0x2E6B34), "X": hex(0x7CC47A), "h": hex(0xD8F2C8)]
}

func hex(_ v: Int) -> NSColor {
    NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
            blue: CGFloat(v & 0xFF) / 255, alpha: 1)
}

// MARK: - 월급날 계산

enum Payday {
    private static let dayKey = "payDay", advanceKey = "payAdvance"

    /// 매달 월급날 (1~31). 그 달에 없는 날이면 말일.
    static var day: Int {
        let d = UserDefaults.standard.integer(forKey: dayKey)
        return (1...31).contains(d) ? d : 25
    }
    /// 월급날이 주말이면 금요일로 앞당기기
    static var advanceOnWeekend: Bool {
        UserDefaults.standard.object(forKey: advanceKey) as? Bool ?? true
    }
    static var isConfigured: Bool { UserDefaults.standard.object(forKey: dayKey) != nil }

    static func save(day: Int, advanceOnWeekend: Bool) {
        UserDefaults.standard.set(day, forKey: dayKey)
        UserDefaults.standard.set(advanceOnWeekend, forKey: advanceKey)
    }

    static var cal: Calendar { Calendar.current }

    /// 해당 달의 실제 월급날
    static func payday(inMonthOf date: Date) -> Date {
        let ym = cal.dateComponents([.year, .month], from: date)
        let last = cal.range(of: .day, in: .month, for: date)?.count ?? 28
        var p = cal.date(from: DateComponents(year: ym.year, month: ym.month, day: min(day, last)))!
        if advanceOnWeekend {
            while [1, 7].contains(cal.component(.weekday, from: p)) {   // 1 = 일, 7 = 토
                p = cal.date(byAdding: .day, value: -1, to: p)!
            }
        }
        return p
    }

    /// 오늘 이후(오늘 포함) 가장 가까운 월급날
    static func next(now: Date = Date()) -> Date {
        let today = cal.startOfDay(for: now)
        let thisMonth = payday(inMonthOf: today)
        if thisMonth >= today { return thisMonth }
        let first = cal.date(from: cal.dateComponents([.year, .month], from: today))!
        return payday(inMonthOf: cal.date(byAdding: .month, value: 1, to: first)!)
    }

    static func daysLeft(now: Date = Date()) -> Int {
        cal.dateComponents([.day], from: cal.startOfDay(for: now), to: next(now: now)).day ?? 0
    }

    static var isToday: Bool { daysLeft() == 0 }

    /// 말풍선 (윗줄, 큰 글씨)
    static func text(now: Date = Date()) -> (String, String) {
        let p = next(now: now)
        let md = "\(cal.component(.month, from: p))/\(cal.component(.day, from: p))"
        switch daysLeft(now: now) {
        case 0:  return ("통장 확인하세요!", "월급날!")
        case 1:  return ("내일 월급 들어와요!", "D-1")
        case let d: return ("월급날(\(md))까지", "D-\(d)")
        }
    }

    static var summary: String {
        let (_, big) = text()
        let p = next()
        return "월급날 \(cal.component(.month, from: p))/\(cal.component(.day, from: p)) · \(big)"
    }
}

struct Particle {
    var sprite: [String]
    var pos: CGPoint
    var vel: CGVector
    var age: CGFloat = 0
    var life: CGFloat
    var palette: [Character: NSColor]
    var scale: CGFloat
    var gravity: CGFloat = 0   // 아래로 떨어지는 힘
    var sway: CGFloat = 0      // 지폐처럼 좌우로 살랑살랑
    var swaySeed: CGFloat = .random(in: 0...6)
    var bobs = true            // 둥실둥실을 따라갈지
}

// MARK: - 펫 뷰

final class PetView: NSView {
    weak var pet: Pet?
    override func draw(_ dirtyRect: NSRect) { pet?.draw(in: bounds) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { pet?.mouseDown(event) }
    override func mouseDragged(with event: NSEvent) { pet?.mouseDragged(event) }
    override func mouseUp(with event: NSEvent) { pet?.mouseUp(event) }
    override func rightMouseDown(with event: NSEvent) { pet?.showMenu(event, in: self) }
}

// MARK: - 펫

final class Pet {
    let window: NSPanel
    let view: PetView

    var pos: CGPoint           // 창 원점(전역 좌표)
    var vel = CGVector.zero
    var target = CGPoint.zero
    var speed: CGFloat = 100
    var dir: CGFloat = 1
    var tilt: CGFloat = 0
    var state: PetState = .hover
    var stateTime: CGFloat = 0
    var stateDuration: CGFloat = 2
    var clock: CGFloat = .random(in: 0...10)

    var flapPhase: CGFloat = 0
    var squash: CGFloat = 1
    var hopT: CGFloat = -1     // 0...hopTime 동안 폴짝 (음수면 안 뜀)
    var blinkTimer: CGFloat = .random(in: 2...5)
    var blinking: CGFloat = 0
    var particles: [Particle] = []
    var zzzTimer: CGFloat = 0
    var dripTimer: CGFloat = .random(in: 1...3)
    var bubbleAge: CGFloat = .infinity
    var fade: CGFloat = 0      // 0 → 1 서서히 나타나기
    var leaving = false

    var dragOffset = CGPoint.zero
    var dragStart = CGPoint.zero
    var dragSamples: [(CGPoint, TimeInterval)] = []

    var onRemove: ((Pet) -> Void)?

    static var W: CGFloat { Config.windowSize.width }
    static var H: CGFloat { Config.windowSize.height }
    static let baseY: CGFloat = 64                 // 창 바닥에서 주머니까지 (아래는 돈이 떨어지는 공간)
    static let cloudLift: CGFloat = 12             // 구름 위에 앉을 때 올라가는 높이

    init(at origin: CGPoint) {
        self.pos = origin
        window = NSPanel(contentRect: NSRect(origin: origin, size: Config.windowSize),
                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.isMovable = false
        window.hidesOnDeactivate = false
        window.alphaValue = 0

        view = PetView(frame: NSRect(origin: .zero, size: Config.windowSize))
        window.contentView = view
        view.pet = self
        dir = Bool.random() ? 1 : -1
        window.orderFrontRegardless()
    }

    // MARK: 화면 영역

    var currentScreen: NSScreen {
        let center = CGPoint(x: pos.x + Pet.W / 2, y: pos.y + Pet.baseY + 30)
        return NSScreen.screens.first { $0.frame.contains(center) }
            ?? NSScreen.screens.min { dist($0.frame, center) < dist($1.frame, center) }
            ?? NSScreen.main!
    }

    private func dist(_ r: CGRect, _ p: CGPoint) -> CGFloat {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX), dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return dx * dx + dy * dy
    }

    /// 창 원점이 움직일 수 있는 범위 (주머니 몸이 화면 안에 있도록)
    static func area(of screen: NSScreen) -> CGRect {
        let vf = screen.visibleFrame
        let side = (W - Sprites.width) / 2 - 4
        let minY = vf.minY - baseY
        let maxY = vf.maxY - (baseY + Sprites.height + cloudLift + 6)
        return CGRect(x: vf.minX - side, y: minY, width: vf.width - W + side * 2, height: max(10, maxY - minY))
    }

    var area: CGRect { Pet.area(of: currentScreen) }

    func randomTarget() -> CGPoint {
        let a = area
        for _ in 0..<10 {
            let p: CGPoint
            switch Double.random(in: 0..<1) {
            case ..<0.3: p = CGPoint(x: .random(in: a.minX...a.maxX), y: pos.y)               // 옆으로
            case ..<0.5: p = CGPoint(x: pos.x, y: .random(in: a.minY...a.maxY))               // 위아래로
            default:     p = CGPoint(x: .random(in: a.minX...a.maxX), y: .random(in: a.minY...a.maxY)) // 대각선
            }
            let c = CGPoint(x: min(max(p.x, a.minX), a.maxX), y: min(max(p.y, a.minY), a.maxY))
            if hypot(c.x - pos.x, c.y - pos.y) > 120 { return c }
        }
        return CGPoint(x: a.midX, y: a.midY)
    }

    // MARK: 상태

    func enter(_ s: PetState, duration: CGFloat? = nil) {
        state = s
        stateTime = 0
        switch s {
        case .fly:   target = randomTarget(); speed = .random(in: Config.flySpeed); stateDuration = 20
        case .hover: stateDuration = duration ?? .random(in: 1.5...4)
        case .rest:  stateDuration = duration ?? .random(in: 4...8)
        case .sleep: stateDuration = duration ?? .random(in: 10...25)
        default:     stateDuration = .infinity
        }
    }

    func pickNext() {
        switch Double.random(in: 0..<1) {
        case ..<0.6:  enter(.fly)
        case ..<0.82: enter(.hover)
        case ..<0.93: enter(.rest)
        default:      enter(.sleep)
        }
    }

    // MARK: 매 프레임

    func tick(_ dt: CGFloat) {
        stateTime += dt
        clock += dt
        let a = area

        switch state {
        case .fly:
            let dx = target.x - pos.x, dy = target.y - pos.y
            let d = hypot(dx, dy)
            let want = speed * min(1, d / 90)
            let desired = d > 0.5 ? CGVector(dx: dx / d * want, dy: dy / d * want) : .zero
            let k = min(1, dt * 2.5)
            vel.dx += (desired.dx - vel.dx) * k
            vel.dy += (desired.dy - vel.dy) * k
            pos.x += vel.dx * dt
            pos.y += vel.dy * dt
            if d < 8 || stateTime > stateDuration { pickNext() }

        case .hover, .rest, .sleep:
            let damp = pow(0.03, dt)
            vel.dx *= damp; vel.dy *= damp
            pos.x += vel.dx * dt
            pos.y += vel.dy * dt
            if state == .sleep {
                zzzTimer -= dt
                if zzzTimer <= 0 {
                    zzzTimer = 1.2
                    spawn(Sprites.zzz, color: hex(0x7A8CA8), scale: 2,
                          at: CGPoint(x: Pet.W / 2 + 34, y: Pet.baseY + 58), vel: CGVector(dx: 8, dy: 22), life: 2.2)
                }
            }
            if stateTime > stateDuration { state == .sleep ? enter(.hover, duration: 1) : pickNext() }

        case .glide:
            pos.x += vel.dx * dt
            pos.y += vel.dy * dt
            let damp = pow(0.25, dt)
            vel.dx *= damp; vel.dy *= damp
            if pos.x < a.minX { pos.x = a.minX; vel.dx = abs(vel.dx) * 0.6 }
            if pos.x > a.maxX { pos.x = a.maxX; vel.dx = -abs(vel.dx) * 0.6 }
            if pos.y < a.minY { pos.y = a.minY; vel.dy = abs(vel.dy) * 0.6 }
            if pos.y > a.maxY { pos.y = a.maxY; vel.dy = -abs(vel.dy) * 0.6 }
            if hypot(vel.dx, vel.dy) < 25 { enter(.hover, duration: .random(in: 0.8...2)) }

        case .dragged:
            break
        }

        if state != .dragged {
            pos.x = min(max(pos.x, a.minX), a.maxX)
            pos.y = min(max(pos.y, a.minY), a.maxY)
        }
        if (state == .fly || state == .glide), abs(vel.dx) > 12 { dir = vel.dx > 0 ? 1 : -1 }

        // 돈 흘리기: 평소엔 날 때 가끔 동전 하나, 월급날엔 계속 우수수
        dripTimer -= dt
        if dripTimer <= 0 {
            if Payday.isToday && state != .sleep {
                dropMoney(count: 2)
                dripTimer = 0.35
            } else if state == .fly {
                dropMoney(count: 1, billChance: 0)
                dripTimer = .random(in: 1.5...3.5)
            } else {
                dripTimer = 0.5
            }
        }

        // 날개: 날 때 빠르게 퍼덕, 떠 있을 땐 천천히, 구름 위에선 접기
        let flap: CGFloat
        switch state {
        case .fly, .glide: flap = 9
        case .dragged: flap = 14
        case .hover: flap = 4
        case .rest, .sleep: flap = 0
        }
        flapPhase += dt * flap

        // 날아가는 쪽으로 살짝 기울기
        let wantTilt: CGFloat = (state == .fly || state == .glide)
            ? max(-0.18, min(0.18, -vel.dx / 900))
            : (state == .dragged ? sin(clock * 10) * 0.1 : 0)
        tilt += (wantTilt - tilt) * min(1, dt * 6)

        if hopT >= 0 {
            hopT += dt
            if hopT >= Config.hopTime { hopT = -1; squash = 1.25 }
        }
        squash += (1 - squash) * min(1, dt * 10)

        blinkTimer -= dt
        if blinkTimer <= 0 { blinking = 0.15; blinkTimer = .random(in: 2...6) }
        if blinking > 0 { blinking -= dt }
        bubbleAge += dt

        for i in particles.indices {
            particles[i].age += dt
            particles[i].vel.dy -= particles[i].gravity * dt
            let sway = sin(particles[i].age * 5 + particles[i].swaySeed) * particles[i].sway
            particles[i].pos.x += (particles[i].vel.dx + sway) * dt
            particles[i].pos.y += particles[i].vel.dy * dt
        }
        particles.removeAll { $0.age >= $0.life || $0.pos.y < -20 }

        if leaving {
            fade -= dt * 2.5
            if fade <= 0 { close(); onRemove?(self); return }
        } else if fade < 1 {
            fade = min(1, fade + dt * 2)
        }
        window.alphaValue = fade

        window.setFrameOrigin(pos)
        view.needsDisplay = true
    }

    /// 주머니에서 돈이 떨어짐. 주머니가 움직이는 만큼 반대로 보정해서 화면에서는 똑바로 떨어져 보임.
    func dropMoney(count: Int, billChance: Double = 0.35, burst: Bool = false) {
        for _ in 0..<count {
            let isBill = Double.random(in: 0..<1) < billChance
            var p = Particle(
                sprite: isBill ? Sprites.bill : Sprites.coin,
                pos: CGPoint(x: Pet.W / 2 - 8 + .random(in: -22...22), y: Pet.baseY + (burst ? 40 : 10)),
                vel: CGVector(dx: -vel.dx + (burst ? .random(in: -90...90) : .random(in: -15...15)),
                              dy: -vel.dy + (burst ? .random(in: 120...260) : .random(in: -10...20))),
                life: burst ? 1.6 : 1.3,
                palette: isBill ? Sprites.billPalette : Sprites.coinPalette,
                scale: 2,
                gravity: isBill ? 260 : 520)
            p.sway = isBill ? 40 : 0
            p.bobs = false
            if isBill { p.vel.dy *= 0.6 }
            particles.append(p)
        }
    }

    func spawn(_ sprite: [String], color: NSColor, scale: CGFloat, at p: CGPoint, vel: CGVector, life: CGFloat) {
        particles.append(Particle(sprite: sprite, pos: p, vel: vel, life: life, palette: ["X": color], scale: scale))
    }

    func sparkleBurst() {
        for i in 0..<8 {
            let ang = CGFloat(i) / 8 * .pi * 2
            spawn(Sprites.sparkle, color: hex(0xFFD54A), scale: 2,
                  at: CGPoint(x: Pet.W / 2 - 5 + cos(ang) * 26, y: Pet.baseY + 28 + sin(ang) * 20),
                  vel: CGVector(dx: cos(ang) * 50, dy: sin(ang) * 40), life: 0.9)
        }
    }

    // MARK: 마우스

    func mouseDown(_ e: NSEvent) {
        let m = NSEvent.mouseLocation
        dragOffset = CGPoint(x: m.x - pos.x, y: m.y - pos.y)
        dragStart = m
        dragSamples = [(m, e.timestamp)]
    }

    func mouseDragged(_ e: NSEvent) {
        let m = NSEvent.mouseLocation
        if state != .dragged {
            guard hypot(m.x - dragStart.x, m.y - dragStart.y) > 3 else { return }
            enter(.dragged)
        }
        pos = CGPoint(x: m.x - dragOffset.x, y: m.y - dragOffset.y)
        dragSamples.append((m, e.timestamp))
        if dragSamples.count > 6 { dragSamples.removeFirst() }
        window.setFrameOrigin(pos)
    }

    func mouseUp(_ e: NSEvent) {
        if state == .dragged {
            vel = .zero
            if let f = dragSamples.first, let l = dragSamples.last, l.1 - f.1 > 0.001 {
                let t = CGFloat(l.1 - f.1)
                var v = CGVector(dx: (l.0.x - f.0.x) / t, dy: (l.0.y - f.0.y) / t)
                let sp = hypot(v.dx, v.dy)
                if sp > Config.maxThrow { v.dx *= Config.maxThrow / sp; v.dy *= Config.maxThrow / sp }
                vel = v
            }
            if hypot(vel.dx, vel.dy) > 60 { enter(.glide) } else { enter(.hover) }
        } else {
            poke()
        }
    }

    /// 클릭: 하트 + 폴짝 + 돈 우수수 + 월급 D-day 말풍선
    func poke() {
        enter(.hover, duration: Config.bubbleDuration)
        vel = .zero
        hopT = 0
        squash = 0.8
        bubbleAge = 0
        dropMoney(count: Payday.isToday ? 24 : 12, billChance: 0.4, burst: true)
        for i in 0..<3 {
            spawn(Sprites.heart, color: hex(0xFF5C8A), scale: 2.4,
                  at: CGPoint(x: Pet.W / 2 - 6 + CGFloat(i - 1) * 24, y: Pet.baseY + Sprites.height - 6),
                  vel: CGVector(dx: CGFloat(i - 1) * 20, dy: .random(in: 30...45)), life: 1.2)
        }
    }

    func showMenu(_ e: NSEvent, in v: NSView) {
        let menu = NSMenu()
        let target = MenuTarget(pet: self)
        let items = [
            NSMenuItem(title: state == .sleep ? "깨우기" : "재우기", action: #selector(MenuTarget.toggleSleep(_:)), keyEquivalent: ""),
            NSMenuItem(title: "통장으로 보내기", action: #selector(MenuTarget.remove(_:)), keyEquivalent: ""),
        ]
        for item in items { item.target = target; item.representedObject = target; menu.addItem(item) }
        NSMenu.popUpContextMenu(menu, with: e, for: v)
    }

    func leave() { leaving = true; sparkleBurst() }
    func close() { window.orderOut(nil); window.close() }

    // MARK: 그리기

    var currentPose: Sprites.Pose {
        var p = Sprites.Pose()
        p.wingsUp = (state == .rest || state == .sleep) ? false : Int(flapPhase) % 2 == 0
        p.eyesClosed = state == .sleep || blinking > 0
        return p
    }

    var onCloud: Bool { state == .rest || state == .sleep }

    var hopY: CGFloat {
        guard hopT >= 0 else { return 0 }
        let t = hopT / Config.hopTime
        return (4 * Config.hopHeight * t * (1 - t)).rounded()
    }

    func draw(in rect: CGRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let px = Config.px
        let float = state == .dragged ? 0 : (sin(clock * 2.4) * 3).rounded()
        let sx = ((rect.width - Sprites.width) / 2).rounded()
        let sy = Pet.baseY + float + (onCloud ? Pet.cloudLift : 0) + hopY

        let g = Sprites.frame(currentPose)

        ctx.saveGState()
        ctx.translateBy(x: sx + Sprites.width / 2, y: sy + Sprites.height / 2)
        ctx.rotate(by: tilt)
        ctx.translateBy(x: 0, y: -Sprites.height / 2)
        ctx.scaleBy(x: squash, y: 1 / squash)
        ctx.translateBy(x: -Sprites.width / 2, y: 0)
        ctx.setShouldAntialias(tilt.magnitude > 0.02)
        for r in 0..<Sprites.rows {
            for c in 0..<Sprites.cols {
                guard let col = Sprites.color(g[r][c]) else { continue }
                col.setFill()
                ctx.fill(CGRect(x: CGFloat(c) * px, y: CGFloat(Sprites.rows - 1 - r) * px, width: px, height: px)
                    .insetBy(dx: -0.25, dy: -0.25))
            }
        }
        ctx.restoreGState()
        ctx.setShouldAntialias(false)

        if onCloud {
            let cw = CGFloat(Sprites.cloud[0].count) * px
            let cx = ((rect.width - cw) / 2).rounded()
            let cy = Pet.baseY + float - 2
            for (r, line) in Sprites.cloud.enumerated() {
                for (c, ch) in line.enumerated() {
                    guard let col = Sprites.cloudColor(ch) else { continue }
                    col.setFill()
                    ctx.fill(CGRect(x: cx + CGFloat(c) * px, y: cy + CGFloat(Sprites.cloud.count - 1 - r) * px, width: px, height: px))
                }
            }
        }

        // 돈과 하트는 주머니 앞에
        for p in particles { drawParticle(ctx, p, float: p.bobs ? float : 0) }

        if bubbleAge < Config.bubbleDuration {
            drawBubble(ctx, rect: rect, bottom: sy + Sprites.height + 2)
        }
    }

    func drawParticle(_ ctx: CGContext, _ p: Particle, float: CGFloat) {
        let a = max(0, min(1, (p.life - p.age) / 0.4))   // 마지막 0.4초 동안 사라짐
        let s = p.scale, h = CGFloat(p.sprite.count)
        for (r, line) in p.sprite.enumerated() {
            for (c, ch) in line.enumerated() {
                guard let col = p.palette[ch] else { continue }
                col.withAlphaComponent(a).setFill()
                ctx.fill(CGRect(x: (p.pos.x + CGFloat(c) * s).rounded(), y: (p.pos.y + float + (h - 1 - CGFloat(r)) * s).rounded(), width: s, height: s))
            }
        }
    }

    /// 픽셀 말풍선: 월급 D-day
    func drawBubble(_ ctx: CGContext, rect: CGRect, bottom: CGFloat) {
        let (small, big) = Payday.text()
        let smallAttr: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .bold), .foregroundColor: hex(0x5A3A12),
        ]
        let bigAttr: [NSAttributedString.Key: Any] = [
            .font: big.hasPrefix("D")
                ? NSFont.monospacedSystemFont(ofSize: 22, weight: .heavy)
                : NSFont.systemFont(ofSize: 18, weight: .heavy),
            .foregroundColor: hex(0x2F8A3A),
        ]
        let s1 = NSAttributedString(string: small, attributes: smallAttr)
        let s2 = NSAttributedString(string: big, attributes: bigAttr)
        let z1 = s1.size(), z2 = s2.size()
        let bw = min(rect.width - 4, (max(z1.width, z2.width) + 18).rounded())
        let bh = (z1.height + z2.height + 10).rounded()

        let popIn = min(1, bubbleAge / 0.15)
        let fadeOut = min(1, (Config.bubbleDuration - bubbleAge) / 0.3)
        let scale = 0.7 + 0.3 * popIn
        ctx.saveGState()
        ctx.setAlpha(max(0, min(popIn, fadeOut)))

        let cx = rect.midX
        let by = bottom + 6
        ctx.translateBy(x: cx, y: by)
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -cx, y: -by)

        let x = (cx - bw / 2).rounded()
        func blob(_ inset: CGFloat, _ color: NSColor) {
            color.setFill()
            let r = CGRect(x: x, y: by, width: bw, height: bh).insetBy(dx: inset, dy: inset)
            ctx.fill(CGRect(x: r.minX + 3, y: r.minY, width: r.width - 6, height: r.height))
            ctx.fill(CGRect(x: r.minX, y: r.minY + 3, width: r.width, height: r.height - 6))
        }
        let line = hex(0x5A3A12), paper = hex(0xFFFDF6)
        blob(0, line)
        blob(3, paper)
        line.setFill()
        ctx.fill(CGRect(x: cx - 6, y: by - 3, width: 12, height: 3))
        ctx.fill(CGRect(x: cx - 3, y: by - 6, width: 6, height: 3))
        paper.setFill()
        ctx.fill(CGRect(x: cx - 3, y: by - 0.5, width: 6, height: 4))
        ctx.fill(CGRect(x: cx - 3, y: by - 3, width: 6, height: 3))
        line.setFill()
        ctx.fill(CGRect(x: cx - 6, y: by - 3, width: 3, height: 3))
        ctx.fill(CGRect(x: cx + 3, y: by - 3, width: 3, height: 3))

        s2.draw(at: CGPoint(x: (cx - z2.width / 2).rounded(), y: by + 4))
        s1.draw(at: CGPoint(x: (cx - z1.width / 2).rounded(), y: by + 4 + z2.height - 1))
        ctx.restoreGState()
    }
}

final class MenuTarget: NSObject {
    weak var pet: Pet?
    init(pet: Pet) { self.pet = pet }
    @objc func toggleSleep(_ sender: Any?) {
        guard let pet else { return }
        if pet.state == .sleep { pet.enter(.hover, duration: 1) } else { pet.enter(.sleep, duration: 60) }
    }
    @objc func remove(_ sender: Any?) { pet?.leave() }
}

// MARK: - 앱

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var pets: [Pet] = []
    var statusItem: NSStatusItem!
    var summaryItem: NSMenuItem!
    var timer: Timer?
    var lastTick = CACurrentMediaTime()

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "💰"
        let menu = NSMenu()
        menu.delegate = self
        summaryItem = NSMenuItem(title: Payday.summary, action: nil, keyEquivalent: "")
        summaryItem.isEnabled = false
        menu.addItem(summaryItem)
        menu.addItem(NSMenuItem(title: "월급날 설정…", action: #selector(setPayday), keyEquivalent: "d"))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "돈주머니 추가", action: #selector(addPetAction), keyEquivalent: "n"))
        menu.addItem(NSMenuItem(title: "모두 불러오기", action: #selector(summon), keyEquivalent: "s"))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        for item in menu.items where item.action != nil && item.action != #selector(NSApplication.terminate(_:)) { item.target = self }
        statusItem.menu = menu

        addPet()

        let t = Timer(timeInterval: 1 / Config.fps, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t

        if !Payday.isConfigured {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in self?.setPayday() }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) { summaryItem.title = Payday.summary }

    func tick() {
        let now = CACurrentMediaTime()
        let dt = CGFloat(min(now - lastTick, 1 / 20))
        lastTick = now
        pets.forEach { $0.tick(dt) }
    }

    /// 매달 월급날(1~31일) + 주말이면 앞당기기
    @objc func setPayday() {
        NSApp.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        alert.messageText = "월급날 설정"
        alert.informativeText = "매달 월급이 들어오는 날을 골라 주세요. 돈주머니를 누르면 D-day를 알려줘요."

        let label = NSTextField(labelWithString: "매달")
        label.frame = NSRect(x: 0, y: 34, width: 34, height: 22)
        let popup = NSPopUpButton(frame: NSRect(x: 36, y: 30, width: 90, height: 28))
        popup.addItems(withTitles: (1...31).map { "\($0)일" })
        popup.selectItem(at: Payday.day - 1)
        let check = NSButton(checkboxWithTitle: "주말이면 금요일로 앞당기기", target: nil, action: nil)
        check.frame = NSRect(x: 0, y: 0, width: 260, height: 22)
        check.state = Payday.advanceOnWeekend ? .on : .off

        let box = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 60))
        [label, popup, check].forEach(box.addSubview)
        alert.accessoryView = box
        alert.addButton(withTitle: "저장")
        alert.addButton(withTitle: "취소")

        if alert.runModal() == .alertFirstButtonReturn {
            Payday.save(day: popup.indexOfSelectedItem + 1, advanceOnWeekend: check.state == .on)
            pets.first?.poke()
        }
    }

    @objc func addPetAction() { addPet() }

    func addPet() {
        let a = Pet.area(of: NSScreen.main ?? NSScreen.screens[0])
        let p0 = CGPoint(x: .random(in: a.minX...a.maxX), y: .random(in: a.minY...a.maxY))
        let pet = Pet(at: p0)
        pet.enter(.hover, duration: 1.2)
        pet.sparkleBurst()
        pet.onRemove = { [weak self] p in self?.pets.removeAll { $0 === p } }
        pets.append(pet)
    }

    @objc func summon() {
        let m = NSEvent.mouseLocation
        for p in pets where !p.leaving {
            p.enter(.fly)
            p.target = CGPoint(x: m.x - Pet.W / 2 + .random(in: -80...80), y: m.y - Pet.baseY - 30 + .random(in: -40...40))
            p.speed = 320
        }
    }
}

/// 디버그용: `PaydayPet --render out.png` → 주요 포즈를 한 장의 PNG로 저장
func renderPreview(to path: String) {
    let poses: [(PetState, CGFloat, CGFloat, Bool)] = [   // 상태, 날개, 말풍선, 돈 우수수
        (.hover, 0, 1, true), (.fly, 0, 99, false), (.fly, 1, 99, false), (.rest, 0, 99, false), (.sleep, 0, 99, false),
    ]
    let sz = Config.windowSize, scale: CGFloat = 2
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(sz.width * CGFloat(poses.count) * scale),
                               pixelsHigh: Int(sz.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let gc = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = gc
    let ctx = gc.cgContext
    ctx.scaleBy(x: scale, y: scale)
    hex(0xDDE6EE).setFill(); ctx.fill(CGRect(x: 0, y: 0, width: sz.width * CGFloat(poses.count), height: sz.height))
    let pet = Pet(at: .zero)
    pet.window.orderOut(nil)
    for (i, (st, flap, bub, money)) in poses.enumerated() {
        pet.state = st; pet.flapPhase = flap; pet.bubbleAge = bub; pet.clock = 0; pet.tilt = 0
        pet.vel = .zero; pet.hopT = money ? 0.25 : -1
        pet.particles = []
        if money {   // 돈이 떨어지는 장면 미리보기
            pet.dropMoney(count: 14, billChance: 0.4, burst: true)
            for _ in 0..<40 { pet.particles.indices.forEach { j in
                pet.particles[j].age += 0.012
                pet.particles[j].vel.dy -= pet.particles[j].gravity * 0.012
                pet.particles[j].pos.x += pet.particles[j].vel.dx * 0.012
                pet.particles[j].pos.y += pet.particles[j].vel.dy * 0.012
            } }
        }
        ctx.saveGState()
        ctx.translateBy(x: CGFloat(i) * sz.width, y: 0)
        pet.draw(in: CGRect(origin: .zero, size: sz))
        ctx.restoreGState()
    }
    NSGraphicsContext.restoreGraphicsState()
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
}

if let i = CommandLine.arguments.firstIndex(of: "--render"), i + 1 < CommandLine.arguments.count {
    _ = NSApplication.shared
    renderPreview(to: CommandLine.arguments[i + 1])
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)   // Dock 아이콘 없이 메뉴바에만
app.run()
