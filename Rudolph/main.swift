import AppKit

// MARK: - 설정값

enum Config {
    static let px: CGFloat = 2                               // 픽셀 1칸 = 화면 3pt
    static let windowSize = CGSize(width: 170, height: 170)  // 펫 창 크기 (말풍선/하트 공간 포함)
    static let flySpeed: ClosedRange<CGFloat> = 70...150     // 날아다니는 속도 (pt/s)
    static let maxThrow: CGFloat = 2200                      // 던지기 최대 속도
    static let fps: Double = 30                              // 빠르게 움직일 때 최대 갱신 빈도
    static let bubbleDuration: CGFloat = 4                   // 말풍선 표시 시간 (초)
}

enum PetState { case fly, hover, rest, sleep, glide, dragged }

// MARK: - 픽셀 스프라이트

enum Sprites {
    // 오른쪽을 보는 루돌프 몸통 (24 x 16). 외곽선은 코드에서 자동으로 둘러줌.
    // A 뿔  B 갈색  L 밝은 갈색  E 눈  R 빨간 코  r 코 하이라이트  W 흰 꼬리  G 목걸이  Y 방울
    static let body: [String] = [
        "..............A..A...A..",
        "..............AA.A..AA..",
        "...............AAA.AA...",
        ".................A.A....",
        ".................A.A....",
        "...............BBBBB....",
        "............BBBBBBBBB...",
        "..............BBBBEBB...",
        "..............BBBBELLLRr",
        ".............BBBBBLLLLRR",
        ".............BBBBLLLL...",
        ".WWBBBBBBBBBBBBBB.......",
        "..WBBBBBBBBBBGGGG.......",
        "...BBBBBBBBBBBBYB.......",
        "...BBBLLLLLLLLBBB.......",
        "....BBLLLLLLLLBB........",
    ]

    static let cols = 26   // 24 + 외곽선 여백 2
    static let rows = 27   // 폴짝 뛸 때 뿔이 안 잘리도록 위쪽 여백 포함
    static let ground = 25 // 발굽 줄
    static var width: CGFloat { CGFloat(cols) * Config.px }
    static var height: CGFloat { CGFloat(rows) * Config.px }

    struct Pose: Hashable {
        var legs: SIMD4<Int> = .zero    // 다리 끝 x 이동량 [뒷다리(먼쪽), 앞다리(먼쪽), 뒷다리, 앞다리]
        var bob = 0                     // 몸이 위로 뜨는 칸 수
        var lift = 0                    // 발이 올라가는 칸 수
        var lying = false
        var eyesClosed = false
    }

    // 하늘을 달리는 4프레임 (갤럽)
    static let run: [Pose] = [
        Pose(legs: [-3, 3, -2, 2], bob: 0, lift: 0),
        Pose(legs: [-1, 2, 1, 1], bob: 1, lift: 1),
        Pose(legs: [2, -2, 3, -1], bob: 2, lift: 2),
        Pose(legs: [1, 0, 0, -1], bob: 1, lift: 0),
    ]
    static let stand = Pose()
    static let tuck = Pose(legs: [2, -2, 3, -1], bob: 0, lift: 2)
    static let dangle = [Pose(legs: [-1, 1, 1, -1]), Pose(legs: [1, -1, -1, 1])]
    static let lie = Pose(lying: true)
    static let lieSleep = Pose(lying: true, eyesClosed: true)

    private static var cache: [Pose: [[Character]]] = [:]

