import AppKit

// 월급 D-day 만 원 지폐 펫
// 다리 달린 초록색 만 원짜리가 화면을 뚜벅뚜벅 걸어다니며 가끔 동전을 흘림.
// 클릭하면 하트 + 폴짝 + 동전·지폐가 우수수 + 월급날 D-day 말풍선.
// 월급날 당일엔 하루 종일 돈이 쏟아짐. 월급날은 메뉴바 💰 → "월급날 설정…" 에서 정함.

// MARK: - 설정값

enum Config {
    static let px: CGFloat = 1.5                               // 픽셀 1칸 = 화면 2pt (작게)
    static let windowSize = CGSize(width: 170, height: 190)  // 펫 창 크기 (돈 떨어질 공간 + 말풍선)
    static let walkSpeed: ClosedRange<CGFloat> = 38...62     // 걷는 속도 (pt/s)
    static let maxThrow: CGFloat = 2000                      // 던지기 최대 속도
    static let fps: Double = 30
    static let bubbleDuration: CGFloat = 4                   // 말풍선 표시 시간 (초)
    static let hopHeight: CGFloat = 20                       // 클릭했을 때 폴짝 높이
    static let hopTime: CGFloat = 0.45
}

enum PetState { case walk, idle, sit, sleep, glide, dragged }

// MARK: - 픽셀 스프라이트

enum Sprites {
    static let billW = 30, billH = 14   // 지폐 크기 (가로:세로 ≈ 실제 만 원권 비율)
    static let armW = 2                 // 팔 길이
    static let cols = billW + armW * 2 + 2
    static let rows = billH + 6 + 2     // 지폐 + 다리 + 여백
    static let ground = rows - 1        // 신발이 닿는 줄
    static var width: CGFloat { CGFloat(cols) * Config.px }
    static var height: CGFloat { CGFloat(rows) * Config.px }

    // 지폐 얼굴과 다리 위치 (지폐 안 좌표)
    static let eyes = [10, 17], eyeRow = 8
    static let hips = [9, 20]

    // 3x5 숫자
    static let digit1 = [".X.", "XX.", ".X.", ".X.", "XXX"]
    static let digit0 = ["XXX", "X.X", "X.X", "X.X", "XXX"]

    /// 만 원권 무늬: G 바탕  D 진한 초록(테두리·숫자)  L 밝은 원(초상 자리)  E 눈  C 볼
    static let bill: [[Character]] = {
        var g = Array(repeating: Array(repeating: Character("G"), count: billW), count: billH)
        for c in 1..<(billW - 1) { g[1][c] = "D"; g[billH - 2][c] = "D" }
        for r in 1..<(billH - 1) { g[r][1] = "D"; g[r][billW - 2] = "D" }
        // 오른쪽 밝은 타원
        for r in 2..<(billH - 2) {
            for c in 21..<(billW - 2) {
                let dx = (CGFloat(c) - 24.5) / 3.2, dy = (CGFloat(r) - 6.5) / 4.2
                if dx * dx + dy * dy <= 1 { g[r][c] = "L" }
            }
        }
        // 10000
        let digits = [digit1, digit0, digit0, digit0, digit0]
        for (i, d) in digits.enumerated() {
            for (r, line) in d.enumerated() {
                for (c, ch) in line.enumerated() where ch == "X" { g[3 + r][3 + i * 4 + c] = "D" }
            }
        }
        // 얼굴
        for ex in eyes { g[eyeRow][ex] = "E"; g[eyeRow + 1][ex] = "E" }
        g[eyeRow + 2][9] = "C"; g[eyeRow + 2][18] = "C"
        for (r, c) in [(10, 12), (11, 13), (11, 14), (10, 15)] { g[r][c] = "E" }   // 웃는 입
        return g
    }()

    enum Legs: Hashable { case walk(Int), stand, sit, dangle(Int), tuck }
    enum Arms: Hashable { case swing(Int), down, up, wave(Int) }

    struct Pose: Hashable {
        var legs: Legs = .stand
        var arms: Arms = .down
        var eyesClosed = false
        var dir = 1            // 신발이 향하는 쪽
    }

    private static var cache: [Pose: [[Character]]] = [:]

