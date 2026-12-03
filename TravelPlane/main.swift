import AppKit

// 여행 D-day 비행기 펫
// 화면을 자유롭게 날아다니다가, 클릭하면 하트 + 폴짝 + 여행 D-day 말풍선.
// 여행 이름/날짜는 메뉴바 ✈️ → "여행 D-day 설정…" 에서 정함.

// MARK: - 설정값

enum Config {
    static let px: CGFloat = 2                               // 픽셀 1칸 = 화면 3pt
    static let windowSize = CGSize(width: 180, height: 180)  // 펫 창 크기 (말풍선/하트 공간 포함)
    static let flySpeed: ClosedRange<CGFloat> = 80...170     // 날아다니는 속도 (pt/s)
    static let maxThrow: CGFloat = 2200                      // 던지기 최대 속도
    static let fps: Double = 30
    static let bubbleDuration: CGFloat = 4                   // 말풍선 표시 시간 (초)
    static let hopHeight: CGFloat = 26                       // 클릭했을 때 폴짝 높이
    static let hopTime: CGFloat = 0.5
}

enum PetState { case fly, hover, rest, sleep, glide, dragged }

// MARK: - 픽셀 스프라이트

enum Sprites {
    // 오른쪽을 보는 비행기 (26 x 13). 외곽선과 프로펠러는 코드에서 그려줌.
    // T 꼬리날개  F 몸통  S 배 그림자  G 창문  R 줄무늬  N 코  W 날개  E 눈  C 볼
    static let body: [String] = [
        "...TT.....................",
        "...TTT....................",
        "...TTTT...................",
        "...TTTTT.FFFFFFFFFF.......",
        "....TTFFFFFFFFFFFFFFFF....",
        "....FFFFGFFGFFGFFFEFFFF...",
        "...FFFFFFFFFFFFFFFEFFFFNN.",
        "...RRRRRRRRRRRRRRRRRCFFNN.",
        "...FFFFFFFWWWWWFFFFFFFF...",
        "....SSSSSWWWWWWWSSSSSS....",
        ".......WWWWWWWW...........",
        "......WWWWWWWW............",
        ".....WWWWWWW..............",
    ]

    static let cols = 28   // 26 + 외곽선 여백 2
    static let rows = 15   // 13 + 외곽선 여백 2
    static var width: CGFloat { CGFloat(cols) * Config.px }
    static var height: CGFloat { CGFloat(rows) * Config.px }

    enum Prop { case long, hub }   // 프로펠러: 길게 / 가운데만 (번갈아 그리면 도는 것처럼 보임)

    struct Pose {
        var prop: Prop = .long
        var eyesClosed = false
    }

    private static var cache: [String: [[Character]]] = [:]

