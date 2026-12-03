import AppKit

// 데브몬: 개발 PC 프로세스 감시 펫
// CPU·메모리를 갑자기 많이 먹는 프로세스를 찾아 PID를 알려주고 kill -9 할 수 있게 해 줌.
// 평소엔 화면 아래를 돌아다니다가 문제가 생기면 점프하면서 경고등을 켬.
// 기획: docs/devmon-pet-plan.md
//
// 지금 단계(M1): 수집 + 판정만. 펫 화면은 M2에서.
//   DevMon --dump                 지금 상태를 JSON으로 출력
//   DevMon --dump --samples 20    3초 간격으로 20번 수집한 뒤 출력 (급증 판정 확인용)

// MARK: - 설정값

enum Config {
    static let sampleInterval: TimeInterval = 3      // 수집 주기 (초)
    static let historySeconds: Double = 120          // 프로세스별로 기억하는 기간

    // 🔴 CPU 급증: 최근 cpuSpikeStreak번 연속 cpuSpikeNow% 이상 + 그 전 평균이 cpuSpikeBaseline% 미만
    static let cpuSpikeNow: Double = 150             // %CPU (100 = 코어 1개)
    static let cpuSpikeBaseline: Double = 50
    static let cpuSpikeStreak = 3
    static let cpuSpikeClear: Double = 100           // 이 아래로 내려가면 경고 해제
    // 🔴 CPU 지속 과부하: cpuSustainedSeconds 넘게 계속 cpuSustained% 이상
    static let cpuSustained: Double = 300
    static let cpuSustainedSeconds: Double = 60
    // 🔴 메모리 급증: memSpikeWindow초 사이 RSS가 memSpikeMB 이상 늘어남
    static let memSpikeMB: Double = 1024
    static let memSpikeWindow: Double = 60
    static let memSpikeHold: Double = 300            // 메모리 급증 경고 유지 시간 (초)
    // 🔴 메모리 과다
    static let memHugeMB: Double = 8192
    // 새로 뜬 프로세스는 이 시간 동안 급증 판정 안 함 (기동 직후 튐 무시)
    static let warmupSeconds: Double = 30

    static let ephemeralMin = 49152                  // macOS 임시 포트 시작. 이 이상은 서버 포트로 안 봄
    static let devPorts: Set<Int> = [3000, 3001, 4200, 5173, 8000, 8080, 8081, 8443, 9000, 9090]
    // 원래 여러 개 뜨는 데몬 → 중복으로 안 봄
    static let daemons: Set<String> = ["GradleDaemon", "KotlinCompileDaemon", "GradleWrapperMain",
                                       "GradleMain", "RemoteMavenServer36", "RemoteMavenServer",
                                       "GradleWorkerMain"]
    // 부모(IDE 빌드 프로세스)가 죽으면 남는 빌드 찌꺼기 → PPID 1이면 고아
    static let buildLeftovers: Set<String> = ["ExternalJavacProcess", "GradleWorkerMain",
                                              "org.jetbrains.jps.cmdline.Launcher",
                                              "org.jetbrains.jps.cmdline.BuildMain"]
}

// MARK: - 수집 (ps + lsof)

struct Proc {
    let pid: Int32
    let ppid: Int32
    let uid: UInt32
    let cpu: Double          // %CPU
    let memMB: Double        // RSS
    let etime: String        // ps 실행시간 표기 그대로 ([[dd-]hh:]mm:ss)
    let age: Double          // 실행시간 (초)
    let args: String
    let name: String         // 보여줄 이름 (Java면 main class 짧은 이름, 앱이면 앱 이름)
    let java: String?        // Java main class 또는 jar 이름 (Java 아니면 nil)
    var ports: [Int]         // LISTEN 중인 TCP 포트 (임시 포트 포함)
    var mine: Bool { uid == getuid() }
    var serverPorts: [Int] { ports.filter { $0 < Config.ephemeralMin } }
}