    static func frame(_ p: Pose) -> [[Character]] {
        if let g = cache[p] { return g }
        var g = Array(repeating: Array(repeating: Character("."), count: cols), count: rows)
        let left = 1 + armW
        let d = p.dir

        // 몸 높이 (걸을 때 한 걸음마다 살짝 들썩)
        var bob = 0
        if case .walk(let f) = p.legs, f % 2 == 1 { bob = 1 }
        let top: Int
        switch p.legs {
        case .sit: top = ground - billH
        case .tuck: top = 1
        default: top = 2 - bob
        }

        // 지폐
        for r in 0..<billH {
            for c in 0..<billW { g[top + r][left + c] = bill[r][c] }
        }
        if p.eyesClosed {
            for ex in eyes {
                g[top + eyeRow][left + ex] = "G"
                g[top + eyeRow + 1][left + ex - 1] = "E"; g[top + eyeRow + 1][left + ex] = "E"
            }
        }

        // 다리 (외곽선 없는 가는 선) + 신발
        let hipRow = top + billH
        func leg(_ hip: Int, dx: Int, lift: Int, length: Int? = nil) {
            let end = length.map { hipRow + $0 } ?? (ground - lift)
            guard end >= hipRow else { return }
            let n = max(1, end - hipRow)
            var x = left + hip
            for r in hipRow...end {
                x = left + hip + Int((Double(dx) * Double(r - hipRow) / Double(n)).rounded())
                g[r][x] = "l"
            }
            g[end][x + d] = "l"                                   // 신발 앞코
            if end - 1 >= hipRow, g[end - 1][x + d] == "." { g[end][x - d] = "l" }
        }
        switch p.legs {
        case .walk(let f):
            let pose: [(Int, Int, Int, Int)] = [(-2, 0, 2, 0), (-1, 1, 1, 0), (2, 0, -2, 0), (1, 0, -1, 1)]
            let (dx0, lift0, dx1, lift1) = pose[f % 4]
            leg(hips[0], dx: dx0 * d, lift: lift0)
            leg(hips[1], dx: dx1 * d, lift: lift1)
        case .stand:
            leg(hips[0], dx: 0, lift: 0); leg(hips[1], dx: 0, lift: 0)
        case .sit:
            for h in hips { g[ground][left + h] = "l"; g[ground][left + h + d] = "l" }   // 앞으로 쭉 뻗은 발
        case .dangle(let f):
            let k = f % 2 == 0 ? 1 : -1
            leg(hips[0], dx: k, lift: 0, length: 4); leg(hips[1], dx: -k, lift: 0, length: 4)
        case .tuck:
            leg(hips[0], dx: -1, lift: 0, length: 2); leg(hips[1], dx: 1, lift: 0, length: 2)
        }

        // 팔 (가는 선)
        let armRow = top + 7
        func arm(_ side: Int, up: Bool) {
            let base = side < 0 ? left - 1 : left + billW
            g[armRow][base] = "l"
            g[armRow + (up ? -1 : 1)][base + side] = "l"
        }
        switch p.arms {
        case .down: arm(-1, up: false); arm(1, up: false)
        case .up: arm(-1, up: true); arm(1, up: true)
        case .swing(let f), .wave(let f):
            let flip = f % 2 == 0
            arm(-1, up: flip); arm(1, up: !flip)
        }

        // 지폐에만 외곽선 (팔다리 'l'은 제외)
        let src = g
        for r in 0..<rows {
            for c in 0..<cols where src[r][c] == "." {
                let nb = [(r - 1, c), (r + 1, c), (r, c - 1), (r, c + 1)]
                if nb.contains(where: { $0.0 >= 0 && $0.0 < rows && $0.1 >= 0 && $0.1 < cols && !".l".contains(src[$0.0][$0.1]) }) {
                    g[r][c] = "K"
                }
            }
        }
        cache[p] = g
        return g
    }

    static func color(_ ch: Character) -> NSColor? {
        switch ch {
        case "K": return hex(0x2C5530)
        case "G": return hex(0x9CCB86)
        case "D": return hex(0x3F7A45)
        case "L": return hex(0xD7EDC8)
        case "E", "l": return hex(0x1B1B1B)
        case "C": return hex(0xFF9AA8)
        default: return nil
        }
    }