    static func frame(_ p: Pose) -> [[Character]] {
        let key = "\(p.prop)\(p.eyesClosed)"
        if let g = cache[key] { return g }

        var g = Array(repeating: Array(repeating: Character("."), count: cols), count: rows)
        let top = 1
        for (r, line) in body.enumerated() {
            for (c, ch) in line.enumerated() where ch != "." { g[r + top][c + 1] = ch }
        }
        // 프로펠러 (코 앞 26번째 칸)
        let propRows = p.prop == .long ? Array(2...11) : [6, 7]
        for r in propRows { g[r + top][26] = "P" }

        if p.eyesClosed {
            g[top + 5][19] = "F"
            g[top + 6][19] = "k"; g[top + 6][18] = "k"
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
        case "K": return hex(0x2D3A4F)
        case "F": return hex(0xF7F9FC)
        case "S": return hex(0xCBD7E6)
        case "G": return hex(0x8FD3FF)
        case "T", "R", "N": return hex(0xE8474C)
        case "W": return hex(0x3D7BE0)
        case "E", "k": return hex(0x1B1B1B)
        case "C": return hex(0xFF9AA8)
        case "P": return hex(0x5A6475)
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

    // 작은 파티클
    static let heart = ["XX.XX", "XXXXX", "XXXXX", ".XXX.", "..X.."]
    static let zzz = ["XXXX", "..X.", ".X..", "XXXX"]
    static let sparkle = ["..X..", "..X..", "XXXXX", "..X..", "..X.."]
    static let puff = [".XX.", "XXXX", ".XX."]

    // MARK: 미리 그려 둔 이미지 (매 프레임 픽셀을 다시 칠하지 않음)

    /// 화면과 같은 색 공간으로 만들어야 Core Animation이 이미지를 바꿀 때마다 색 변환을 안 함 (CPU 절약)
    static let displaySpace: CGColorSpace = NSScreen.main?.colorSpace?.cgColorSpace
        ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    static let imageScale = 2   // 화면 2배 해상도로 그려 둠

    private static func makeContext(_ w: Int, _ h: Int) -> CGContext {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                  space: displaySpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    private static var bodyImages = [CGImage?](repeating: nil, count: 8)

    /// 비행기 한 프레임 (포즈 × 방향). 외곽선 포함.
    static func image(_ p: Pose, flip: Bool) -> CGImage {
        let idx = (p.prop == .hub ? 1 : 0) + (p.eyesClosed ? 2 : 0) + (flip ? 4 : 0)
        if let img = bodyImages[idx] { return img }
        let g = frame(p)
        let s = Int(Config.px) * imageScale
        let ctx = makeContext(cols * s, rows * s)
        for r in 0..<rows {
            for c in 0..<cols {
                guard let col = color(g[r][c]) else { continue }
                let x = flip ? cols - 1 - c : c
                ctx.setFillColor(col.cgColor)
                ctx.fill(CGRect(x: x * s, y: (rows - 1 - r) * s, width: s, height: s))
            }
        }
        let img = ctx.makeImage()!
        bodyImages[idx] = img
        return img
    }

    static var cloudWidth: CGFloat { CGFloat(cloud[0].count) * Config.px }
    static var cloudHeight: CGFloat { CGFloat(cloud.count) * Config.px }

    static let cloudImage: CGImage = {
        let s = Int(Config.px) * imageScale, w = cloud[0].count, h = cloud.count
        let ctx = makeContext(w * s, h * s)
        for (r, line) in cloud.enumerated() {
            for (c, ch) in line.enumerated() {
                guard let col = cloudColor(ch) else { continue }
                ctx.setFillColor(col.cgColor)
                ctx.fill(CGRect(x: c * s, y: (h - 1 - r) * s, width: s, height: s))
            }
        }
        return ctx.makeImage()!
    }()

    private static var particleImages: [String: CGImage] = [:]

    /// 파티클 이미지 (모양 × 색 × 크기). 생길 때 한 번만 찾음.
    static func particleImage(_ sprite: [String], _ color: NSColor, scale: CGFloat) -> CGImage {
        let key = sprite.joined(separator: "/") + color.description + "/\(scale)"
        if let img = particleImages[key] { return img }
        let k = CGFloat(imageScale) * scale, w = sprite[0].count, h = sprite.count
        let ctx = makeContext(Int((CGFloat(w) * k).rounded()), Int((CGFloat(h) * k).rounded()))
        ctx.setFillColor(color.cgColor)
        for (r, line) in sprite.enumerated() {
            for (c, ch) in line.enumerated() where ch == "X" {
                let x0 = (CGFloat(c) * k).rounded(), x1 = (CGFloat(c + 1) * k).rounded()
                let y0 = (CGFloat(h - 1 - r) * k).rounded(), y1 = (CGFloat(h - r) * k).rounded()
                ctx.fill(CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
            }
        }
        let img = ctx.makeImage()!
        particleImages[key] = img
        return img
    }
}

/// 자주 쓰는 색 (매번 hex()로 새로 만들지 않음)
enum Palette {
    static let zzz = hex(0x7A8CA8)
    static let puff = hex(0xDCE5F2)
    static let sparkle = hex(0xFFD54A)
    static let heart = hex(0xFF5C8A)
    static let bubbleLine = hex(0x2D3A4F)
    static let bubbleBig = hex(0x2E6FD8)
}

func hex(_ v: Int) -> NSColor {
    NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
            blue: CGFloat(v & 0xFF) / 255, alpha: 1)
}

// MARK: - 여행 D-day

enum Trip {
    private static let nameKey = "tripName", dateKey = "tripDate"

    static var name: String {
        let n = UserDefaults.standard.string(forKey: nameKey)?.trimmingCharacters(in: .whitespaces) ?? ""
        return n.isEmpty ? "여행" : n
    }
    static var date: Date? { UserDefaults.standard.object(forKey: dateKey) as? Date }

    static func save(name: String, date: Date) {
        UserDefaults.standard.set(String(name.trimmingCharacters(in: .whitespaces).prefix(10)), forKey: nameKey)
        UserDefaults.standard.set(Calendar.current.startOfDay(for: date), forKey: dateKey)
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: nameKey)
        UserDefaults.standard.removeObject(forKey: dateKey)
    }

    static func daysLeft(now: Date = Date()) -> Int? {
        guard let date else { return nil }
        let cal = Calendar.current
        return cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: date)).day
    }