enum Collector {
    static func run(_ path: String, _ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return "" }
        let data = out.fileHandleForReading.readDataToEndOfFile()   // 먼저 읽어야 파이프가 안 막힘
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    /// 공백으로 앞의 n-1칸을 자르고 나머지는 한 덩어리로 (args에 공백이 있어서)
    static func fields(_ line: Substring, _ n: Int) -> [Substring] {
        var result: [Substring] = []
        var rest = line.drop(while: { $0 == " " })
        while result.count < n - 1, let sp = rest.firstIndex(of: " ") {
            result.append(rest[..<sp])
            rest = rest[sp...].drop(while: { $0 == " " })
        }
        if !rest.isEmpty { result.append(rest) }
        return result
    }

    /// "[[dd-]hh:]mm:ss" → 초
    static func seconds(_ etime: Substring) -> Double {
        var days = 0.0, clock = etime
        if let dash = etime.firstIndex(of: "-") {
            days = Double(etime[..<dash]) ?? 0
            clock = etime[etime.index(after: dash)...]
        }
        let parts = clock.split(separator: ":").compactMap { Double($0) }
        let hms = parts.reversed().enumerated().reduce(0.0) { $0 + $1.element * pow(60, Double($1.offset)) }
        return days * 86400 + hms
    }

    static let fqcn = try! NSRegularExpression(pattern: #"^[A-Za-z_][\w$]*(\.[A-Za-z_][\w$]*)+$"#)
    static let jar = try! NSRegularExpression(pattern: #"(?:^|\s)-jar\s+(\S+\.jar)"#)
    static let javaBin = try! NSRegularExpression(pattern: #"/java(\s|$)|^java(\s|$)"#)
    static let appBundle = try! NSRegularExpression(pattern: #"/([^/]+)\.app/Contents/MacOS/"#)

    static func matches(_ re: NSRegularExpression, _ s: String) -> NSTextCheckingResult? {
        re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s))
    }

    static func isFQCN(_ s: String) -> Bool { matches(fqcn, s) != nil }

    /// java 커맨드라인에서 jar 이름 또는 main class.
    /// 경로·클래스패스에 공백이 있어서(IntelliJ IDEA.app 등) 위치 대신 패턴으로 찾는다.
    static func javaLabel(_ args: String) -> String? {
        guard matches(javaBin, args) != nil else { return nil }
        if let m = matches(jar, args), let r = Range(m.range(at: 1), in: args) {
            return (String(args[r]) as NSString).lastPathComponent
        }
        for t in args.split(separator: " ").dropFirst() {
            let s = String(t)
            if isFQCN(s) && !s.hasSuffix(".jar") && !s.hasSuffix(".app") { return s }
        }
        return "java"
    }

    static func shortName(_ label: String) -> String {
        isFQCN(label) ? String(label.split(separator: ".").last ?? Substring(label)) : label
    }

    static func displayName(_ args: String, java: String?) -> String {
        if let j = java, j != "java" { return shortName(j) }
        if let m = matches(appBundle, args), let r = Range(m.range(at: 1), in: args) { return String(args[r]) }
        let first = args.split(separator: " ").first.map(String.init) ?? "?"
        return (first as NSString).lastPathComponent
    }

    static func collect() -> [Proc] {
        var procs: [Proc] = []
        let ps = run("/bin/ps", ["-Ao", "pid=,ppid=,uid=,pcpu=,rss=,etime=,args="])
        for line in ps.split(separator: "\n") {
            let f = fields(line, 7)
            guard f.count == 7, let pid = Int32(f[0]), let ppid = Int32(f[1]), let uid = UInt32(f[2]),
                  let cpu = Double(f[3]), let rss = Double(f[4]) else { continue }
            let args = String(f[6])
            let java = javaLabel(args)
            procs.append(Proc(pid: pid, ppid: ppid, uid: uid, cpu: cpu, memMB: rss / 1024,
                              etime: String(f[5]), age: seconds(f[5]), args: args,
                              name: displayName(args, java: java), java: java, ports: []))
        }
        var ports: [Int32: Set<Int>] = [:]
        let lsof = run("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN"])
        for line in lsof.split(separator: "\n").dropFirst() {
            let c = line.split(separator: " ")
            guard c.count >= 9, let pid = Int32(c[1]),
                  let colon = c[8].lastIndex(of: ":"), let port = Int(c[8][c[8].index(after: colon)...]) else { continue }
            ports[pid, default: []].insert(port)
        }
        for i in procs.indices { procs[i].ports = (ports[procs[i].pid] ?? []).sorted() }
        return procs
    }
}

// MARK: - 판정

enum Level: Int, Codable, Comparable {
    case ok = 0, orphan = 1, dupe = 2, spike = 3     // ⚪ 고아 < 🟡 중복 < 🔴 급증
    static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
}

struct Spike: Codable {
    enum Kind: String, Codable { case cpuSpike, cpuSustained, memSpike, memHuge }
    let pid: Int32
    let name: String
    let kind: Kind
    let cpu: Double
    let memMB: Double
    let detail: String       // 말풍선용 한 줄: "🔥 MyApi 312% · PID 51184"
    let since: Double        // 경고 시작 시각 (epoch)
}

struct GroupRow: Codable {
    let pid: Int32
    let ports: [Int]         // 서버 포트만
    let cpu: Double
    let memMB: Double
    let etime: String
}

struct Group: Codable {
    let label: String        // main class 전체 이름
    let name: String         // 짧은 이름
    let reason: String
    let procs: [GroupRow]
}

struct Report: Codable {
    let time: Double
    let level: Level
    let headline: String     // 지금 가장 중요한 문제 한 줄 (없으면 "다 괜찮아요")
    let spikes: [Spike]
    let dupes: [Group]
    let orphans: [Group]
    let samples: Int         // 지금까지 수집 횟수
}

final class Detector {
    private struct Sample { let t: Double; let cpu: Double; let mem: Double }
    private var history: [Int32: [Sample]] = [:]
    private var active: [String: Spike] = [:]         // "pid:kind" → 진행 중 경고
    private var memSpikeUntil: [Int32: Double] = [:]
    private(set) var sampleCount = 0
    private let myPid = getpid()