    // 파티클
    static let heart = ["XX.XX", "XXXXX", "XXXXX", ".XXX.", "..X.."]
    static let zzz = ["XXXX", "..X.", ".X..", "XXXX"]
    static let sparkle = ["..X..", "..X..", "XXXXX", "..X..", "..X.."]
    static let coin = [".ooo.", "oXhXo", "oXXXo", "oXXXo", ".ooo."]
    static let miniBill = ["ooooooooo", "oXXXXXXXo", "oXXXXhhXo", "oXXXXXXXo", "ooooooooo"]

    static let coinPalette: [Character: NSColor] = ["o": hex(0xB07A14), "X": hex(0xFFD54A), "h": hex(0xFFF3B0)]
    static let billPalette: [Character: NSColor] = ["o": hex(0x2C5530), "X": hex(0x9CCB86), "h": hex(0xD7EDC8)]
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

// MARK: - 말풍선 (한 번만 이미지로 그려서 재사용)

struct BubbleArt { let image: CGImage; let size: CGSize }   // size: 꼬리 포함, pt 단위

/// 한글이 들어 있는 고정 글꼴을 써서 시스템 대체 글꼴을 찾지 않게 함
func makeBubble(small: String, big: String, line: NSColor, bigColor: NSColor, maxWidth: CGFloat) -> BubbleArt? {
    let smallFont = NSFont(name: "AppleSDGothicNeo-Bold", size: 10.5) ?? .boldSystemFont(ofSize: 10.5)
    let bigFont = big.hasPrefix("D")
        ? (NSFont(name: "Menlo-Bold", size: 22) ?? .monospacedSystemFont(ofSize: 22, weight: .bold))
        : (NSFont(name: "AppleSDGothicNeo-ExtraBold", size: 17) ?? .boldSystemFont(ofSize: 17))
    let s1 = NSAttributedString(string: small, attributes: [.font: smallFont, .foregroundColor: line])
    let s2 = NSAttributedString(string: big, attributes: [.font: bigFont, .foregroundColor: bigColor])
    let z1 = s1.size(), z2 = s2.size()
    let bw = min(maxWidth, (max(z1.width, z2.width) + 18).rounded())
    let bh = (z1.height + z2.height + 10).rounded()
    let tail: CGFloat = 6, scale: CGFloat = 2
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bw * scale), pixelsHigh: Int((bh + tail) * scale),
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let gc = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = gc
    let ctx = gc.cgContext
    ctx.scaleBy(x: scale, y: scale)

    let by = tail, cx = bw / 2
    let paper = hex(0xFFFDF6)
    func blob(_ inset: CGFloat, _ color: NSColor) {
        color.setFill()
        let r = CGRect(x: 0, y: by, width: bw, height: bh).insetBy(dx: inset, dy: inset)
        ctx.fill(CGRect(x: r.minX + 3, y: r.minY, width: r.width - 6, height: r.height))   // 계단식 모서리
        ctx.fill(CGRect(x: r.minX, y: r.minY + 3, width: r.width, height: r.height - 6))
    }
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
    guard let img = rep.cgImage else { return nil }
    return BubbleArt(image: img, size: CGSize(width: bw, height: bh + tail))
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
    var bobs = true            // 걸음 들썩임을 따라갈지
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
    var speed: CGFloat = 50
    var dir: CGFloat = 1
    var tilt: CGFloat = 0
    var state: PetState = .idle
    var stateTime: CGFloat = 0
    var stateDuration: CGFloat = 2
    var clock: CGFloat = .random(in: 0...10)

    var stepPhase: CGFloat = 0
    var squash: CGFloat = 1
    var hopT: CGFloat = -1     // 0...hopTime 동안 폴짝 (음수면 안 뜀)
    var blinkTimer: CGFloat = .random(in: 2...5)
    var blinking: CGFloat = 0
    var particles: [Particle] = []
    var zzzTimer: CGFloat = 0
    var dripTimer: CGFloat = .random(in: 2...4)
    var bubbleAge: CGFloat = .infinity
    var bubbleArt: BubbleArt?     // 말풍선 이미지 (클릭할 때마다 새로 그림)
    var fade: CGFloat = 0      // 0 → 1 서서히 나타나기
    var leaving = false

    var dragOffset = CGPoint.zero
    var dragStart = CGPoint.zero
    var dragSamples: [(CGPoint, TimeInterval)] = []

    var onRemove: ((Pet) -> Void)?