    /// 말풍선 (윗줄, 큰 글씨)
    static func text(now: Date = Date()) -> (String, String) {
        guard let date, let d = daysLeft(now: now) else { return ("아직 여행 날짜가 없어요", "메뉴바에서 설정!") }
        let cal = Calendar.current
        let md = "\(cal.component(.month, from: date))/\(cal.component(.day, from: date))"
        switch d {
        case 0:      return ("오늘은 \(name) 가는 날!", "출발!")
        case 1:      return ("\(name) 내일 출발!", "D-1")
        case 2...:   return ("\(name)(\(md))까지", "D-\(d)")
        default:     return ("\(name) 잘 다녀왔어요?", "D+\(-d)")
        }
    }

    /// 메뉴바에 보여줄 한 줄 요약
    static var summary: String {
        guard date != nil else { return "여행 날짜 미설정" }
        let (_, big) = text()
        return "\(name) · \(big)"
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
    var pos: CGPoint
    var vel: CGVector
    var age: CGFloat = 0
    var life: CGFloat
    var bobs = true            // 둥실둥실을 따라갈지 (구름 꼬리는 따라가지 않음)
    let image: CGImage
    let size: CGSize           // pt 단위

    init(sprite: [String], pos: CGPoint, vel: CGVector, age: CGFloat = 0, life: CGFloat, color: NSColor, scale: CGFloat) {
        self.pos = pos; self.vel = vel; self.age = age; self.life = life
        image = Sprites.particleImage(sprite, color, scale: scale)
        size = CGSize(width: CGFloat(sprite[0].count) * scale, height: CGFloat(sprite.count) * scale)
    }
}

// MARK: - 펫 뷰

final class PetView: NSView {
    weak var pet: Pet?
    override var isFlipped: Bool { false }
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

    var propPhase: CGFloat = 0
    var squash: CGFloat = 1
    var hopT: CGFloat = -1     // 0...hopTime 동안 폴짝 (음수면 안 뜀)
    var blinkTimer: CGFloat = .random(in: 2...5)
    var blinking: CGFloat = 0
    var particles: [Particle] = []
    var zzzTimer: CGFloat = 0
    var puffTimer: CGFloat = 0
    var bubbleAge: CGFloat = .infinity
    var bubbleArt: BubbleArt?     // 말풍선 이미지 (클릭할 때마다 새로 그림)
    var fade: CGFloat = 0      // 0 → 1 서서히 나타나기
    var leaving = false

    var dragOffset = CGPoint.zero
    var dragStart = CGPoint.zero
    var dragSamples: [(CGPoint, TimeInterval)] = []

    var onRemove: ((Pet) -> Void)?
    var onActivity: (() -> Void)?   // 클릭/드래그 등: 느린 갱신 중이어도 바로 빠르게

    static var W: CGFloat { Config.windowSize.width }
    static var H: CGFloat { Config.windowSize.height }
    static let baseY: CGFloat = 8                  // 창 바닥에서 스프라이트까지 여백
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
        view.wantsLayer = true
        window.contentView = view
        view.pet = self
        setupLayers()
        dir = Bool.random() ? 1 : -1
        window.orderFrontRegardless()
    }

    // MARK: 화면 영역

    var currentScreen: NSScreen {
        let center = CGPoint(x: pos.x + Pet.W / 2, y: pos.y + 30)
        return NSScreen.screens.first { $0.frame.contains(center) }
            ?? NSScreen.screens.min { dist($0.frame, center) < dist($1.frame, center) }
            ?? NSScreen.main!
    }