    func update(_ procs: [Proc], now: Double = Date().timeIntervalSince1970) -> Report {
        sampleCount += 1
        let alive = Set(procs.map(\.pid))
        history = history.filter { alive.contains($0.key) }
        memSpikeUntil = memSpikeUntil.filter { alive.contains($0.key) }
        active = active.filter { alive.contains($0.value.pid) }

        var spikes: [Spike] = []
        for p in procs where p.mine && p.pid != myPid {
            var h = history[p.pid, default: []]
            h.append(Sample(t: now, cpu: p.cpu, mem: p.memMB))
            h.removeAll { now - $0.t > Config.historySeconds }
            history[p.pid] = h
            for kind in judge(p, h, now) {
                let key = "\(p.pid):\(kind.rawValue)"
                let since = active[key]?.since ?? now
                let s = Spike(pid: p.pid, name: p.name, kind: kind, cpu: p.cpu, memMB: p.memMB,
                              detail: Self.detail(p, kind, h), since: since)
                active[key] = s
                spikes.append(s)
            }
            for kind in [Spike.Kind.cpuSpike, .cpuSustained, .memSpike, .memHuge]
            where !spikes.contains(where: { $0.pid == p.pid && $0.kind == kind }) {
                active["\(p.pid):\(kind.rawValue)"] = nil
            }
        }
        spikes.sort { ($0.kind == .cpuSpike || $0.kind == .cpuSustained ? $0.cpu : $0.memMB / 10) >
                      ($1.kind == .cpuSpike || $1.kind == .cpuSustained ? $1.cpu : $1.memMB / 10) }

        let (dupes, orphans) = Self.classify(procs)
        let level: Level = !spikes.isEmpty ? .spike : !dupes.isEmpty ? .dupe : !orphans.isEmpty ? .orphan : .ok
        let headline: String
        switch level {
        case .spike:  headline = spikes[0].detail
        case .dupe:   headline = "⚠️ \(dupes[0].name) ×\(dupes[0].procs.count) 중복 의심"
        case .orphan: headline = "🧹 정리할 거 \(orphans.reduce(0) { $0 + $1.procs.count })개"
        case .ok:     headline = "다 괜찮아요 🟢"
        }
        return Report(time: now, level: level, headline: headline, spikes: spikes,
                      dupes: dupes, orphans: orphans, samples: sampleCount)
    }