    static var W: CGFloat { Config.windowSize.width }
    static var H: CGFloat { Config.windowSize.height }
    static let baseY: CGFloat = 48                 // 창 바닥에서 지폐 발까지 (아래는 돈이 떨어지는 공간)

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
        let center = CGPoint(x: pos.x + Pet.W / 2, y: pos.y + Pet.baseY + 20)
        return NSScreen.screens.first { $0.frame.contains(center) }
            ?? NSScreen.screens.min { dist($0.frame, center) < dist($1.frame, center) }
            ?? NSScreen.main!
    }

    private func dist(_ r: CGRect, _ p: CGPoint) -> CGFloat {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX), dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return dx * dx + dy * dy
    }

    /// 창 원점이 움직일 수 있는 범위 (지폐 몸이 화면 안에 있도록)
    static func area(of screen: NSScreen) -> CGRect {
        let vf = screen.visibleFrame
        let side = (W - Sprites.width) / 2 - 2
        let minY = vf.minY - baseY
        let maxY = vf.maxY - (baseY + Sprites.height + 4)
        return CGRect(x: vf.minX - side, y: minY, width: vf.width - W + side * 2, height: max(10, maxY - minY))
    }

    var area: CGRect { Pet.area(of: currentScreen) }

    func randomTarget() -> CGPoint {
        let a = area
        for _ in 0..<10 {
            let p: CGPoint
            switch Double.random(in: 0..<1) {
            case ..<0.4: p = CGPoint(x: pos.x + .random(in: -350...350), y: pos.y)                         // 옆으로
            case ..<0.55: p = CGPoint(x: pos.x, y: pos.y + .random(in: -250...250))                        // 위아래로
            default:     p = CGPoint(x: pos.x + .random(in: -350...350), y: pos.y + .random(in: -250...250)) // 대각선
            }
            let c = CGPoint(x: min(max(p.x, a.minX), a.maxX), y: min(max(p.y, a.minY), a.maxY))
            if hypot(c.x - pos.x, c.y - pos.y) > 80 { return c }
        }
        return CGPoint(x: a.midX, y: a.midY)
    }

    // MARK: 상태

    func enter(_ s: PetState, duration: CGFloat? = nil) {
        state = s
        stateTime = 0
        switch s {
        case .walk:  target = randomTarget(); speed = .random(in: Config.walkSpeed); stateDuration = 25
        case .idle:  stateDuration = duration ?? .random(in: 1.5...4)
        case .sit:   stateDuration = duration ?? .random(in: 4...8)
        case .sleep: stateDuration = duration ?? .random(in: 10...25)
        default:     stateDuration = .infinity
        }
    }

    func pickNext() {
        switch Double.random(in: 0..<1) {
        case ..<0.6:  enter(.walk)
        case ..<0.82: enter(.idle)
        case ..<0.93: enter(.sit)
        default:      enter(.sleep)
        }
    }

    // MARK: 매 프레임

    // 상태에 따라 갱신 빈도를 낮춰 CPU 절약 (움직임이 큰 상태는 풀 프레임)
    var accum: CGFloat = 0
    var lastOrigin = CGPoint(x: -99999, y: -99999)
    var lastAlpha: CGFloat = -1

    func update(_ dt: CGFloat) {
        accum += dt
        let busy = leaving || fade < 1 || !particles.isEmpty
            || bubbleAge < Config.bubbleDuration + 0.5
            || abs(squash - 1) > 0.005 || hypot(vel.dx, vel.dy) > 5
        var minStep: CGFloat = 0
        if !busy {
            switch state {
            case .sleep: minStep = 0.1      // 자는 중: 초당 10번
            case .sit: minStep = 0.066    // 쉬는 중: 초당 15번
            case .idle: minStep = 0.05     // 멈춰 있을 때: 초당 20번
            default: break
            }
        }
        guard accum >= minStep else { return }
        let d = accum
        accum = 0
        tick(d)
    }

    func tick(_ dt: CGFloat) {
        stateTime += dt
        clock += dt
        let a = area

        switch state {
        case .walk:
            // 뚜벅뚜벅: 일정한 속도로 목표까지 걸어감
            let dx = target.x - pos.x, dy = target.y - pos.y
            let d = hypot(dx, dy)
            if d > 0.5 {
                vel = CGVector(dx: dx / d * speed, dy: dy / d * speed)
                let step = min(d, speed * dt)
                pos.x += dx / d * step
                pos.y += dy / d * step
            }
            stepPhase += dt * speed / 9
            if d < 2 || stateTime > stateDuration { vel = .zero; pickNext() }

        case .idle, .sit, .sleep:
            vel = .zero
            if state == .idle { faceMouse() }
            if state == .sleep {
                zzzTimer -= dt
                if zzzTimer <= 0 {
                    zzzTimer = 1.2
                    spawn(Sprites.zzz, color: hex(0x7A8CA8), scale: 2,
                          at: CGPoint(x: Pet.W / 2 + 26, y: Pet.baseY + 30), vel: CGVector(dx: 8, dy: 20), life: 2.2)
                }
            }
            if stateTime > stateDuration { state == .sleep ? enter(.idle, duration: 1) : pickNext() }

        case .glide:
            pos.x += vel.dx * dt
            pos.y += vel.dy * dt
            let damp = pow(0.2, dt)
            vel.dx *= damp; vel.dy *= damp
            if pos.x < a.minX { pos.x = a.minX; vel.dx = abs(vel.dx) * 0.6 }
            if pos.x > a.maxX { pos.x = a.maxX; vel.dx = -abs(vel.dx) * 0.6 }
            if pos.y < a.minY { pos.y = a.minY; vel.dy = abs(vel.dy) * 0.6 }
            if pos.y > a.maxY { pos.y = a.maxY; vel.dy = -abs(vel.dy) * 0.6 }
            stepPhase += dt * 10
            if hypot(vel.dx, vel.dy) < 25 { vel = .zero; enter(.idle, duration: .random(in: 0.8...2)) }

        case .dragged:
            stepPhase += dt * 10
        }

        if state != .dragged {
            pos.x = min(max(pos.x, a.minX), a.maxX)
            pos.y = min(max(pos.y, a.minY), a.maxY)
        }
        if (state == .walk || state == .glide), abs(vel.dx) > 3 { dir = vel.dx > 0 ? 1 : -1 }

        // 돈 흘리기: 걸을 때 가끔 동전 하나, 월급날엔 계속 우수수
        dripTimer -= dt
        if dripTimer <= 0 {
            if Payday.isToday && state != .sleep {
                dropMoney(count: 2)
                dripTimer = 0.4
            } else if state == .walk {
                dropMoney(count: 1, billChance: 0)
                dripTimer = .random(in: 2...4.5)
            } else {
                dripTimer = 0.5
            }
        }

        // 걸을 땐 좌우로 뒤뚱뒤뚱, 들고 있으면 흔들흔들
        let wantTilt: CGFloat
        switch state {
        case .walk: wantTilt = sin(stepPhase * .pi / 2) * 0.06
        case .dragged: wantTilt = sin(clock * 9) * 0.12
        default: wantTilt = 0
        }
        tilt += (wantTilt - tilt) * min(1, dt * 12)

        if hopT >= 0 {
            hopT += dt
            if hopT >= Config.hopTime { hopT = -1; squash = 1.2 }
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
        if fade != lastAlpha { window.alphaValue = fade; lastAlpha = fade }

        if pos != lastOrigin { window.setFrameOrigin(pos); lastOrigin = pos }
        view.needsDisplay = true
    }

    /// 돈이 떨어짐. 지폐가 움직이는 만큼 반대로 보정해서 화면에서는 똑바로 떨어져 보임.
    func dropMoney(count: Int, billChance: Double = 0.35, burst: Bool = false) {
        for _ in 0..<count {
            let isBill = Double.random(in: 0..<1) < billChance
            var p = Particle(
                sprite: isBill ? Sprites.miniBill : Sprites.coin,
                pos: CGPoint(x: Pet.W / 2 - 6 + .random(in: -24...24), y: Pet.baseY + (burst ? 24 : 8)),
                vel: CGVector(dx: -vel.dx + (burst ? .random(in: -80...80) : .random(in: -12...12)),
                              dy: -vel.dy + (burst ? .random(in: 110...230) : .random(in: -10...20))),
                life: burst ? 1.5 : 1.2,
                palette: isBill ? Sprites.billPalette : Sprites.coinPalette,
                scale: 2,
                gravity: isBill ? 240 : 500)
            p.sway = isBill ? 36 : 0
            p.bobs = false
            if isBill { p.vel.dy *= 0.6 }
            particles.append(p)
        }
    }

    func faceMouse() {
        let mx = NSEvent.mouseLocation.x - (pos.x + Pet.W / 2)
        if abs(mx) > 30 { dir = mx > 0 ? 1 : -1 }
    }

    func spawn(_ sprite: [String], color: NSColor, scale: CGFloat, at p: CGPoint, vel: CGVector, life: CGFloat) {
        particles.append(Particle(sprite: sprite, pos: p, vel: vel, life: life, palette: ["X": color], scale: scale))
    }

    func sparkleBurst() {
        for i in 0..<8 {
            let ang = CGFloat(i) / 8 * .pi * 2
            spawn(Sprites.sparkle, color: hex(0xFFD54A), scale: 2,
                  at: CGPoint(x: Pet.W / 2 - 5 + cos(ang) * 24, y: Pet.baseY + 18 + sin(ang) * 16),
                  vel: CGVector(dx: cos(ang) * 45, dy: sin(ang) * 35), life: 0.9)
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
        window.setFrameOrigin(pos); lastOrigin = pos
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
            if hypot(vel.dx, vel.dy) > 60 { enter(.glide) } else { vel = .zero; enter(.idle) }
        } else {
            poke()
        }
    }

    /// 클릭: 하트 + 폴짝 + 돈 우수수 + 월급 D-day 말풍선
    func poke() {
        enter(.idle, duration: Config.bubbleDuration)
        vel = .zero
        hopT = 0
        squash = 0.8
        bubbleAge = 0
        bubbleArt = nil
        faceMouse()
        dropMoney(count: Payday.isToday ? 22 : 12, billChance: 0.4, burst: true)
        for i in 0..<3 {
            spawn(Sprites.heart, color: hex(0xFF5C8A), scale: 2,
                  at: CGPoint(x: Pet.W / 2 - 5 + CGFloat(i - 1) * 20, y: Pet.baseY + Sprites.height - 4),
                  vel: CGVector(dx: CGFloat(i - 1) * 18, dy: .random(in: 28...40)), life: 1.2)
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
        p.dir = dir > 0 ? 1 : -1
        let f = Int(stepPhase)
        if hopT >= 0 {
            p.legs = .tuck; p.arms = .up
        } else {
            switch state {
            case .walk:    p.legs = .walk(f); p.arms = .swing(f / 2)
            case .idle:    p.legs = .stand; p.arms = .down
            case .sit:     p.legs = .sit; p.arms = .down
            case .sleep:   p.legs = .sit; p.arms = .down; p.eyesClosed = true
            case .glide:   p.legs = .dangle(f); p.arms = .up
            case .dragged: p.legs = .dangle(f); p.arms = .wave(f)
            }
        }
        if blinking > 0 { p.eyesClosed = true }
        return p
    }

    var hopY: CGFloat {
        guard hopT >= 0 else { return 0 }
        let t = hopT / Config.hopTime
        return (4 * Config.hopHeight * t * (1 - t)).rounded()
    }

    func draw(in rect: CGRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let px = Config.px
        let sx = ((rect.width - Sprites.width) / 2).rounded()
        let sy = Pet.baseY + hopY

        let g = Sprites.frame(currentPose)

        ctx.saveGState()
        ctx.translateBy(x: sx + Sprites.width / 2, y: sy)
        ctx.rotate(by: tilt)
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

        for p in particles { drawParticle(ctx, p) }

        if bubbleAge < Config.bubbleDuration {
            drawBubble(ctx, rect: rect, bottom: sy + Sprites.height + 2)
        }
    }

    func drawParticle(_ ctx: CGContext, _ p: Particle) {
        let a = max(0, min(1, (p.life - p.age) / 0.4))   // 마지막 0.4초 동안 사라짐
        let s = p.scale, h = CGFloat(p.sprite.count)
        for (r, line) in p.sprite.enumerated() {
            for (c, ch) in line.enumerated() {
                guard let col = p.palette[ch] else { continue }
                col.withAlphaComponent(a).setFill()
                ctx.fill(CGRect(x: (p.pos.x + CGFloat(c) * s).rounded(), y: (p.pos.y + (h - 1 - CGFloat(r)) * s).rounded(), width: s, height: s))
            }
        }
    }

    /// 픽셀 말풍선 (클릭할 때 한 번만 그려 둔 이미지를 띄움)
    func drawBubble(_ ctx: CGContext, rect: CGRect, bottom: CGFloat) {
        if bubbleArt == nil {
            let (small, big) = Payday.text()
            bubbleArt = makeBubble(small: small, big: big, line: hex(0x2C5530), bigColor: hex(0x2F8A3A), maxWidth: rect.width - 4)
        }
        guard let art = bubbleArt else { return }
        let popIn = min(1, bubbleAge / 0.15)
        let fadeOut = min(1, (Config.bubbleDuration - bubbleAge) / 0.3)
        let scale = 0.7 + 0.3 * popIn
        let cx = rect.midX
        ctx.saveGState()
        ctx.setAlpha(max(0, min(popIn, fadeOut)))
        ctx.translateBy(x: cx, y: bottom)
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -cx, y: -bottom)
        ctx.interpolationQuality = .high
        ctx.draw(art.image, in: CGRect(x: (cx - art.size.width / 2).rounded(), y: bottom, width: art.size.width, height: art.size.height))
        ctx.restoreGState()
    }
}