    private func dist(_ r: CGRect, _ p: CGPoint) -> CGFloat {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX), dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return dx * dx + dy * dy
    }

    /// 창 원점이 움직일 수 있는 범위 (비행기 몸이 화면 안에 있도록)
    static func area(of screen: NSScreen) -> CGRect {
        let vf = screen.visibleFrame
        let side = (W - Sprites.width) / 2 - 4
        let minY = vf.minY - baseY
        let maxY = vf.maxY - (baseY + Sprites.height + cloudLift + 6)
        return CGRect(x: vf.minX - side, y: minY, width: vf.width - W + side * 2, height: max(10, maxY - minY))
    }

    // 화면 영역은 1초에 한 번만 다시 계산 (매 프레임 NSScreen 조회 안 함)
    private var areaCache: (rect: CGRect, at: CGFloat) = (.zero, -10)
    var area: CGRect {
        if clock - areaCache.at > 1 || clock < areaCache.at || state == .dragged {
            areaCache = (Pet.area(of: currentScreen), clock)
        }
        return areaCache.rect
    }

    func randomTarget() -> CGPoint {
        let a = area
        for _ in 0..<10 {
            let p: CGPoint
            switch Double.random(in: 0..<1) {
            case ..<0.35: p = CGPoint(x: .random(in: a.minX...a.maxX), y: pos.y)               // 옆으로
            case ..<0.5:  p = CGPoint(x: pos.x, y: .random(in: a.minY...a.maxY))               // 위아래로
            default:      p = CGPoint(x: .random(in: a.minX...a.maxX), y: .random(in: a.minY...a.maxY)) // 대각선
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
        case ..<0.62: enter(.fly)
        case ..<0.82: enter(.hover)
        case ..<0.93: enter(.rest)
        default:      enter(.sleep)
        }
    }

    // MARK: 매 프레임

    var lastOrigin = CGPoint(x: -99999, y: -99999)
    var lastAlpha: CGFloat = -1

    /// 지금 상태에 필요한 갱신 간격 (초). 앱 타이머가 이 값으로 다시 맞춰짐 → 가만히 있을 땐 거의 안 깨어남.
    /// 움직임은 경과 시간(dt)으로 계산하므로 간격이 달라도 속도는 같음.
    var frameInterval: Double {
        let quietBubble = bubbleAge > Config.bubbleDuration
        let fast = leaving || fade < 1 || hopT >= 0 || abs(squash - 1) > 0.01
            || state == .dragged || state == .glide || bubbleAge < 0.2
            || (bubbleAge < Config.bubbleDuration && bubbleAge > Config.bubbleDuration - 0.35)   // 말풍선 사라질 때
            || hypot(vel.dx, vel.dy) > 200
        if fast { return 1.0 / 30 }
        switch state {
        case .fly: return 1.0 / 20                                   // 순항
        case .hover:
            if hypot(vel.dx, vel.dy) > 5 { return 1.0 / 30 }         // 던진 뒤 미끄러지는 중
            return particles.isEmpty && quietBubble ? 1.0 / 10 : 1.0 / 15
        case .rest, .sleep:
            if blinking > 0 { return 1.0 / 15 }                      // 깜빡임이 빠지지 않게
            return particles.isEmpty && quietBubble ? 1.0 / 4 : 1.0 / 8
        default: return 1.0 / 20
        }
    }

    func update(_ dt: CGFloat) { tick(dt) }

    func tick(_ dt: CGFloat) {
        stateTime += dt
        clock += dt
        let a = area

        switch state {
        case .fly:
            let dx = target.x - pos.x, dy = target.y - pos.y
            let d = hypot(dx, dy)
            let want = speed * min(1, d / 90)                  // 도착할 때 살살 감속
            let desired = d > 0.5 ? CGVector(dx: dx / d * want, dy: dy / d * want) : .zero
            let k = min(1, dt * 2.5)                            // 부드럽게 방향 전환
            vel.dx += (desired.dx - vel.dx) * k
            vel.dy += (desired.dy - vel.dy) * k
            pos.x += vel.dx * dt
            pos.y += vel.dy * dt
            spawnPuffs(dt)
            if d < 8 || stateTime > stateDuration { pickNext() }

        case .hover, .rest, .sleep:
            let damp = pow(0.03, dt)
            vel.dx *= damp; vel.dy *= damp
            pos.x += vel.dx * dt
            pos.y += vel.dy * dt
            if state == .hover { faceMouse() }
            if state == .sleep {
                zzzTimer -= dt
                if zzzTimer <= 0 {
                    zzzTimer = 1.2
                    spawn(Sprites.zzz, color: Palette.zzz, scale: 2,
                          at: CGPoint(x: Pet.W / 2 + dir * 26, y: 62), vel: CGVector(dx: dir * 8, dy: 22), life: 2.2)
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
            spawnPuffs(dt)
            if hypot(vel.dx, vel.dy) < 25 { enter(.hover, duration: .random(in: 0.8...2)) }

        case .dragged:
            break
        }

        // 화면 밖으로 안 나가게 (드래그 중 제외)
        if state != .dragged {
            pos.x = min(max(pos.x, a.minX), a.maxX)
            pos.y = min(max(pos.y, a.minY), a.maxY)
        }
        if (state == .fly || state == .glide), abs(vel.dx) > 12 { dir = vel.dx > 0 ? 1 : -1 }

        // 프로펠러: 날 때 빠르게, 떠 있을 땐 천천히, 구름 위에선 멈춤
        let spin: CGFloat
        switch state {
        case .fly, .glide, .dragged: spin = 30
        case .hover: spin = 12
        case .rest, .sleep: spin = 0
        }
        propPhase += dt * spin

        // 위로 날면 기수 들고, 아래로 날면 숙이기
        let wantTilt: CGFloat = (state == .fly || state == .glide)
            ? max(-0.3, min(0.3, atan2(vel.dy, abs(vel.dx) + 60)))
            : (state == .dragged ? sin(clock * 10) * 0.12 : 0)          // 들고 있으면 파닥파닥
        tilt += (wantTilt - tilt) * min(1, dt * 6)

        // 폴짝
        if hopT >= 0 {
            hopT += dt
            if hopT >= Config.hopTime { hopT = -1; squash = 1.25 }
        }
        squash += (1 - squash) * min(1, dt * 10)

        if blinking > 0 { blinking -= dt }   // 먼저 줄여야 프레임 간격이 길어도 깜빡임이 보임
        blinkTimer -= dt
        if blinkTimer <= 0 { blinking = 0.15; blinkTimer = .random(in: 2...6) }
        bubbleAge += dt

        for i in particles.indices {
            particles[i].age += dt
            particles[i].pos.x += particles[i].vel.dx * dt
            particles[i].pos.y += particles[i].vel.dy * dt
        }
        particles.removeAll { $0.age >= $0.life }

        // 서서히 나타나기 / 사라지기
        if leaving {
            fade -= dt * 2.5
            if fade <= 0 { close(); onRemove?(self); return }
        } else if fade < 1 {
            fade = min(1, fade + dt * 2)
        }
        if fade != lastAlpha { window.alphaValue = fade; lastAlpha = fade }

        if pos != lastOrigin { window.setFrameOrigin(pos); lastOrigin = pos }
        syncLayers()
    }

    /// 꼬리 뒤로 작은 구름 꼬리. 창과 반대로 움직여서 화면에 남아 있는 것처럼 보임.
    func spawnPuffs(_ dt: CGFloat) {
        puffTimer -= dt
        guard puffTimer <= 0, hypot(vel.dx, vel.dy) > 40 else { return }
        puffTimer = 0.11
        let sx = (Pet.W - Sprites.width) / 2
        let tailX = dir > 0 ? sx + 2 * Config.px : sx + Sprites.width - 6 * Config.px
        var p = Particle(sprite: Sprites.puff, pos: CGPoint(x: tailX, y: Pet.baseY + 27 + .random(in: -3...3)),
                         vel: CGVector(dx: -vel.dx, dy: -vel.dy + 6), life: 0.55, color: Palette.puff, scale: 2.5)
        p.bobs = false
        particles.append(p)
    }

    func faceMouse() {
        let mx = NSEvent.mouseLocation.x - (pos.x + Pet.W / 2)
        if abs(mx) > 30 { dir = mx > 0 ? 1 : -1 }
    }

    func spawn(_ sprite: [String], color: NSColor, scale: CGFloat, at p: CGPoint, vel: CGVector, life: CGFloat) {
        particles.append(Particle(sprite: sprite, pos: p, vel: vel, life: life, color: color, scale: scale))
    }

    func sparkleBurst() {
        for i in 0..<8 {
            let ang = CGFloat(i) / 8 * .pi * 2
            spawn(Sprites.sparkle, color: Palette.sparkle, scale: 2,
                  at: CGPoint(x: Pet.W / 2 - 5 + cos(ang) * 22, y: 30 + sin(ang) * 14),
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
            onActivity?()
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
            if hypot(vel.dx, vel.dy) > 60 { enter(.glide) } else { enter(.hover) }
        } else {
            poke()
        }
    }

    /// 클릭: 하트 + 폴짝 + 여행 D-day 말풍선 (구름에서 쉬고 있었으면 일어남)
    func poke() {
        enter(.hover, duration: Config.bubbleDuration)
        vel = .zero
        hopT = 0
        squash = 0.8
        bubbleAge = 0
        bubbleArt = nil
        faceMouse()
        onActivity?()
        for i in 0..<3 {
            spawn(Sprites.heart, color: Palette.heart, scale: 2.4,
                  at: CGPoint(x: Pet.W / 2 - 6 + CGFloat(i - 1) * 22, y: Pet.baseY + Sprites.height),
                  vel: CGVector(dx: CGFloat(i - 1) * 20, dy: .random(in: 30...45)), life: 1.2)
        }
    }

    func showMenu(_ e: NSEvent, in v: NSView) {
        let menu = NSMenu()
        let target = MenuTarget(pet: self)
        let items = [
            NSMenuItem(title: state == .sleep ? "깨우기" : "재우기", action: #selector(MenuTarget.toggleSleep(_:)), keyEquivalent: ""),
            NSMenuItem(title: "공항으로 보내기 (삭제)", action: #selector(MenuTarget.remove(_:)), keyEquivalent: ""),
        ]
        for item in items { item.target = target; item.representedObject = target; menu.addItem(item) }
        NSMenu.popUpContextMenu(menu, with: e, for: v)
    }

    func leave() { leaving = true; sparkleBurst(); onActivity?() }
    func close() { window.orderOut(nil); window.close() }

    // MARK: 그리기

    var currentPose: Sprites.Pose {
        var p = Sprites.Pose()
        p.prop = (state == .rest || state == .sleep) ? .long : (Int(propPhase) % 2 == 0 ? .long : .hub)
        p.eyesClosed = state == .sleep || blinking > 0
        return p
    }

    var onCloud: Bool { state == .rest || state == .sleep }

    var hopY: CGFloat {
        guard hopT >= 0 else { return 0 }
        let t = hopT / Config.hopTime
        return (4 * Config.hopHeight * t * (1 - t)).rounded()
    }

    // MARK: 레이어 (픽셀을 매 프레임 다시 칠하지 않고, 미리 그린 이미지를 옮기기만 함)

    let backLayer = CALayer()      // 구름 꼬리 (비행기 뒤)
    let bodyLayer = CALayer()
    let cloudLayer = CALayer()
    let frontLayer = CALayer()     // 하트·Zzz·반짝이
    let bubbleLayer = CALayer()
    var backPool: [CALayer] = [], frontPool: [CALayer] = []
    var shownBody: CGImage?
    var shownBubble: CGImage?
    var shownTilted = false

    static let noActions: [String: CAAction] = [
        "position": NSNull(), "bounds": NSNull(), "contents": NSNull(), "transform": NSNull(),
        "opacity": NSNull(), "hidden": NSNull(), "sublayers": NSNull(),
        "magnificationFilter": NSNull(), "minificationFilter": NSNull(), "edgeAntialiasingMask": NSNull(),
    ]

    func setupLayers() {
        guard let root = view.layer else { return }
        let scale = CGFloat(Sprites.imageScale)
        for l in [backLayer, bodyLayer, cloudLayer, frontLayer, bubbleLayer] {
            l.contentsScale = scale
            l.magnificationFilter = .nearest
            l.minificationFilter = .nearest
            l.actions = Pet.noActions
            root.addSublayer(l)
        }
        for l in [backLayer, frontLayer] { l.frame = CGRect(origin: .zero, size: Config.windowSize) }
        bodyLayer.bounds = CGRect(x: 0, y: 0, width: Sprites.width, height: Sprites.height)
        cloudLayer.anchorPoint = .zero
        cloudLayer.bounds = CGRect(x: 0, y: 0, width: Sprites.cloudWidth, height: Sprites.cloudHeight)
        cloudLayer.contents = Sprites.cloudImage
        bubbleLayer.anchorPoint = CGPoint(x: 0.5, y: 0)
        bubbleLayer.magnificationFilter = .linear
        bubbleLayer.minificationFilter = .linear
        bubbleLayer.isHidden = true
    }

    /// 매 프레임: 바뀐 것만 레이어에 반영
    func syncLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let W = Config.windowSize.width
        let float = state == .dragged ? 0 : (sin(clock * 2.4) * 3).rounded()   // 둥실둥실
        let sx = ((W - Sprites.width) / 2).rounded()
        let sy = Pet.baseY + float + (onCloud ? Pet.cloudLift : 0) + hopY

        // 비행기: 이미지는 포즈/방향이 바뀔 때만 교체, 기울기·눌림은 레이어 변형으로
        let img = Sprites.image(currentPose, flip: dir < 0)
        if img !== shownBody { bodyLayer.contents = img; shownBody = img }
        bodyLayer.position = CGPoint(x: sx + Sprites.width / 2, y: sy + Sprites.height / 2)
        // 가운데를 축으로 기울이고, 눌림은 바닥 가운데를 기준으로
        let h2 = Sprites.height / 2
        var t = CATransform3DMakeTranslation(0, h2, 0)
        t = CATransform3DConcat(t, CATransform3DMakeScale(squash, 1 / squash, 1))
        t = CATransform3DConcat(t, CATransform3DMakeTranslation(0, -h2, 0))
        t = CATransform3DConcat(t, CATransform3DMakeRotation(tilt * dir, 0, 0, 1))
        if !CATransform3DEqualToTransform(bodyLayer.transform, t) { bodyLayer.transform = t }
        let tilted = tilt.magnitude > 0.02            // 기울어질 땐 계단 현상 줄이기
        if tilted != shownTilted {
            shownTilted = tilted
            bodyLayer.magnificationFilter = tilted ? .linear : .nearest
            bodyLayer.minificationFilter = tilted ? .linear : .nearest
            bodyLayer.allowsEdgeAntialiasing = tilted
        }

        // 구름 (멈춰서 쉴 때만)
        cloudLayer.isHidden = !onCloud
        if onCloud {
            cloudLayer.position = CGPoint(x: ((W - Sprites.cloudWidth) / 2).rounded(), y: Pet.baseY + float - 2)
        }

        // 파티클: 레이어를 재사용
        var nb = 0, nf = 0
        for p in particles {
            let l: CALayer
            if p.bobs {
                l = poolLayer(&frontPool, nf, in: frontLayer); nf += 1
            } else {
                l = poolLayer(&backPool, nb, in: backLayer); nb += 1
            }
            if l.contents as! CGImage? !== p.image {
                l.contents = p.image
                l.bounds = CGRect(origin: .zero, size: p.size)
            }
            l.isHidden = false
            l.position = CGPoint(x: p.pos.x.rounded(), y: (p.pos.y + (p.bobs ? float : 0)).rounded())
            l.opacity = Float(max(0, 1 - p.age / p.life))
        }
        for i in nb..<backPool.count where !backPool[i].isHidden { backPool[i].isHidden = true }
        for i in nf..<frontPool.count where !frontPool[i].isHidden { frontPool[i].isHidden = true }

        // 말풍선 (클릭할 때 한 번만 그려 둔 이미지)
        let showBubble = bubbleAge < Config.bubbleDuration
        if showBubble, bubbleArt == nil {
            let (small, big) = Trip.text()
            bubbleArt = makeBubble(small: small, big: big, line: Palette.bubbleLine, bigColor: Palette.bubbleBig, maxWidth: W - 4)
        }
        if showBubble, let art = bubbleArt {
            if shownBubble !== art.image {
                bubbleLayer.contents = art.image
                bubbleLayer.bounds = CGRect(origin: .zero, size: art.size)
                shownBubble = art.image
            }
            let popIn = min(1, bubbleAge / 0.15)
            let fadeOut = min(1, (Config.bubbleDuration - bubbleAge) / 0.3)
            let sc = 0.7 + 0.3 * popIn
            bubbleLayer.isHidden = false
            bubbleLayer.opacity = Float(max(0, min(popIn, fadeOut)))
            bubbleLayer.transform = CATransform3DMakeScale(sc, sc, 1)
            let cx = W / 2
            bubbleLayer.position = CGPoint(x: (cx - art.size.width / 2).rounded() + art.size.width / 2, y: sy + Sprites.height + 2)
        } else if !bubbleLayer.isHidden {
            bubbleLayer.isHidden = true
        }
        CATransaction.commit()
    }

    private func poolLayer(_ pool: inout [CALayer], _ i: Int, in parent: CALayer) -> CALayer {
        if i < pool.count { return pool[i] }
        let l = CALayer()
        l.anchorPoint = .zero
        l.contentsScale = CGFloat(Sprites.imageScale)
        l.magnificationFilter = .nearest
        l.minificationFilter = .nearest
        l.actions = Pet.noActions
        parent.addSublayer(l)
        pool.append(l)
        return l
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
        statusItem.button?.title = "✈️"
        let menu = NSMenu()
        menu.delegate = self
        summaryItem = NSMenuItem(title: Trip.summary, action: nil, keyEquivalent: "")
        summaryItem.isEnabled = false
        menu.addItem(summaryItem)
        menu.addItem(NSMenuItem(title: "여행 D-day 설정…", action: #selector(setTrip), keyEquivalent: "d"))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "비행기 추가", action: #selector(addPetAction), keyEquivalent: "n"))
        menu.addItem(NSMenuItem(title: "모두 불러오기", action: #selector(summon), keyEquivalent: "s"))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        for item in menu.items where item.action != nil && item.action != #selector(NSApplication.terminate(_:)) { item.target = self }
        statusItem.menu = menu

        addPet()

        schedule(1 / Config.fps)

        // 처음 실행이고 여행 날짜가 없으면 바로 물어보기
        if Trip.date == nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in self?.setTrip() }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) { summaryItem.title = Trip.summary }

    func tick() {
        let now = CACurrentMediaTime()
        let dt = CGFloat(min(now - lastTick, 0.3))
        lastTick = now
        var want = 0.25
        for p in pets {
            p.update(dt)
            want = min(want, p.frameInterval)
        }
        // 펫 상태에 맞춰 타이머 간격 조정 (가만히 있으면 덜 깨어남)
        if abs((timer?.timeInterval ?? 0) - want) > 0.001 { schedule(want) }
    }

    /// 느린 간격으로 쉬던 중에 클릭 등이 오면 바로 빠른 간격으로
    func speedUp() {
        if (timer?.timeInterval ?? 0) > 1 / Config.fps + 0.001 { schedule(1 / Config.fps) }
    }

    func schedule(_ interval: Double) {
        timer?.invalidate()
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = interval * 0.2   // 타이머 묶음 처리 허용 → 깨어나는 횟수 감소
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// 여행 이름 + 달력으로 날짜 고르기
    @objc func setTrip() {
        NSApp.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        alert.messageText = "여행 D-day 설정"
        alert.informativeText = "여행 이름과 날짜를 정하면, 비행기를 눌렀을 때 D-day를 알려줘요."

        let nameField = NSTextField(frame: NSRect(x: 0, y: 160, width: 260, height: 24))
        nameField.placeholderString = "예: 제주도 여행 (10자까지)"
        if UserDefaults.standard.string(forKey: "tripName") != nil { nameField.stringValue = Trip.name }

        let picker = NSDatePicker(frame: NSRect(x: 0, y: 0, width: 260, height: 152))
        picker.datePickerStyle = .clockAndCalendar
        picker.datePickerElements = .yearMonthDay
        picker.minDate = Calendar.current.startOfDay(for: Date())
        picker.dateValue = Trip.date ?? Calendar.current.date(byAdding: .day, value: 7, to: Date())!

        let box = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 186))
        box.addSubview(nameField)
        box.addSubview(picker)
        alert.accessoryView = box

        alert.addButton(withTitle: "저장")
        alert.addButton(withTitle: "취소")
        if Trip.date != nil { alert.addButton(withTitle: "삭제") }
        alert.window.initialFirstResponder = nameField

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            Trip.save(name: nameField.stringValue, date: picker.dateValue)
            pets.first?.poke()               // 바로 말풍선으로 확인
        case .alertThirdButtonReturn:
            Trip.clear()
        default:
            break
        }
    }

    @objc func addPetAction() { addPet() }

    /// 화면 아무 곳에 반짝이며 스르륵 나타남
    func addPet() {
        let a = Pet.area(of: NSScreen.main ?? NSScreen.screens[0])
        let p0 = CGPoint(x: .random(in: a.minX...a.maxX), y: .random(in: a.minY...a.maxY))
        let pet = Pet(at: p0)
        pet.enter(.hover, duration: 1.2)
        pet.sparkleBurst()
        pet.onRemove = { [weak self] p in self?.pets.removeAll { $0 === p } }
        pet.onActivity = { [weak self] in self?.speedUp() }
        pets.append(pet)
    }

    /// 비행기들이 커서 쪽으로 날아옴
    @objc func summon() {
        let m = NSEvent.mouseLocation
        for p in pets where !p.leaving {
            p.enter(.fly)
            p.target = CGPoint(x: m.x - Pet.W / 2 + .random(in: -80...80), y: m.y - 30 + .random(in: -40...40))
            p.speed = 320
        }
        speedUp()
    }
}

/// 디버그용: `TravelPlane --render out.png` → 주요 포즈를 한 장의 PNG로 저장
func renderPreview(to path: String) {
    let poses: [(PetState, CGFloat, CGFloat, CGFloat, CGFloat)] = [   // 상태, 프로펠러, 기울기, 말풍선, 폴짝
        (.hover, 0, 0, 1, 0.25), (.fly, 0, 0, 99, -1), (.fly, 1, 0.25, 99, -1), (.fly, 0, -0.25, 99, -1),
        (.rest, 0, 0, 99, -1), (.sleep, 0, 0, 99, -1),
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
    for (i, (st, prop, tl, bub, hop)) in poses.enumerated() {
        pet.state = st; pet.propPhase = prop; pet.tilt = tl; pet.bubbleAge = bub; pet.clock = 0
        pet.hopT = hop >= 0 ? hop : -1
        pet.vel = st == .fly ? CGVector(dx: 100, dy: 0) : .zero
        pet.particles = []
        if st == .fly {   // 구름 꼬리 미리보기
            for k in 0..<3 {
                var p = Particle(sprite: Sprites.puff, pos: CGPoint(x: 40 - CGFloat(k) * 14, y: Pet.baseY + 27),
                                 vel: .zero, age: CGFloat(k) * 0.15, life: 0.55, color: Palette.puff, scale: 2.5)
                p.bobs = false
                pet.particles.append(p)
            }
        }
        pet.syncLayers()   // 실행 중과 같은 레이어 경로로 그림
        ctx.saveGState()
        ctx.translateBy(x: CGFloat(i) * sz.width, y: 0)
        pet.view.layer?.render(in: ctx)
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