    /// 지금 이 프로세스에 걸리는 경고 종류들
    private func judge(_ p: Proc, _ h: [Sample], _ now: Double) -> [Spike.Kind] {
        var kinds: [Spike.Kind] = []
        let warm = p.age >= Config.warmupSeconds
        let wasActive = { (k: Spike.Kind) in self.active["\(p.pid):\(k.rawValue)"] != nil }

        // CPU 급증 (진행 중이면 cpuSpikeClear 아래로 내려갈 때까지 유지)
        if wasActive(.cpuSpike) {
            if p.cpu >= Config.cpuSpikeClear { kinds.append(.cpuSpike) }
        } else if warm, h.count > Config.cpuSpikeStreak + 2 {
            let recent = h.suffix(Config.cpuSpikeStreak)
            let before = h.dropLast(Config.cpuSpikeStreak).filter { now - $0.t <= 60 + Config.sampleInterval * Double(Config.cpuSpikeStreak) }
            if recent.allSatisfy({ $0.cpu >= Config.cpuSpikeNow }), before.count >= 3,
               before.map(\.cpu).reduce(0, +) / Double(before.count) < Config.cpuSpikeBaseline {
                kinds.append(.cpuSpike)
            }
        }
        // CPU 지속 과부하
        if let first = h.first, now - first.t >= Config.cpuSustainedSeconds,
           h.filter({ now - $0.t <= Config.cpuSustainedSeconds }).allSatisfy({ $0.cpu >= Config.cpuSustained }),
           !kinds.contains(.cpuSpike) {
            kinds.append(.cpuSustained)
        }
        // 메모리 급증 (memSpikeHold 동안 유지)
        if warm, let old = h.first(where: { now - $0.t <= Config.memSpikeWindow }),
           now - old.t >= Config.memSpikeWindow / 2, p.memMB - old.mem >= Config.memSpikeMB {
            memSpikeUntil[p.pid] = now + Config.memSpikeHold
        }
        if let until = memSpikeUntil[p.pid], now < until { kinds.append(.memSpike) }
        // 메모리 과다
        if p.memMB >= Config.memHugeMB && !kinds.contains(.memSpike) { kinds.append(.memHuge) }
        return kinds
    }

    private static func detail(_ p: Proc, _ kind: Spike.Kind, _ h: [Sample]) -> String {
        switch kind {
        case .cpuSpike, .cpuSustained:
            return "🔥 \(p.name) \(Int(p.cpu))% · PID \(p.pid)"
        case .memSpike:
            let grow = p.memMB - (h.first?.mem ?? p.memMB)
            return "🧠 \(p.name) +\(gb(max(grow, 0)))/\(Int(Config.memSpikeWindow / 60))분 · PID \(p.pid)"
        case .memHuge:
            return "🧠 \(p.name) \(gb(p.memMB)) · PID \(p.pid)"
        }
    }

    static func gb(_ mb: Double) -> String { mb >= 1024 ? String(format: "%.1fGB", mb / 1024) : "\(Int(mb))MB" }