    static func frame(_ p: Pose) -> [[Character]] {
        let key = p
        if let g = cache[key] { return g }

        var g = Array(repeating: Array(repeating: Character("."), count: cols), count: rows)
        let top = p.lying ? 9 : 4 - p.bob

        if !p.lying {
            let hips: [(Int, Character)] = [(4, "D"), (13, "D"), (6, "B"), (15, "B")]
            let start = top + 16, end = ground - p.lift
            for (i, (hx, ch)) in hips.enumerated() where end >= start {
                let n = max(1, end - start)
                for r in start...end {
                    let x = hx + 1 + Int((Double(p.legs[i]) * Double(r - start) / Double(n)).rounded())
                    g[r][x] = r == end ? "H" : ch
                }
            }
        } else {
            for c in [5, 6, 16, 17] { g[ground][c] = "H" }
        }

        for (r, line) in body.enumerated() {
            for (c, ch) in line.enumerated() where ch != "." { g[r + top][c + 1] = ch }
        }
        if p.eyesClosed {
            g[top + 7][19] = "B"
            g[top + 8][18] = "k"; g[top + 8][19] = "k"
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

    static func color(_ ch: Character, collar: Int) -> NSColor? {
        switch ch {
        case "K": return hex(0x3A2213)
        case "B": return hex(0x9B5D33)
        case "D": return hex(0x6E3F22)
        case "L": return hex(0xE0B07A)
        case "A": return hex(0xD8B878)
        case "W": return hex(0xFFF6E8)
        case "E", "k": return hex(0x1B1B1B)
        case "R": return hex(0xE8282B)
        case "r": return hex(0xFFA0A0)
        case "G": return hex(collar)
        case "Y": return hex(0xF4C542)
        case "H": return hex(0x2B1A10)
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

    // MARK: 미리 그려 둔 이미지 (매 프레임 픽셀을 다시 칠하지 않음)

    /// 화면과 같은 색 공간으로 만들어야 Core Animation이 그릴 때마다 색 변환을 안 함 (CPU 절약)
    static let displaySpace: CGColorSpace = NSScreen.main?.colorSpace?.cgColorSpace
        ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    static let imageScale = 2   // 이미지 해상도 (화면 2배)

    static func bitmap(_ w: Int, _ h: Int) -> CGContext {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: displaySpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setShouldAntialias(false)
        return ctx
    }

    static let bodyMargin: CGFloat = 0.5   // pt
    struct BodyKey: Hashable { var pose: Pose; var flip: Bool; var collar: Int }
    struct BodyArt { let image: CGImage; let noses: [CGPoint] }   // noses: 코 칸 중심 (pt, 스프라이트 기준)
    private static var bodyArts: [BodyKey: BodyArt] = [:]

    /// 포즈 × 방향 × 목걸이 색 → 외곽선까지 포함된 몸통 이미지 (한 번만 그림)
    static func body(_ key: BodyKey) -> BodyArt {
        if let a = bodyArts[key] { return a }
        let g = frame(key.pose)
        // 원래 그리기처럼 칸마다 0.25pt씩 겹쳐 칠함 → 가장자리에 1px 여백 (스프라이트 레이어가 0.5pt 더 큼)
        let px = CGFloat(Config.px) * CGFloat(imageScale), m = bodyMargin * CGFloat(imageScale)
        let ctx = bitmap(cols * Int(px) + 2 * Int(m), rows * Int(px) + 2 * Int(m))
        var noses: [CGPoint] = []
        for r in 0..<rows {
            for c in 0..<cols {
                let x = key.flip ? cols - 1 - c : c
                if g[r][c] == "R" {
                    noses.append(CGPoint(x: (CGFloat(x) + 0.5) * Config.px, y: (CGFloat(rows - 1 - r) + 0.5) * Config.px))
                }
                guard let col = color(g[r][c], collar: key.collar) else { continue }
                ctx.setFillColor(col.cgColor)
                ctx.fill(CGRect(x: m + CGFloat(x) * px, y: m + CGFloat(rows - 1 - r) * px, width: px, height: px)
                    .insetBy(dx: -0.25 * CGFloat(imageScale), dy: -0.25 * CGFloat(imageScale)))
            }
        }
        let a = BodyArt(image: ctx.makeImage()!, noses: noses)
        bodyArts[key] = a
        return a
    }

    static let cloudSize = CGSize(width: CGFloat(cloud[0].count) * Config.px, height: CGFloat(cloud.count) * Config.px)
    static let cloudImage: CGImage = {
        let px = Int(Config.px) * imageScale, h = cloud.count
        let ctx = bitmap(cloud[0].count * px, h * px)
        for (r, line) in cloud.enumerated() {
            for (c, ch) in line.enumerated() {
                guard let col = cloudColor(ch) else { continue }
                ctx.setFillColor(col.cgColor)
                ctx.fill(CGRect(x: c * px, y: (h - 1 - r) * px, width: px, height: px))
            }
        }
        return ctx.makeImage()!
    }()

    private static var particleImages: [String: CGImage] = [:]

    /// 파티클 한 종류(모양 × 색 × 크기) → 이미지. 생성할 때만 조회.
    static func particleImage(_ sprite: [String], rgb: Int, scale s: CGFloat) -> CGImage {
        let key = "\(sprite.joined(separator: "/"))|\(rgb)|\(s)"
        if let img = particleImages[key] { return img }
        let k = CGFloat(imageScale), w = sprite[0].count, h = sprite.count
        let ctx = bitmap(Int((CGFloat(w) * s * k).rounded(.up)), Int((CGFloat(h) * s * k).rounded(.up)))
        ctx.setFillColor(hex(rgb).cgColor)
        for (r, line) in sprite.enumerated() {
            for (c, ch) in line.enumerated() where ch == "X" {
                ctx.fill(CGRect(x: (CGFloat(c) * s * k).rounded(), y: (CGFloat(h - 1 - r) * s * k).rounded(),
                                width: (s * k).rounded(), height: (s * k).rounded()))
            }
        }
        let img = ctx.makeImage()!
        particleImages[key] = img
        return img
    }
}

func hex(_ v: Int) -> NSColor {
    NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
            blue: CGFloat(v & 0xFF) / 255, alpha: 1)
}

/// 크리스마스까지 남은 날 → (윗줄, 큰 글씨)
func christmasText(now: Date = Date()) -> (String, String) {
    let cal = Calendar.current
    let today = cal.startOfDay(for: now)
    let year = cal.component(.year, from: today)
    var xmas = cal.date(from: DateComponents(year: year, month: 12, day: 25))!
    if today > xmas { xmas = cal.date(from: DateComponents(year: year + 1, month: 12, day: 25))! }
    let days = cal.dateComponents([.day], from: today, to: xmas).day ?? 0
    switch days {
    case 0:  return ("오늘은 12월 25일!", "메리 크리스마스!")
    case 1:  return ("크리스마스 이브! 내일이에요", "D-1")
    default: return ("크리스마스(12/25)까지", "D-\(days)")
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
    let image: CGImage
    let size: CGSize       // pt
    var pos: CGPoint
    var vel: CGVector
    var age: CGFloat = 0
    var life: CGFloat
}

// MARK: - 펫 뷰

final class PetView: NSView {
    weak var pet: Pet?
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
    let collar: Int            // 목걸이 색 (0xRRGGBB)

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

    var animPhase: CGFloat = 0
    var squash: CGFloat = 1
    var blinkTimer: CGFloat = .random(in: 2...5)
    var blinking: CGFloat = 0
    var glow: CGFloat = 1
    var particles: [Particle] = []
    var zzzTimer: CGFloat = 0
    var bubbleAge: CGFloat = .infinity
    var bubbleArt: BubbleArt?     // 말풍선 이미지 (클릭할 때마다 새로 그림)
    var fade: CGFloat = 0      // 0 → 1 서서히 나타나기
    var leaving = false

    var dragOffset = CGPoint.zero
    var dragStart = CGPoint.zero
    var dragSamples: [(CGPoint, TimeInterval)] = []

    var onRemove: ((Pet) -> Void)?
    var onWake: (() -> Void)?  // 상태가 바뀌어 갱신 빈도를 다시 맞춰야 할 때

    static var W: CGFloat { Config.windowSize.width }
    static var H: CGFloat { Config.windowSize.height }
    static let baseY: CGFloat = 8                  // 창 바닥에서 스프라이트까지 여백
    static let cloudLift: CGFloat = 12             // 구름 위에 앉을 때 올라가는 높이

    init(collar: Int, at origin: CGPoint) {
        self.collar = collar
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
        setupLayers()
        view.pet = self
        dir = Bool.random() ? 1 : -1
        window.orderFrontRegardless()
    }

    // MARK: 화면 영역

    var currentScreen: NSScreen {
        let center = CGPoint(x: pos.x + Pet.W / 2, y: pos.y + 40)
        return NSScreen.screens.first { $0.frame.contains(center) }
            ?? NSScreen.screens.min { dist($0.frame, center) < dist($1.frame, center) }
            ?? NSScreen.main!
    }

    private func dist(_ r: CGRect, _ p: CGPoint) -> CGFloat {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX), dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return dx * dx + dy * dy
    }

    /// 창 원점이 움직일 수 있는 범위 (루돌프 몸이 화면 안에 있도록)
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
        onWake?()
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

    var lastOrigin = CGPoint(x: -99999, y: -99999)
    var lastAlpha: CGFloat = -1

    /// 지금 상태에 필요한 갱신 간격 (초). 앱 타이머가 이 값으로 다시 맞춰짐 → 가만히 있을 땐 거의 안 깨어남.
    /// 움직임은 경과 시간(dt)으로 계산하므로 간격이 달라도 속도는 같음.
    var frameInterval: Double {
        let speed = hypot(vel.dx, vel.dy)
        let fast = leaving || fade < 1 || abs(squash - 1) > 0.01 || glow < 0.5
            || state == .dragged || state == .glide || bubbleAge < 0.2
            || (bubbleAge < Config.bubbleDuration && bubbleAge > Config.bubbleDuration - 0.35)
            || (state != .fly && speed > 20)
            || particles.contains { hypot($0.vel.dx, $0.vel.dy) > 45 }
        var t: Double
        if fast { t = 1 / Config.fps }
        else {
            switch state {
            case .fly:   t = speed > 200 ? 1 / Config.fps : 1.0 / 20
            case .hover: t = 1.0 / 10
            case .rest, .sleep: t = particles.isEmpty ? 1.0 / 5 : 1.0 / 8
            default:     t = 1.0 / 20
            }
            if bubbleAge < Config.bubbleDuration || !particles.isEmpty { t = min(t, 1.0 / 12) }
        }
        // 눈 깜빡임(0.15초)을 놓치지 않도록 시작·끝에 맞춰 깨어남
        if blinking > 0 { t = min(t, max(Double(blinking), 1 / Config.fps)) }
        else { t = min(t, max(Double(blinkTimer), 1 / Config.fps)) }
        return t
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
            animPhase += dt * (5 + hypot(vel.dx, vel.dy) / 18)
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
                    spawn(Sprites.zzz, rgb: 0x7A8CA8, scale: 2,
                          at: CGPoint(x: Pet.W / 2 + dir * 24, y: 72), vel: CGVector(dx: dir * 8, dy: 22), life: 2.2)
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
            animPhase += dt * 6
            if hypot(vel.dx, vel.dy) < 25 { enter(.hover, duration: .random(in: 0.8...2)) }

        case .dragged:
            animPhase += dt * 8
        }

        // 화면 밖으로 안 나가게 (드래그 중 제외)
        if state != .dragged {
            pos.x = min(max(pos.x, a.minX), a.maxX)
            pos.y = min(max(pos.y, a.minY), a.maxY)
        }
        if (state == .fly || state == .glide), abs(vel.dx) > 12 { dir = vel.dx > 0 ? 1 : -1 }

        // 위로 날면 고개 들고, 아래로 날면 숙이기
        let wantTilt: CGFloat = (state == .fly || state == .glide)
            ? max(-0.3, min(0.3, atan2(vel.dy, abs(vel.dx) + 60))) : 0
        tilt += (wantTilt - tilt) * min(1, dt * 6)

        squash += (1 - squash) * min(1, dt * 10)

        blinkTimer -= dt
        if blinkTimer <= 0 { blinking = 0.15; blinkTimer = .random(in: 2...6) }
        if blinking > 0 { blinking -= dt }
        glow += dt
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

    func faceMouse() {
        let mx = NSEvent.mouseLocation.x - (pos.x + Pet.W / 2)
        if abs(mx) > 30 { dir = mx > 0 ? 1 : -1 }
    }

    func spawn(_ sprite: [String], rgb: Int, scale: CGFloat, at p: CGPoint, vel: CGVector, life: CGFloat) {
        let size = CGSize(width: CGFloat(sprite[0].count) * scale, height: CGFloat(sprite.count) * scale)
        particles.append(Particle(image: Sprites.particleImage(sprite, rgb: rgb, scale: scale), size: size,
                                  pos: p, vel: vel, life: life))
    }

    func sparkleBurst() {
        for i in 0..<8 {
            let ang = CGFloat(i) / 8 * .pi * 2
            spawn(Sprites.sparkle, rgb: 0xFFD54A, scale: 2,
                  at: CGPoint(x: Pet.W / 2 - 5 + cos(ang) * 20, y: 40 + sin(ang) * 16),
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

    /// 클릭: 멈춰서 크리스마스 D-day 말풍선 + 하트 + 코 반짝
    func poke() {
        enter(.hover, duration: Config.bubbleDuration)
        vel = CGVector(dx: 0, dy: 90)   // 살짝 폴짝
        squash = 0.85
        glow = 0
        bubbleAge = 0
        bubbleArt = nil
        faceMouse()
        for i in 0..<3 {
            spawn(Sprites.heart, rgb: 0xFF5C8A, scale: 2.4,
                  at: CGPoint(x: Pet.W / 2 - 6 + CGFloat(i - 1) * 22, y: 62),
                  vel: CGVector(dx: CGFloat(i - 1) * 20, dy: .random(in: 25...40)), life: 1.2)
        }
        onWake?()
    }

    func showMenu(_ e: NSEvent, in v: NSView) {
        let menu = NSMenu()
        let target = MenuTarget(pet: self)
        let items = [
            NSMenuItem(title: state == .sleep ? "깨우기" : "재우기", action: #selector(MenuTarget.toggleSleep(_:)), keyEquivalent: ""),
            NSMenuItem(title: "북극으로 보내기 (삭제)", action: #selector(MenuTarget.remove(_:)), keyEquivalent: ""),
        ]
        for item in items { item.target = target; item.representedObject = target; menu.addItem(item) }
        NSMenu.popUpContextMenu(menu, with: e, for: v)
    }

    func leave() { leaving = true; sparkleBurst(); onWake?() }
    func close() { window.orderOut(nil); window.close() }

    // MARK: 그리기

    var currentPose: Sprites.Pose {
        var p: Sprites.Pose
        switch state {
        case .fly:     p = hypot(vel.dx, vel.dy) > 25 ? Sprites.run[Int(animPhase) % 4] : Sprites.stand
        case .hover:   p = Sprites.stand
        case .rest:    p = Sprites.lie
        case .sleep:   p = Sprites.lieSleep
        case .glide:   p = Sprites.tuck
        case .dragged: p = Sprites.dangle[Int(animPhase) % 2]
        }
        if blinking > 0 { p.eyesClosed = true }
        return p
    }

    var onCloud: Bool { state == .rest || state == .sleep }

    // MARK: 레이어 (픽셀을 다시 칠하지 않고 미리 그린 이미지만 바꿔 끼움)

    let bodyLayer = CALayer()      // 기울기·찌그러짐을 담당하는 그릇 (코 불빛 + 몸통)
    let spriteLayer = CALayer()
    var glowLayers: [CALayer] = []
    let cloudLayer = CALayer(), bubbleLayer = CALayer()
    var particleLayers: [CALayer] = []
    var shownKey: Sprites.BodyKey?
    var shownBubble: CGImage?
    var shownLinear = false
    static let noActions: [String: CAAction] = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull(),
                                                "transform": NSNull(), "opacity": NSNull(), "hidden": NSNull(),
                                                "magnificationFilter": NSNull(), "minificationFilter": NSNull()]

    func setupLayers() {
        guard let root = view.layer else { return }
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        for l in [bodyLayer, spriteLayer, cloudLayer, bubbleLayer] {
            l.contentsScale = scale
            l.magnificationFilter = .nearest
            l.minificationFilter = .nearest
            l.actions = Pet.noActions
        }
        root.addSublayer(bodyLayer)
        root.addSublayer(cloudLayer)
        root.addSublayer(bubbleLayer)

        bodyLayer.anchorPoint = CGPoint(x: 0.5, y: 0)
        bodyLayer.bounds = CGRect(x: 0, y: 0, width: Sprites.width, height: Sprites.height)
        let glowColor = CGColor(srgbRed: 1, green: 0.2, blue: 0.2, alpha: 1)
        for _ in 0..<4 {
            let g = CALayer()
            g.actions = Pet.noActions
            g.bounds = CGRect(x: 0, y: 0, width: 20, height: 20)
            g.cornerRadius = 10
            g.backgroundColor = glowColor
            g.isHidden = true
            bodyLayer.addSublayer(g)
            glowLayers.append(g)
        }
        spriteLayer.frame = bodyLayer.bounds.insetBy(dx: -Sprites.bodyMargin, dy: -Sprites.bodyMargin)
        bodyLayer.addSublayer(spriteLayer)

        cloudLayer.contents = Sprites.cloudImage
        cloudLayer.anchorPoint = .zero
        cloudLayer.bounds = CGRect(origin: .zero, size: Sprites.cloudSize)
        cloudLayer.isHidden = true

        bubbleLayer.anchorPoint = CGPoint(x: 0.5, y: 0)
        bubbleLayer.magnificationFilter = .linear
        bubbleLayer.minificationFilter = .linear
        bubbleLayer.isHidden = true
    }

    /// 매 프레임: 바뀐 것만 레이어에 반영
    func syncLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let float = state == .dragged ? 0 : (sin(clock * 2.4) * 3).rounded()   // 둥실둥실
        let sx = ((Pet.W - Sprites.width) / 2).rounded()
        let sy = Pet.baseY + float + (onCloud ? Pet.cloudLift : 0)

        // 몸통: 포즈·방향이 바뀔 때만 이미지 교체
        let key = Sprites.BodyKey(pose: currentPose, flip: dir < 0, collar: collar)
        if key != shownKey {
            let art = Sprites.body(key)
            spriteLayer.contents = art.image
            for (i, g) in glowLayers.enumerated() {
                g.isHidden = i >= art.noses.count
                if i < art.noses.count { g.position = art.noses[i] }
            }
            shownKey = key
        }
        let bp = CGPoint(x: sx + Sprites.width / 2, y: sy)
        if bodyLayer.position != bp { bodyLayer.position = bp }
        // 원래 그리기와 같은 순서: 아래 가운데 기준으로 찌그러뜨린 뒤, 몸 중심 기준으로 기울이기
        let h2 = Sprites.height / 2
        var t = CATransform3DMakeScale(squash, 1 / squash, 1)
        if tilt != 0 {
            t = CATransform3DConcat(t, CATransform3DMakeTranslation(0, -h2, 0))
            t = CATransform3DConcat(t, CATransform3DMakeRotation(tilt * dir, 0, 0, 1))
            t = CATransform3DConcat(t, CATransform3DMakeTranslation(0, h2, 0))
        }
        if !CATransform3DEqualToTransform(bodyLayer.transform, t) { bodyLayer.transform = t }
        let linear = tilt.magnitude > 0.02   // 기울어질 땐 계단 현상 줄이기
        if linear != shownLinear {
            let f: CALayerContentsFilter = linear ? .linear : .nearest
            spriteLayer.magnificationFilter = f; spriteLayer.minificationFilter = f
            shownLinear = linear
        }

        // 코 불빛
        let pulse = Float(0.18 + 0.12 * sin(glow * 3) + max(0, 0.5 - glow))
        for g in glowLayers where !g.isHidden && abs(g.opacity - pulse) > 0.004 { g.opacity = pulse }

        // 구름 (몸 앞쪽)
        cloudLayer.isHidden = !onCloud
        if onCloud {
            let cp = CGPoint(x: ((Pet.W - Sprites.cloudSize.width) / 2).rounded(), y: Pet.baseY + float - 2)
            if cloudLayer.position != cp { cloudLayer.position = cp }
        }

        // 파티클: 레이어를 재사용
        while particleLayers.count < particles.count {
            let l = CALayer()
            l.contentsScale = spriteLayer.contentsScale
            l.magnificationFilter = .nearest
            l.minificationFilter = .nearest
            l.anchorPoint = .zero
            l.actions = Pet.noActions
            view.layer?.insertSublayer(l, below: bubbleLayer)
            particleLayers.append(l)
        }
        for i in particleLayers.indices {
            let l = particleLayers[i]
            guard i < particles.count else { if !l.isHidden { l.isHidden = true }; continue }
            let p = particles[i]
            if l.contents as! CGImage? !== p.image {
                l.contents = p.image
                l.bounds = CGRect(origin: .zero, size: p.size)
            }
            l.isHidden = false
            l.position = CGPoint(x: p.pos.x.rounded(), y: (p.pos.y + float).rounded())
            l.opacity = Float(max(0, 1 - p.age / p.life))
        }

        // 말풍선: 크리스마스 D-day (클릭할 때 한 번만 그린 이미지)
        let showBubble = bubbleAge < Config.bubbleDuration
        bubbleLayer.isHidden = !showBubble
        if showBubble {
            if bubbleArt == nil {
                let (small, big) = christmasText()
                bubbleArt = makeBubble(small: small, big: big, line: hex(0x3A2213), bigColor: hex(0xD62828), maxWidth: Pet.W - 4)
            }
            if let art = bubbleArt {
                if shownBubble !== art.image {
                    bubbleLayer.contents = art.image
                    bubbleLayer.bounds = CGRect(origin: .zero, size: art.size)
                    shownBubble = art.image
                }
                let popIn = min(1, bubbleAge / 0.15)
                let fadeOut = min(1, (Config.bubbleDuration - bubbleAge) / 0.3)
                bubbleLayer.opacity = Float(max(0, min(popIn, fadeOut)))
                let sc = 0.7 + 0.3 * popIn
                bubbleLayer.transform = CATransform3DMakeScale(sc, sc, 1)
                let cx = Pet.W / 2
                bubbleLayer.position = CGPoint(x: (cx - art.size.width / 2).rounded() + art.size.width / 2,
                                               y: sy + Sprites.height - 2)
            }
        }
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

final class AppDelegate: NSObject, NSApplicationDelegate {
    var pets: [Pet] = []
    var statusItem: NSStatusItem!
    var timer: Timer?
    var lastTick = CACurrentMediaTime()

    // 루돌프마다 목걸이 색만 다르게
    let collars: [Int] = [0x2F8F46, 0xC8202A, 0x2E6FD8, 0x8A44C8, 0xF08A24]

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "🦌"
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "루돌프 추가", action: #selector(addPetAction), keyEquivalent: "n"))
        menu.addItem(NSMenuItem(title: "모두 불러오기", action: #selector(summon), keyEquivalent: "s"))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        for item in menu.items where item.action != #selector(NSApplication.terminate(_:)) { item.target = self }
        statusItem.menu = menu

        schedule(1 / Config.fps)
        addPet()
    }

    func tick() {
        let now = CACurrentMediaTime()
        let dt = CGFloat(min(now - lastTick, 0.25))   // 간격이 바뀌어도 dt로 계산 → 속도 동일
        lastTick = now
        for p in pets { p.update(dt) }
        reschedule()
    }

    /// 펫들 중 가장 바쁜 상태에 맞춰 타이머 간격 조정
    func reschedule() {
        var want = 0.5
        for p in pets { want = min(want, p.frameInterval) }
        if abs((timer?.timeInterval ?? 0) - want) > 0.001 { schedule(want) }
    }

    func schedule(_ interval: Double) {
        timer?.invalidate()
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = interval * 0.25        // 타이머 묶음 처리 허용 → 깨어나는 횟수 감소
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    @objc func addPetAction() { addPet() }

    /// 화면 아무 곳에 반짝이며 스르륵 나타남
    func addPet() {
        let a = Pet.area(of: NSScreen.main ?? NSScreen.screens[0])
        let p0 = CGPoint(x: .random(in: a.minX...a.maxX), y: .random(in: a.minY...a.maxY))
        let pet = Pet(collar: collars[pets.count % collars.count], at: p0)
        pet.enter(.hover, duration: 1.2)
        pet.sparkleBurst()
        pet.onRemove = { [weak self] p in self?.pets.removeAll { $0 === p } }
        pet.onWake = { [weak self] in self?.reschedule() }
        pets.append(pet)
        reschedule()
    }

    /// 루돌프들이 커서 쪽으로 날아옴
    @objc func summon() {
        let m = NSEvent.mouseLocation
        for p in pets where !p.leaving {
            p.enter(.fly)
            p.target = CGPoint(x: m.x - Pet.W / 2 + .random(in: -80...80), y: m.y - 40 + .random(in: -40...40))
            p.speed = 320
        }
    }
}

/// 디버그용: `DesktopPet --render out.png` → 주요 포즈를 한 장의 PNG로 저장
func renderPreview(to path: String) {
    let poses: [(PetState, CGFloat, CGFloat, CGFloat)] = [   // 상태, animPhase, 기울기, 말풍선
        (.hover, 0, 0, 1), (.fly, 0, 0, 99), (.fly, 1, 0.25, 99), (.fly, 2, -0.25, 99), (.fly, 3, 0, 99),
        (.rest, 0, 0, 99), (.sleep, 0, 0, 99), (.dragged, 0, 0, 99),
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
    let pet = Pet(collar: 0x2F8F46, at: .zero)
    pet.window.orderOut(nil)
    for (i, (st, ph, tl, bub)) in poses.enumerated() {
        pet.state = st; pet.animPhase = ph; pet.tilt = tl; pet.bubbleAge = bub; pet.clock = 0
        pet.vel = st == .fly ? CGVector(dx: 100, dy: 0) : .zero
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