final class MenuTarget: NSObject {
    weak var pet: Pet?
    init(pet: Pet) { self.pet = pet }
    @objc func toggleSleep(_ sender: Any?) {
        guard let pet else { return }
        if pet.state == .sleep { pet.enter(.idle, duration: 1) } else { pet.enter(.sleep, duration: 60) }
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
        menu.addItem(NSMenuItem(title: "만 원 추가", action: #selector(addPetAction), keyEquivalent: "n"))
        menu.addItem(NSMenuItem(title: "모두 불러오기", action: #selector(summon), keyEquivalent: "s"))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        for item in menu.items where item.action != nil && item.action != #selector(NSApplication.terminate(_:)) { item.target = self }
        statusItem.menu = menu

        addPet()

        let t = Timer(timeInterval: 1 / Config.fps, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 1 / Config.fps * 0.2   // 타이머 묶음 처리 허용 → 깨어나는 횟수 감소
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
        pets.forEach { $0.update(dt) }
    }

    /// 매달 월급날(1~31일) + 주말이면 앞당기기
    @objc func setPayday() {
        NSApp.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        alert.messageText = "월급날 설정"
        alert.informativeText = "매달 월급이 들어오는 날을 골라 주세요. 만 원을 누르면 D-day를 알려줘요."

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
        pet.enter(.idle, duration: 1.2)
        pet.sparkleBurst()
        pet.onRemove = { [weak self] p in self?.pets.removeAll { $0 === p } }
        pets.append(pet)
    }

    /// 모두 커서 쪽으로 걸어옴 (조금 빠르게)
    @objc func summon() {
        let m = NSEvent.mouseLocation
        for p in pets where !p.leaving {
            p.enter(.walk)
            p.target = CGPoint(x: m.x - Pet.W / 2 + .random(in: -70...70), y: m.y - Pet.baseY - 20 + .random(in: -30...30))
            p.speed = 140
        }
    }
}

/// 디버그용: `PaydayPet --render out.png` → 주요 포즈를 한 장의 PNG로 저장
func renderPreview(to path: String) {
    let poses: [(PetState, CGFloat, CGFloat, Bool)] = [   // 상태, 걸음, 말풍선, 클릭(폴짝+돈)
        (.idle, 0, 1, true), (.walk, 0, 99, false), (.walk, 1, 99, false), (.walk, 2, 99, false), (.walk, 3, 99, false),
        (.sit, 0, 99, false), (.sleep, 0, 99, false), (.dragged, 0, 99, false),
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
    pet.dir = 1
    for (i, (st, step, bub, click)) in poses.enumerated() {
        pet.state = st; pet.stepPhase = step; pet.bubbleAge = bub; pet.clock = 0; pet.tilt = 0
        pet.vel = .zero; pet.hopT = click ? 0.22 : -1
        pet.particles = []
        if click {   // 돈이 떨어지는 장면 미리보기
            pet.dropMoney(count: 14, billChance: 0.4, burst: true)
            for _ in 0..<70 { pet.particles.indices.forEach { j in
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