    /// 🟡 중복 의심 / ⚪ 고아 판정 (Python 프로토타입 classify()와 같은 규칙)
    static func classify(_ procs: [Proc]) -> (dupes: [Group], orphans: [Group]) {
        func row(_ p: Proc) -> GroupRow {
            GroupRow(pid: p.pid, ports: p.serverPorts, cpu: p.cpu, memMB: p.memMB, etime: p.etime)
        }
        var orphanG: [String: [Proc]] = [:], appG: [String: [Proc]] = [:]
        for p in procs where p.mine {
            guard let jl = p.java, jl != "java" else { continue }
            let sn = Collector.shortName(jl)
            let leftover = Config.buildLeftovers.contains(jl) || Config.buildLeftovers.contains(sn)
            if leftover && p.ppid == 1 {
                orphanG[jl, default: []].append(p)
            } else if !leftover && !Config.daemons.contains(sn) {
                appG[jl, default: []].append(p)
            }
        }

        var dupes: [Group] = []
        for (label, ps) in appG where ps.count >= 2 {
            let withPort = ps.filter { !$0.serverPorts.isEmpty }
            let noPort = ps.filter { $0.serverPorts.isEmpty }
            let allPorts = withPort.flatMap(\.serverPorts)
            let reason: String
            if !noPort.isEmpty && !withPort.isEmpty {
                reason = "포트 없이 떠 있는 인스턴스 \(noPort.count)개 (기동 실패/좀비 의심)"
            } else if !noPort.isEmpty {
                reason = "같은 앱 \(ps.count)개, 서버 포트 없음"
            } else if allPorts.count != Set(allPorts).count {
                reason = "같은 포트를 여러 프로세스가 열고 있음"
            } else {
                continue   // 전부 다른 포트로 서비스 중 → 일부러 띄운 것
            }
            let rows = ps.sorted { ($0.serverPorts.isEmpty ? 1 : 0, $0.pid) < ($1.serverPorts.isEmpty ? 1 : 0, $1.pid) }
            dupes.append(Group(label: label, name: Collector.shortName(label), reason: reason, procs: rows.map(row)))
        }
        dupes.sort { $0.procs.count > $1.procs.count }

        let orphans = orphanG.sorted { $0.value.count > $1.value.count }.map { label, ps in
            Group(label: label, name: Collector.shortName(label),
                  reason: "부모(IDE 빌드 프로세스)가 종료돼 남은 고아 (PPID 1)",
                  procs: ps.sorted { $0.pid < $1.pid }.map(row))
        }
        return (dupes, orphans)
    }
}

// MARK: - 실행

func dumpMode(samples: Int) {
    let detector = Detector()
    var report: Report!
    for i in 0..<max(samples, 1) {
        if i > 0 { Thread.sleep(forTimeInterval: Config.sampleInterval) }
        report = detector.update(Collector.collect())
        if samples > 1 {
            FileHandle.standardError.write("[\(i + 1)/\(samples)] \(report.headline)\n".data(using: .utf8)!)
        }
    }
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    print(String(decoding: try! enc.encode(report), as: UTF8.self))
}

/// 수집한 프로세스 목록 (Python 프로토타입과 비교용)
func procsMode() {
    struct Row: Encodable { let pid: Int32; let ppid: Int32; let name: String; let java: String?; let ports: [Int] }
    let rows = Collector.collect().filter(\.mine).map { Row(pid: $0.pid, ppid: $0.ppid, name: $0.name, java: $0.java, ports: $0.ports) }
    let enc = JSONEncoder()
    enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    print(String(decoding: try! enc.encode(rows), as: UTF8.self))
}

/// 판정 규칙 자체 테스트 (가짜 프로세스 + 가짜 시간)
func selfTest() -> Bool {
    var failed = 0
    func check(_ name: String, _ ok: Bool) {
        print("\(ok ? "PASS" : "FAIL")  \(name)")
        if !ok { failed += 1 }
    }
    let me = getuid()
    func P(_ pid: Int32, _ java: String?, ppid: Int32 = 500, cpu: Double = 1, mem: Double = 100,
           age: Double = 3600, ports: [Int] = [], name: String? = nil) -> Proc {
        Proc(pid: pid, ppid: ppid, uid: me, cpu: cpu, memMB: mem, etime: "1:00:00", age: age, args: "",
             name: name ?? java.map(Collector.shortName) ?? "proc\(pid)", java: java, ports: ports)
    }

    // 이름 파싱
    check("javaLabel: 공백 경로 + main class",
          Collector.javaLabel("/Users/a/IntelliJ IDEA.app/Contents/jbr/bin/java -cp /x/IntelliJ IDEA.app/lib/a.jar:/b com.foo.MyApplication --x") == "com.foo.MyApplication")
    check("javaLabel: -jar", Collector.javaLabel("/usr/bin/java -Xmx1g -jar /opt/app/api-1.0.jar --port 1") == "api-1.0.jar")
    check("javaLabel: java 아님", Collector.javaLabel("/usr/local/bin/node server.js") == nil)
    check("displayName: .app", Collector.displayName("/Applications/Foo Bar.app/Contents/MacOS/foo --a", java: nil) == "Foo Bar")
    check("seconds: 01-02:03:04", Collector.seconds("01-02:03:04") == 86400 + 7384)

    // 중복 / 고아
    let gd = "org.gradle.launcher.daemon.bootstrap.GradleDaemon", jc = "org.jetbrains.jps.javac.ExternalJavacProcess"
    let (dupes, orphans) = Detector.classify([
        P(1, "a.Order", ports: [8080, 55000]), P(2, "a.Order"),            // 8080 + 포트 없음 → 중복
        P(3, "a.Display", ports: [7001]), P(4, "a.Display", ports: [7002]),  // 다른 포트 → 제외
        P(5, gd, ppid: 1, ports: [50666]), P(6, gd, ppid: 1, ports: [50693]), // 데몬 → 제외
        P(7, jc, ppid: 1), P(8, jc, ppid: 1), P(9, jc, ppid: 400),          // 고아 2개, 부모 살아있는 건 무시
        P(10, "a.Batch"), P(11, "a.Batch"),                                // 둘 다 포트 없음 → 중복
    ])
    check("중복: Order(8080+포트없음), Batch", Set(dupes.map(\.name)) == ["Order", "Batch"])
    check("중복: 포트 있는 쪽이 먼저", dupes.first { $0.name == "Order" }?.procs.map(\.pid) == [1, 2])
    check("중복: 임시 포트 55000 제외", dupes.first { $0.name == "Order" }?.procs.first?.ports == [8080])
    check("고아: ExternalJavacProcess 2개", orphans.count == 1 && orphans[0].procs.map(\.pid) == [7, 8])

    // CPU 급증: 1분 동안 10% → 3번 연속 200%
    let d = Detector()
    var t = 1_000_000.0, r: Report!
    for _ in 0..<20 { r = d.update([P(100, nil, cpu: 10, name: "busy")], now: t); t += 3 }
    check("평소엔 경고 없음", r.level == .ok)
    for _ in 0..<2 { r = d.update([P(100, nil, cpu: 200, name: "busy")], now: t); t += 3 }
    check("2번 높을 땐 아직 아님", r.spikes.isEmpty)
    r = d.update([P(100, nil, cpu: 200, name: "busy")], now: t); t += 3
    check("3번 연속 200% → CPU 급증", r.level == .spike && r.spikes.first?.kind == .cpuSpike)
    check("말풍선 문구", r.headline == "🔥 busy 200% · PID 100")
    for _ in 0..<30 { r = d.update([P(100, nil, cpu: 180, name: "busy")], now: t); t += 3 }
    check("계속 180%면 경고 유지", r.spikes.first?.kind == .cpuSpike)
    r = d.update([P(100, nil, cpu: 20, name: "busy")], now: t); t += 3
    check("내려가면 해제", r.level == .ok)

    // 원래 바쁜 프로세스(평소 200%)는 급증 아님, 400%가 1분 넘게 지속되면 과부하
    let d2 = Detector()
    for _ in 0..<20 { r = d2.update([P(200, nil, cpu: 200, name: "ide")], now: t); t += 3 }
    check("원래 200%면 경고 없음", r.level == .ok)
    for _ in 0..<22 { r = d2.update([P(200, nil, cpu: 400, name: "ide")], now: t); t += 3 }
    check("400% 1분 지속 → 과부하", r.spikes.first?.kind == .cpuSustained)

    // 메모리: 1분 사이 +1.5GB → 급증, 원래 9GB → 과다
    let d3 = Detector()
    for i in 0..<21 { r = d3.update([P(300, nil, mem: 500 + Double(i) * 75, name: "leak")], now: t); t += 3 }
    check("1분에 +1.5GB → 메모리 급증", r.spikes.first?.kind == .memSpike)
    r = Detector().update([P(301, nil, mem: 9000, name: "big")], now: t)
    check("9GB → 메모리 과다", r.spikes.first?.kind == .memHuge)
    let d4 = Detector()
    for i in 0..<21 { r = d4.update([P(302, nil, mem: 200 + Double(i) * 100, age: 10, name: "boot")], now: t); t += 3 }
    check("막 뜬 프로세스는 메모리 급증 판정 안 함", r.spikes.isEmpty)

    print(failed == 0 ? "\n전부 통과" : "\n실패 \(failed)개")
    return failed == 0
}

let argv = CommandLine.arguments
if argv.contains("--procs") { procsMode(); exit(0) }
if argv.contains("--selftest") { exit(selfTest() ? 0 : 1) }
if argv.contains("--dump") {
    let n = argv.firstIndex(of: "--samples").flatMap { argv.indices.contains($0 + 1) ? Int(argv[$0 + 1]) : nil } ?? 1
    dumpMode(samples: n)
    exit(0)
}

print("데브몬 펫 화면은 아직 준비 중이에요 (M2). 지금은 `--dump`만 쓸 수 있어요.")
