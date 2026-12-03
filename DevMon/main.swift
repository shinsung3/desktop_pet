import AppKit
import UserNotifications

// 데브몬: 개발 PC 프로세스 감시 펫
// CPU·메모리를 갑자기 많이 먹는 프로세스를 찾아 PID를 알려주고 kill -9 할 수 있게 해 줌.
// 평소엔 화면 아래를 돌아다니다가 문제가 생기면 점프하면서 경고등을 켬.
// 기획: docs/devmon-pet-plan.md
//
//
//   DevMon                        펫 실행
//   DevMon --dump                 지금 상태를 JSON으로 출력
//   DevMon --dump --samples 20    3초 간격으로 20번 수집한 뒤 출력 (급증 판정 확인용)
//   DevMon --selftest             판정 규칙 자체 테스트
//   DevMon --render out.png       상태별 모습 미리보기 PNG
//   DevMon --render-panel out.png 상태 패널 미리보기 PNG (가짜 데이터)

// MARK: - 설정값

enum Config {
    static let sampleInterval: TimeInterval = 3      // 수집 주기 (초)
    static let historySeconds: Double = 120          // 프로세스별로 기억하는 기간
    static let portInterval: Double = 6              // LISTEN 포트 확인 주기

    // 🔴 CPU 급증: 최근 cpuSpikeStreak번(약 9초) 연속 cpuSpikeNow% 이상 + 그 전 1분 평균이 cpuSpikeBaseline% 미만
    //    (코어 1개를 꽉 쓰는 무한루프도 잡히게 95%)
    static let cpuSpikeNow: Double = 95              // %CPU (100 = 코어 1개)
    static let cpuSpikeBaseline: Double = 40
    static let cpuSpikeStreak = 3
    static let cpuSpikeClear: Double = 60            // 이 아래로 내려가면 경고 해제
    // 🔴 CPU 계속 높음: cpuSustained% 이상이 1분, 또는 코어 1개(cpuPinned%) 이상이 5분 넘게 이어짐
    static let cpuSustained: Double = 300
    static let cpuSustainedSeconds: Double = 60
    static let cpuPinned: Double = 95
    static let cpuPinnedSeconds: Double = 300
    // 빌드 도구는 원래 순간적으로 CPU를 많이 씀 → 급증은 안 보고, 10분 넘게 계속 높을 때만 경고
    static let buildSustainedSeconds: Double = 600
    static let buildTools: Set<String> = ["javac", "kotlinc", "swift-frontend", "swiftc", "clang", "ld", "rustc",
                                          "cargo", "tsc", "esbuild", "Launcher", "BuildMain"]
    // 🔴 메모리 급증: memSpikeWindow초 사이 RSS가 memSpikeMB 이상 늘어남
    static let memSpikeMB: Double = 1024
    static let memSpikeWindow: Double = 60
    static let memSpikeHold: Double = 300            // 메모리 급증 경고 유지 시간 (초)
    // 🔴 메모리 과다: IDE는 평소에도 8GB 넘게 쓰기도 해서 폭주 수준만 잡음
    static let memHugeMB: Double = 16384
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
    let age: Double          // 실행시간 (초)
    var etime: String { Collector.etimeString(age) }   // [[dd-]hh:]mm:ss (보여줄 때만 계산)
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

    static let native = NativeCollector()
    static func collect() -> [Proc] { native.collect() }

    static func etimeString(_ secs: Double) -> String {
        let t = Int(secs), d = t / 86400, h = t % 86400 / 3600, m = t % 3600 / 60, sec = t % 60
        if d > 0 { return String(format: "%02d-%02d:%02d:%02d", d, h, m, sec) }
        if h > 0 { return String(format: "%02d:%02d:%02d", h, m, sec) }
        return String(format: "%02d:%02d", m, sec)
    }
}

/// ps 대신 libproc으로 직접 읽음 (CPU 절약)
/// - 내 프로세스만: proc_pidinfo(TASKALLINFO)로 PPID·시작시각·CPU 시간·RSS
/// - 커맨드라인은 처음 본 프로세스만 sysctl(KERN_PROCARGS2)로 읽고 캐시
/// - CPU%는 직전 수집과의 CPU 시간 차이 / 지난 시간 (ps의 감쇠 평균보다 급증에 빠름)
/// - 포트(lsof)는 비싸서 Config.portInterval마다만
final class NativeCollector {
    private struct Known { let start: UInt64; let args: String; let java: String?; let name: String }
    private var known: [Int32: Known] = [:]
    private var lastCPU: [Int32: (cpuNs: Double, at: Double)] = [:]
    private var ports: [Int32: [Int]] = [:]
    private var lastPorts: Double = 0
    private let ticksToNs: Double = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return Double(tb.numer) / Double(tb.denom)
    }()
    private let argMax: Int = {
        var mib = [CTL_KERN, KERN_ARGMAX], v: Int32 = 0, size = MemoryLayout<Int32>.size
        return sysctl(&mib, 2, &v, &size, nil, 0) == 0 ? Int(v) : 262_144
    }()
    private let me = getuid()

    func collect(now: Double = Date().timeIntervalSince1970) -> [Proc] {
        let n = proc_listallpids(nil, 0)
        guard n > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(n) + 64)
        let got = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        let size = Int32(MemoryLayout<proc_taskallinfo>.size)

        var procs: [Proc] = []
        var alive = Set<Int32>()
        for pid in pids.prefix(Int(max(got, 0))) where pid > 0 {
            var info = proc_taskallinfo()
            guard proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &info, size) == size,
                  info.pbsd.pbi_uid == me else { continue }
            alive.insert(pid)
            let start = info.pbsd.pbi_start_tvsec
            let k: Known
            if let c = known[pid], c.start == start { k = c } else {
                let args = Self.args(pid, argMax) ?? Self.name(pid)
                let java = Collector.javaLabel(args)
                k = Known(start: start, args: args, java: java, name: Collector.displayName(args, java: java))
                known[pid] = k
            }
            let cpuNs = Double(info.ptinfo.pti_total_user + info.ptinfo.pti_total_system) * ticksToNs
            var cpu = 0.0
            if let last = lastCPU[pid], now > last.at {
                cpu = max(0, (cpuNs - last.cpuNs) / ((now - last.at) * 1e9) * 100)
            }
            lastCPU[pid] = (cpuNs, now)
            let age = max(0, now - Double(start))
            procs.append(Proc(pid: pid, ppid: Int32(info.pbsd.pbi_ppid), uid: info.pbsd.pbi_uid,
                              cpu: (cpu * 10).rounded() / 10, memMB: Self.footprintMB(pid) ?? Double(info.ptinfo.pti_resident_size) / 1_048_576,
                              age: age, args: k.args, name: k.name, java: k.java,
                              ports: ports[pid] ?? []))
        }
        // 사라진 프로세스만 지움 (filter로 사전 전체를 새로 만들면 긴 커맨드라인을 매번 복사함)
        for pid in known.keys where !alive.contains(pid) { known.removeValue(forKey: pid) }
        for pid in lastCPU.keys where !alive.contains(pid) { lastCPU.removeValue(forKey: pid) }
        if now - lastPorts >= Config.portInterval || lastPorts == 0 {
            ports = Self.listenPorts(procs.map(\.pid))
            lastPorts = now
        }
        for i in procs.indices { procs[i].ports = ports[procs[i].pid] ?? [] }
        return procs
    }

    /// 실제 메모리 사용량 (활성 상태 보기의 '메모리'). RSS는 압축·스왑된 페이지가 돌아올 때 튀어서 급증 오탐이 남.
    static func footprintMB(_ pid: Int32) -> Double? {
        var ri = rusage_info_v2()
        let ok = withUnsafeMutablePointer(to: &ri) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
        }
        return ok == 0 ? Double(ri.ri_phys_footprint) / 1_048_576 : nil
    }

    /// 실행 인자 (argv를 공백으로 이어 붙임)
    static func args(_ pid: Int32, _ argMax: Int) -> String? {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var buf = [UInt8](repeating: 0, count: argMax)
        var size = argMax
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        let argc = buf.withUnsafeBytes { $0.load(as: Int32.self) }
        var i = MemoryLayout<Int32>.size
        while i < size && buf[i] != 0 { i += 1 }        // 실행 파일 경로
        while i < size && buf[i] == 0 { i += 1 }        // 패딩
        var parts: [String] = []
        while parts.count < argc && i < size {
            let s = i
            while i < size && buf[i] != 0 { i += 1 }
            parts.append(String(decoding: buf[s..<i], as: UTF8.self))
            i += 1
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    static func name(_ pid: Int32) -> String {
        var b = [CChar](repeating: 0, count: 256)
        proc_name(pid, &b, UInt32(b.count))
        return String(cString: b)
    }

    /// LISTEN 중인 TCP 포트 (lsof 대신 libproc: 내 프로세스의 소켓만 훑음)
    static func listenPorts(_ pids: [Int32]) -> [Int32: [Int]] {
        var result: [Int32: [Int]] = [:]
        let fdSize = MemoryLayout<proc_fdinfo>.stride
        let sockSize = Int32(MemoryLayout<socket_fdinfo>.size)
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: 256)
        for pid in pids {
            var bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard bytes > 0 else { continue }
            if Int(bytes) / fdSize > fds.count { fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / fdSize + 64) }
            bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * fdSize))
            guard bytes > 0 else { continue }
            var set = Set<Int>()
            for fd in fds.prefix(Int(bytes) / fdSize) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
                var si = socket_fdinfo()
                guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &si, sockSize) == sockSize,
                      si.psi.soi_kind == Int32(SOCKINFO_TCP) else { continue }
                let tcp = si.psi.soi_proto.pri_tcp
                guard tcp.tcpsi_state == Int32(TSI_S_LISTEN) else { continue }
                let port = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport)))
                if port > 0 { set.insert(port) }
            }
            if !set.isEmpty { result[pid] = set.sorted() }
        }
        return result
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
    private var memSpikeGrow: [Int32: Double] = [:]    // 감지했을 때 늘어난 양 (MB)
    private var hotSince: [Int32: Double] = [:]       // cpuPinned% 이상이 시작된 시각
    private var veryHotSince: [Int32: Double] = [:]   // cpuSustained% 이상이 시작된 시각
    private(set) var sampleCount = 0
    private let myPid = getpid()

    func update(_ procs: [Proc], now: Double = Date().timeIntervalSince1970) -> Report {
        sampleCount += 1
        let alive = Set(procs.map(\.pid))
        for pid in history.keys where !alive.contains(pid) { history.removeValue(forKey: pid) }
        for pid in memSpikeUntil.keys where !alive.contains(pid) { memSpikeUntil.removeValue(forKey: pid); memSpikeGrow.removeValue(forKey: pid) }
        for pid in hotSince.keys where !alive.contains(pid) { hotSince.removeValue(forKey: pid) }
        for pid in veryHotSince.keys where !alive.contains(pid) { veryHotSince.removeValue(forKey: pid) }
        for (k, v) in active where !alive.contains(v.pid) { active.removeValue(forKey: k) }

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
                              detail: Self.detail(p, kind, h, grown: memSpikeGrow[p.pid]), since: since)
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

        let build = Self.isBuildTool(p)
        // CPU 급증 (진행 중이면 cpuSpikeClear 아래로 내려갈 때까지 유지)
        if wasActive(.cpuSpike) {
            if p.cpu >= Config.cpuSpikeClear { kinds.append(.cpuSpike) }
        } else if warm, !build, h.count > Config.cpuSpikeStreak + 2 {
            let recent = h.suffix(Config.cpuSpikeStreak)
            let before = h.dropLast(Config.cpuSpikeStreak).filter { now - $0.t <= 60 + Config.sampleInterval * Double(Config.cpuSpikeStreak) }
            if recent.allSatisfy({ $0.cpu >= Config.cpuSpikeNow }), before.count >= 3,
               before.map(\.cpu).reduce(0, +) / Double(before.count) < Config.cpuSpikeBaseline {
                kinds.append(.cpuSpike)
            }
        }
        // CPU 계속 높음 (잠깐 살짝 내려가는 건 봐줌: 70~80% 아래로 내려가야 시간 초기화)
        let hot = Self.since(&hotSince, p.pid, now, on: p.cpu >= Config.cpuPinned, off: p.cpu < Config.cpuPinned * 0.7)
        let veryHot = Self.since(&veryHotSince, p.pid, now, on: p.cpu >= Config.cpuSustained, off: p.cpu < Config.cpuSustained * 0.8)
        let needVery = build ? Config.buildSustainedSeconds : Config.cpuSustainedSeconds
        let needHot = build ? Config.buildSustainedSeconds : Config.cpuPinnedSeconds
        if !kinds.contains(.cpuSpike),
           veryHot.map({ now - $0 >= needVery }) == true || hot.map({ now - $0 >= needHot }) == true {
            kinds.append(.cpuSustained)
        }
        // 메모리 급증 (memSpikeHold 동안 유지)
        if warm, let old = h.first(where: { now - $0.t <= Config.memSpikeWindow }),
           now - old.t >= Config.memSpikeWindow / 2, p.memMB - old.mem >= Config.memSpikeMB {
            memSpikeUntil[p.pid] = now + Config.memSpikeHold
            memSpikeGrow[p.pid] = max(memSpikeGrow[p.pid] ?? 0, p.memMB - old.mem)
        }
        if let until = memSpikeUntil[p.pid], now < until { kinds.append(.memSpike) }
        // 메모리 과다
        if p.memMB >= Config.memHugeMB && !kinds.contains(.memSpike) { kinds.append(.memHuge) }
        return kinds
    }

    /// on이면 시작 시각 기록(이미 있으면 유지), off면 지움. 사이 구간은 그대로.
    private static func since(_ d: inout [Int32: Double], _ pid: Int32, _ now: Double, on: Bool, off: Bool) -> Double? {
        if on { if d[pid] == nil { d[pid] = now } } else if off { d[pid] = nil }
        return d[pid]
    }

    static func isBuildTool(_ p: Proc) -> Bool {
        if let j = p.java {
            let sn = Collector.shortName(j)
            return Config.daemons.contains(sn) || Config.buildLeftovers.contains(j) || Config.buildLeftovers.contains(sn)
                || Config.buildTools.contains(sn)
        }
        return Config.buildTools.contains(p.name)
    }

    private static func detail(_ p: Proc, _ kind: Spike.Kind, _ h: [Sample], grown: Double? = nil) -> String {
        switch kind {
        case .cpuSpike, .cpuSustained:
            return "🔥 \(p.name) \(Int(p.cpu))% · PID \(p.pid)"
        case .memSpike:
            let grow = grown ?? (p.memMB - (h.first?.mem ?? p.memMB))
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

// MARK: - 펫 설정값

enum PetConfig {
    static let px: CGFloat = 2                                // 픽셀 1칸 = 화면 2pt
    static let windowSize = CGSize(width: 240, height: 200)   // 펫 창 크기 (말풍선 공간 포함)
    static let walkSpeed: ClosedRange<CGFloat> = 34...56      // 걷는 속도 (pt/s)
    static let walkBand: CGFloat = 70                         // 화면 맨 아래에서 이 높이 안에서만 걸어다님
    static let maxThrow: CGFloat = 2000
    static let fps: Double = 30
    static let bubbleDuration: CGFloat = 4.5
    static let bubbleRepeat: CGFloat = 30                     // 경고가 계속되면 이 간격(초)으로 말풍선 다시
    static let hopHeight: CGFloat = 18                        // 클릭 폴짝
    static let hopTime: CGFloat = 0.45
    static let alarmHopHeight: CGFloat = 16                   // 🔴 경고 점프
    static let alarmHopTime: CGFloat = 0.38
    static let alarmHopGap: CGFloat = 0.08
    static let muteMinutes: Double = 30
}

enum PetState { case walk, idle, sit, sleep, glide, dragged, alarm, worry }

struct SpriteKey: Hashable {
    let pose: Sprites.Pose
    let level: Level
    let relief: Bool
    let lampOn: Bool
}

// MARK: - 픽셀 스프라이트 (모니터 머리 몬스터)

enum Sprites {
    static let cols = 24, rows = 27
    static let ground = rows - 1
    static var width: CGFloat { CGFloat(cols) * PetConfig.px }
    static var height: CGFloat { CGFloat(rows) * PetConfig.px }

    // 모니터 (머리): 테두리 F, 화면 S/s(줄무늬), 얼굴 E, 전원 램프 p
    static let monL = 2, monW = 20, monTop = 4, monH = 13     // 테두리 포함
    static let scrL = 3, scrW = 18, scrTop = 5, scrH = 9      // 화면 안쪽

    enum Face: Hashable { case happy, panic, worry, meh, relief, sleep }
    enum Legs: Hashable { case walk(Int), stand, sit, dangle(Int), tuck }
    enum Arms: Hashable { case swing(Int), down, up, wave(Int) }

    struct Pose: Hashable {
        var face: Face = .happy
        var blink = false
        var legs: Legs = .stand
        var arms: Arms = .down
        var dir = 1
    }

    // 눈 3x3, 입 4x2  (X = 얼굴 픽셀)
    static func eyes(_ f: Face, blink: Bool) -> ([String], [String]) {
        if blink && f != .panic { return (["...", "...", "XXX"], ["...", "...", "XXX"]) }
        switch f {
        case .happy, .relief: return ([".X.", "X.X", "..."], [".X.", "X.X", "..."])     // ^ ^
        case .panic:          return (["X..", ".XX", "X.."], ["..X", "XX.", "..X"])     // > <
        case .worry:          return (["XXX", "X.X", "XXX"], ["XXX", "X.X", "XXX"])     // o o
        case .meh:            return (["...", "XXX", "..."], ["...", "XXX", "..."])     // - -
        case .sleep:          return (["...", "...", "XXX"], ["...", "...", "XXX"])
        }
    }
    static func mouth(_ f: Face) -> [String] {
        switch f {
        case .happy:  return ["X..X", ".XX."]
        case .panic:  return [".X.X", "X.X."]
        case .worry:  return [".XX.", ".XX."]
        case .meh:    return ["....", "XXXX"]
        case .relief: return ["XXXX", ".XX."]
        case .sleep:  return ["....", ".XX."]
        }
    }

    private static var cache: [Pose: [[Character]]] = [:]

    static func frame(_ p: Pose) -> [[Character]] {
        if let g = cache[p] { return g }
        var g = Array(repeating: Array(repeating: Character("."), count: cols), count: rows)
        let d = p.dir

        // 몸 전체 높이 (걸을 때 들썩, 앉으면 내려앉음)
        var dy = 0
        if case .walk(let f) = p.legs, f % 2 == 1 { dy = 1 }
        if case .sit = p.legs { dy = 3 }

        func put(_ r: Int, _ c: Int, _ ch: Character) {
            if r >= 0 && r < rows && c >= 0 && c < cols { g[r][c] = ch }
        }

        // 경고등 + 안테나
        for r in 0...1 { for c in 10...13 { put(r + dy, c, "A") } }
        for r in 2...3 { put(r + dy, 11, "k"); put(r + dy, 12, "k") }

        // 모니터
        for r in 0..<monH {
            for c in 0..<monW { put(monTop + r + dy, monL + c, r == 0 ? "f" : "F") }
        }
        for r in 0..<scrH {
            for c in 0..<scrW { put(scrTop + r + dy, scrL + c, r % 2 == 1 ? "s" : "S") }
        }
        put(monTop + monH - 2 + dy, monL + monW - 3, "p")     // 전원 램프

        // 얼굴 (보는 쪽으로 1칸 치우침)
        let fx = scrL + (d > 0 ? 2 : 1)
        let (le, re) = eyes(p.face, blink: p.blink)
        for (r, line) in le.enumerated() { for (c, ch) in line.enumerated() where ch == "X" { put(scrTop + 2 + r + dy, fx + 2 + c, "E") } }
        for (r, line) in re.enumerated() { for (c, ch) in line.enumerated() where ch == "X" { put(scrTop + 2 + r + dy, fx + 10 + c, "E") } }
        for (r, line) in mouth(p.face).enumerated() { for (c, ch) in line.enumerated() where ch == "X" { put(scrTop + 6 + r + dy, fx + 6 + c, "E") } }

        // 목 + 몸통 (키보드)
        let neck = monTop + monH + dy
        for c in 10...13 { put(neck, c, "F") }
        let bodyTop = neck + 1
        for r in 0..<4 { for c in 6...17 { put(bodyTop + r, c, "B") } }
        for c in stride(from: 7, through: 16, by: 2) { put(bodyTop + 1, c, "b") }
        for c in stride(from: 8, through: 15, by: 2) { put(bodyTop + 2, c, "b") }

        // 다리
        let hipRow = bodyTop + 4
        let hips = [9, 14]
        func leg(_ hip: Int, dx: Int, lift: Int, length: Int? = nil) {
            let end = length.map { hipRow + $0 } ?? (ground - lift)
            guard end >= hipRow else { return }
            let n = max(1, end - hipRow)
            var x = hip
            for r in hipRow...end {
                x = hip + Int((Double(dx) * Double(r - hipRow) / Double(n)).rounded())
                put(r, x, "l")
            }
            put(end, x + d, "l")
        }
        switch p.legs {
        case .walk(let f):
            let pose: [(Int, Int, Int, Int)] = [(-1, 0, 1, 0), (0, 1, 0, 0), (1, 0, -1, 0), (0, 0, 0, 1)]
            let (dx0, l0, dx1, l1) = pose[f % 4]
            leg(hips[0], dx: dx0 * d, lift: l0); leg(hips[1], dx: dx1 * d, lift: l1)
        case .stand:
            leg(hips[0], dx: 0, lift: 0); leg(hips[1], dx: 0, lift: 0)
        case .sit:
            for h in hips { put(ground, h, "l"); put(ground, h + d, "l"); put(ground, h + 2 * d, "l") }
        case .dangle(let f):
            let k = f % 2 == 0 ? 1 : -1
            leg(hips[0], dx: k, lift: 0, length: 3); leg(hips[1], dx: -k, lift: 0, length: 3)
        case .tuck:
            leg(hips[0], dx: -1, lift: 0, length: 1); leg(hips[1], dx: 1, lift: 0, length: 1)
        }

        // 팔
        let armRow = bodyTop + 1
        func arm(_ side: Int, up: Bool) {
            let base = side < 0 ? 5 : 18
            put(armRow, base, "l")
            put(armRow + (up ? -1 : 1), base + side, "l")
            if up { put(armRow - 2, base + side, "l") }
        }
        switch p.arms {
        case .down: arm(-1, up: false); arm(1, up: false)
        case .up: arm(-1, up: true); arm(1, up: true)
        case .swing(let f), .wave(let f):
            let flip = f % 2 == 0
            arm(-1, up: flip); arm(1, up: !flip)
        }

        // 외곽선 (팔다리·안테나 같은 가는 선은 제외)
        let src = g
        for r in 0..<rows {
            for c in 0..<cols where src[r][c] == "." {
                let nb = [(r - 1, c), (r + 1, c), (r, c - 1), (r, c + 1)]
                if nb.contains(where: { $0.0 >= 0 && $0.0 < rows && $0.1 >= 0 && $0.1 < cols && !".lk".contains(src[$0.0][$0.1]) }) {
                    g[r][c] = "K"
                }
            }
        }
        cache[p] = g
        return g
    }

    /// 화면 색 (레벨별)
    static func screen(_ level: Level, relief: Bool) -> (NSColor, NSColor) {
        if relief { return (hex(0xA6F0B4), hex(0x8FE0A0)) }
        switch level {
        case .ok:     return (hex(0x8FE3A0), hex(0x7AD08C))
        case .spike:  return (hex(0xFF7070), hex(0xF05858))
        case .dupe:   return (hex(0xFFD86B), hex(0xF0C850))
        case .orphan: return (hex(0xC3CBD6), hex(0xB2BAC6))
        }
    }

    static func lampColor(_ level: Level, relief: Bool) -> NSColor {
        if relief { return hex(0x4CFF7A) }
        switch level {
        case .spike:  return hex(0xFF2E2E)
        case .dupe:   return hex(0xFFC21A)
        default:      return hex(0x4CFF7A)
        }
    }

    static let lampOff = hex(0x5A5F6A)

    static func color(_ ch: Character, level: Level, relief: Bool, lampOn: Bool) -> NSColor? {
        switch ch {
        case "K", "k": return hex(0x22252B)
        case "F": return hex(0x3A3F4B)
        case "f": return hex(0x565C6B)
        case "S": return screen(level, relief: relief).0
        case "s": return screen(level, relief: relief).1
        case "E": return hex(0x1B1F24)
        case "p": return lampColor(level, relief: relief)
        case "A": return lampOn ? lampColor(level, relief: relief) : lampOff
        case "B": return hex(0x4A5262)
        case "b": return hex(0xC9D1DC)
        case "l": return hex(0x1B1B1B)
        default: return nil
        }
    }

    private static var images: [SpriteKey: CGImage] = [:]
    /// 화면과 같은 색 공간으로 만들어야 Core Animation이 이미지를 바꿀 때마다 색 변환을 안 함 (CPU 절약)
    static let displaySpace: CGColorSpace = NSScreen.main?.colorSpace?.cgColorSpace ?? CGColorSpaceCreateDeviceRGB()

    /// 한 프레임을 이미지로 (화면 2배 해상도)
    static func image(_ key: SpriteKey) -> CGImage {
        if let img = images[key] { return img }
        let g = frame(key.pose)
        let scale = 2, px = Int(PetConfig.px) * scale
        let ctx = CGContext(data: nil, width: cols * px, height: rows * px, bitsPerComponent: 8, bytesPerRow: 0,
                            space: Sprites.displaySpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for r in 0..<rows {
            for c in 0..<cols {
                guard let col = color(g[r][c], level: key.level, relief: key.relief, lampOn: key.lampOn) else { continue }
                ctx.setFillColor(col.cgColor)
                ctx.fill(CGRect(x: c * px, y: (rows - 1 - r) * px, width: px, height: px))
            }
        }
        let img = ctx.makeImage()!
        if images.count > 400 { images.removeAll() }
        images[key] = img
        return img
    }

    private static var particleImages: [String: CGImage] = [:]

    static func particleImage(_ sprite: [String], _ color: NSColor) -> CGImage {
        let key = sprite.joined(separator: "/") + color.description
        if let img = particleImages[key] { return img }
        let px = 4, w = sprite[0].count, h = sprite.count
        let ctx = CGContext(data: nil, width: w * px, height: h * px, bitsPerComponent: 8, bytesPerRow: 0,
                            space: Sprites.displaySpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(color.cgColor)
        for (r, line) in sprite.enumerated() {
            for (c, ch) in line.enumerated() where ch == "X" { ctx.fill(CGRect(x: c * px, y: (h - 1 - r) * px, width: px, height: px)) }
        }
        let img = ctx.makeImage()!
        particleImages[key] = img
        return img
    }

    // 파티클
    static let heart = ["XX.XX", "XXXXX", "XXXXX", ".XXX.", "..X.."]
    static let zzz = ["XXXX", "..X.", ".X..", "XXXX"]
    static let sparkle = ["..X..", "..X..", "XXXXX", "..X..", "..X.."]
    static let sweat = [".X.", "XXX", "XXX", ".X."]
    static let question = [".XX.", "X..X", "..X.", ".X..", "....", ".X.."]
}

func hex(_ v: Int) -> NSColor {
    NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
            blue: CGFloat(v & 0xFF) / 255, alpha: 1)
}

// MARK: - 말풍선 (한 번만 이미지로 그려서 재사용)

struct BubbleArt { let image: CGImage; let size: CGSize }

/// 한글이 들어 있는 고정 글꼴을 써서 시스템 대체 글꼴을 찾지 않게 함
func makeBubble(small: String, big: String, line: NSColor, bigColor: NSColor, maxWidth: CGFloat) -> BubbleArt? {
    let smallFont = NSFont(name: "AppleSDGothicNeo-Bold", size: 10.5) ?? .boldSystemFont(ofSize: 10.5)
    let bigFont = NSFont(name: "AppleSDGothicNeo-ExtraBold", size: 16) ?? .boldSystemFont(ofSize: 16)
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
        ctx.fill(CGRect(x: r.minX + 3, y: r.minY, width: r.width - 6, height: r.height))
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

/// 말풍선 문구 (위: 작은 글씨, 아래: 큰 글씨). 이모지는 글꼴 대체를 부르니 안 씀.
enum Words {
    static func clip(_ s: String, _ n: Int = 24) -> String { s.count > n ? String(s.prefix(n - 2)) + ".." : s }

    static func bubble(for r: Report?) -> (small: String, big: String, level: Level) {
        guard let r else { return ("데브몬이 지켜보는 중", "다 괜찮아요", .ok) }
        switch r.level {
        case .spike:
            let s = r.spikes[0]
            let big: String
            switch s.kind {
            case .cpuSpike, .cpuSustained: big = "CPU \(Int(s.cpu))%"
            case .memSpike: big = "메모리 급증 \(Detector.gb(s.memMB))"
            case .memHuge:  big = "메모리 \(Detector.gb(s.memMB))"
            }
            let mins = Int((r.time - s.since) / 60)
            return ("\(clip(s.name)) · PID \(s.pid)\(mins >= 1 ? " · \(mins)분째" : "")", big, .spike)
        case .dupe:
            let g = r.dupes[0]
            return ("중복 실행 의심", "\(clip(g.name, 18)) \(g.procs.count)개", .dupe)
        case .orphan:
            return ("고아 빌드 프로세스", "정리할 거 \(r.orphans.reduce(0) { $0 + $1.procs.count })개", .orphan)
        case .ok:
            return ("데브몬이 지켜보는 중", "다 괜찮아요", .ok)
        }
    }

    static func bigColor(_ l: Level) -> NSColor {
        switch l {
        case .spike:  return hex(0xD93636)
        case .dupe:   return hex(0xB87D00)
        case .orphan: return hex(0x5A6270)
        case .ok:     return hex(0x2F8A3A)
        }
    }
}

struct Particle {
    var sprite: [String]
    var pos: CGPoint
    var vel: CGVector
    var age: CGFloat = 0
    var life: CGFloat
    var color: NSColor
    var scale: CGFloat
    var gravity: CGFloat = 0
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

    var pos: CGPoint
    var vel = CGVector.zero
    var target = CGPoint.zero
    var speed: CGFloat = 45
    var dir: CGFloat = 1
    var tilt: CGFloat = 0
    var state: PetState = .idle
    var stateTime: CGFloat = 0
    var stateDuration: CGFloat = 2
    var clock: CGFloat = .random(in: 0...10)

    var stepPhase: CGFloat = 0
    var squash: CGFloat = 1
    var hopT: CGFloat = -1
    var hopGap: CGFloat = 0
    var blinkTimer: CGFloat = .random(in: 2...5)
    var blinking: CGFloat = 0
    var particles: [Particle] = []
    var zzzTimer: CGFloat = 0
    var sweatTimer: CGFloat = 0
    var turnTimer: CGFloat = 0
    var fade: CGFloat = 0
    var leaving = false

    // 감시 상태
    var report: Report?
    var level: Level = .ok            // 펫이 반응하는 레벨 (경고 끄기 중이면 .ok)
    var reliefTime: CGFloat = 0       // > 0 이면 "해결!" 표정
    var lastAlertKey = ""
    var bubbleAge: CGFloat = .infinity
    var sinceBubble: CGFloat = 0
    var bubbleArt: BubbleArt?
    var bubbleText: (small: String, big: String, level: Level) = ("", "", .ok)

    var dragOffset = CGPoint.zero
    var dragStart = CGPoint.zero
    var dragSamples: [(CGPoint, TimeInterval)] = []

    var onRemove: ((Pet) -> Void)?

    static var W: CGFloat { PetConfig.windowSize.width }
    static var H: CGFloat { PetConfig.windowSize.height }
    static let baseY: CGFloat = 26          // 창 바닥에서 발까지 (점프·땀방울 공간)

    init(at origin: CGPoint) {
        self.pos = origin
        window = NSPanel(contentRect: NSRect(origin: origin, size: PetConfig.windowSize),
                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.isMovable = false
        window.hidesOnDeactivate = false
        window.alphaValue = 0

        view = PetView(frame: NSRect(origin: .zero, size: PetConfig.windowSize))
        view.wantsLayer = true
        window.contentView = view
        setupLayers()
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

    /// 창 원점이 움직일 수 있는 범위 (몸이 화면 안에 있도록)
    static func area(of screen: NSScreen) -> CGRect {
        let vf = screen.visibleFrame
        let side = (W - Sprites.width) / 2 - 2
        let minY = vf.minY - baseY
        let maxY = vf.maxY - (baseY + Sprites.height + 4)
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

    /// 걸어갈 곳: 화면 아래쪽 띠 안에서 옆으로
    func randomTarget() -> CGPoint {
        let a = area
        let bandTop = a.minY + PetConfig.walkBand
        for _ in 0..<10 {
            let x = min(max(pos.x + .random(in: -400...400), a.minX), a.maxX)
            let y = CGFloat.random(in: a.minY...min(bandTop, a.maxY))
            if abs(x - pos.x) > 80 { return CGPoint(x: x, y: y) }
        }
        return CGPoint(x: a.midX, y: a.minY)
    }

    // MARK: 상태

    func enter(_ s: PetState, duration: CGFloat? = nil) {
        state = s
        stateTime = 0
        switch s {
        case .walk:  target = randomTarget(); speed = .random(in: PetConfig.walkSpeed); stateDuration = 30
        case .idle:  stateDuration = duration ?? .random(in: 1.5...4)
        case .sit:   stateDuration = duration ?? .random(in: 4...8)
        case .sleep: stateDuration = duration ?? .random(in: 10...25)
        default:     stateDuration = .infinity
        }
    }

    func pickNext() {
        switch level {
        case .spike: enter(.alarm); return
        case .dupe:  enter(.worry); return
        default: break
        }
        switch Double.random(in: 0..<1) {
        case ..<0.62: enter(.walk)
        case ..<0.84: enter(.idle)
        case ..<0.94: enter(.sit)
        default:      enter(.sleep)
        }
    }

    // MARK: 감시 결과 반영

    func apply(_ r: Report, muted: Bool) {
        report = r
        let newLevel: Level = muted ? .ok : r.level
        let old = level
        level = newLevel
        let key: String
        switch newLevel {
        case .spike:  key = "spike:\(r.spikes[0].pid):\(r.spikes[0].kind.rawValue)"
        case .dupe:   key = "dupe:\(r.dupes[0].label)"
        default:      key = "\(newLevel)"
        }
        let changed = key != lastAlertKey
        defer { lastAlertKey = key }
        if ProcessInfo.processInfo.environment["DEVMON_DEBUG"] != nil && (newLevel != old || changed) {
            FileHandle.standardError.write("[devmon] \(old) → \(newLevel) \(muted ? "(경고 끔)" : r.headline) state=\(state)\n".data(using: .utf8)!)
        }

        if newLevel != old {
            switch newLevel {
            case .spike:
                if state != .dragged { enter(.alarm) }
                showBubble()
            case .dupe:
                if state != .dragged { enter(.worry) }
                showBubble()
            case .orphan:
                if old == .ok { showBubble() }
                if state == .alarm || state == .worry { enter(.idle, duration: 1) }
            case .ok:
                if old == .spike || old == .dupe { relieve() }
            }
        } else if (newLevel == .spike || newLevel == .dupe) && changed {
            showBubble()      // 범인이 바뀜
        }
    }

    func relieve() {
        reliefTime = 2.5
        if state == .alarm || state == .worry { enter(.idle, duration: 2.5) }
        hopT = 0; squash = 0.8
        sparkleBurst()
        bubbleText = ("문제 해결!", "휴~ 괜찮아졌어요", .ok)
        bubbleArt = nil; bubbleAge = 0; sinceBubble = 0
    }

    func showBubble() {
        bubbleText = Words.bubble(for: level == .ok ? nil : report)
        bubbleArt = nil
        bubbleAge = 0
        sinceBubble = 0
    }

    // MARK: 매 프레임

    var lastOrigin = CGPoint(x: -99999, y: -99999)
    var lastAlpha: CGFloat = -1

    /// 지금 상태에 필요한 갱신 간격 (초). 앱 타이머가 이 값으로 다시 맞춰짐 → 가만히 있을 땐 거의 안 깨어남.
    var frameInterval: Double {
        let fast = leaving || fade < 1 || hopT >= 0 || abs(squash - 1) > 0.01
            || state == .dragged || state == .glide || bubbleAge < 0.2
            || particles.contains { hypot($0.vel.dx, $0.vel.dy) > 60 || $0.gravity > 0 }
        if fast { return 1.0 / 30 }
        switch state {
        case .walk: return 1.0 / 15                      // 픽셀 펫은 초당 15번이면 충분히 자연스러움
        case .alarm, .worry: return 1.0 / 20
        case .idle: return particles.isEmpty && bubbleAge > PetConfig.bubbleDuration ? 1.0 / 8 : 1.0 / 15
        case .sit, .sleep: return particles.isEmpty && bubbleAge > PetConfig.bubbleDuration ? 1.0 / 4 : 1.0 / 10
        default: return 1.0 / 20
        }
    }

    func update(_ dt: CGFloat) { tick(dt) }

    func tick(_ dt: CGFloat) {
        stateTime += dt
        clock += dt
        let a = area

        switch state {
        case .walk:
            let dx = target.x - pos.x, dy = target.y - pos.y
            let d = hypot(dx, dy)
            if d > 0.5 {
                vel = CGVector(dx: dx / d * speed, dy: dy / d * speed)
                let step = min(d, speed * dt)
                pos.x += dx / d * step
                pos.y += dy / d * step
            }
            stepPhase += dt * speed / 8
            if d < 2 || stateTime > stateDuration { vel = .zero; pickNext() }

        case .idle, .sit, .sleep:
            vel = .zero
            if state == .idle { faceMouse() }
            if state == .sleep {
                zzzTimer -= dt
                if zzzTimer <= 0 {
                    zzzTimer = 1.2
                    spawn(Sprites.zzz, color: hex(0x7A8CA8), scale: 2,
                          at: CGPoint(x: Pet.W / 2 + 22, y: Pet.baseY + Sprites.height - 6), vel: CGVector(dx: 8, dy: 20), life: 2.2)
                }
            }
            if stateTime > stateDuration { state == .sleep ? enter(.idle, duration: 1) : pickNext() }

        case .alarm:
            // 🔴 제자리 점프점프 + 땀
            vel = .zero
            if hopT < 0 {
                hopGap -= dt
                if hopGap <= 0 { hopT = 0; squash = 0.82 }
            }
            sweatTimer -= dt
            if sweatTimer <= 0 {
                sweatTimer = 0.45
                let side: CGFloat = Bool.random() ? 1 : -1
                spawn(Sprites.sweat, color: hex(0x7EC8FF), scale: 2,
                      at: CGPoint(x: Pet.W / 2 + side * 26 - 3, y: Pet.baseY + Sprites.height - 14 + hopY),
                      vel: CGVector(dx: side * 30, dy: 40), life: 0.8, gravity: 160)
            }
            if level != .spike { enter(.idle, duration: 1) }

        case .worry:
            // 🟡 두리번두리번
            vel = .zero
            turnTimer -= dt
            if turnTimer <= 0 { turnTimer = .random(in: 0.5...0.9); dir = -dir }
            if Int(stateTime) % 6 == 5 && particles.isEmpty {
                spawn(Sprites.question, color: hex(0xB87D00), scale: 2,
                      at: CGPoint(x: Pet.W / 2 + 22, y: Pet.baseY + Sprites.height), vel: CGVector(dx: 4, dy: 14), life: 1.4)
            }
            if level != .dupe { enter(.idle, duration: 1) }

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
            if hypot(vel.dx, vel.dy) < 25 { vel = .zero; enter(.idle, duration: .random(in: 0.8...1.5)) }

        case .dragged:
            stepPhase += dt * 10
        }

        if state != .dragged {
            pos.x = min(max(pos.x, a.minX), a.maxX)
            pos.y = min(max(pos.y, a.minY), a.maxY)
        }
        if (state == .walk || state == .glide), abs(vel.dx) > 3 { dir = vel.dx > 0 ? 1 : -1 }

        let wantTilt: CGFloat
        switch state {
        case .walk:    wantTilt = sin(stepPhase * .pi / 2) * 0.05
        case .dragged: wantTilt = sin(clock * 9) * 0.12
        default:       wantTilt = 0
        }
        tilt += (wantTilt - tilt) * min(1, dt * 12)

        if hopT >= 0 {
            hopT += dt
            let total = state == .alarm ? PetConfig.alarmHopTime : PetConfig.hopTime
            if hopT >= total { hopT = -1; squash = 1.18; hopGap = PetConfig.alarmHopGap }
        }
        squash += (1 - squash) * min(1, dt * 10)

        blinkTimer -= dt
        if blinkTimer <= 0 { blinking = 0.15; blinkTimer = .random(in: 2...6) }
        if blinking > 0 { blinking -= dt }
        if reliefTime > 0 { reliefTime -= dt }

        bubbleAge += dt
        sinceBubble += dt
        if (level == .spike || level == .dupe) && sinceBubble > PetConfig.bubbleRepeat { showBubble() }

        for i in particles.indices {
            particles[i].age += dt
            particles[i].vel.dy -= particles[i].gravity * dt
            particles[i].pos.x += particles[i].vel.dx * dt
            particles[i].pos.y += particles[i].vel.dy * dt
        }
        particles.removeAll { $0.age >= $0.life }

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

    func spawn(_ sprite: [String], color: NSColor, scale: CGFloat, at p: CGPoint, vel: CGVector, life: CGFloat, gravity: CGFloat = 0) {
        particles.append(Particle(sprite: sprite, pos: p, vel: vel, life: life, color: color, scale: scale, gravity: gravity))
    }

    func sparkleBurst() {
        for i in 0..<8 {
            let ang = CGFloat(i) / 8 * .pi * 2
            spawn(Sprites.sparkle, color: hex(0x4CFF7A), scale: 2,
                  at: CGPoint(x: Pet.W / 2 - 5 + cos(ang) * 28, y: Pet.baseY + 26 + sin(ang) * 20),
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
                if sp > PetConfig.maxThrow { v.dx *= PetConfig.maxThrow / sp; v.dy *= PetConfig.maxThrow / sp }
                vel = v
            }
            if hypot(vel.dx, vel.dy) > 60 { enter(.glide) } else { vel = .zero; pickNext() }
        } else {
            let opened = AppDelegate.shared?.togglePanel() ?? false
            poke(bubble: !opened)
        }
    }

    /// 클릭: 폴짝 + (패널을 닫을 때만) 지금 상태 말풍선
    func poke(bubble: Bool = true) {
        if state != .alarm && state != .worry { enter(.idle, duration: PetConfig.bubbleDuration) }
        vel = .zero
        if state != .alarm { hopT = 0; squash = 0.8 }
        faceMouse()
        if bubble { showBubble() }
        if level == .ok {
            for i in 0..<3 {
                spawn(Sprites.heart, color: hex(0xFF5C8A), scale: 2,
                      at: CGPoint(x: Pet.W / 2 - 5 + CGFloat(i - 1) * 20, y: Pet.baseY + Sprites.height),
                      vel: CGVector(dx: CGFloat(i - 1) * 18, dy: .random(in: 28...40)), life: 1.2)
            }
        }
    }

    func showMenu(_ e: NSEvent, in v: NSView) {
        let menu = NSMenu()
        let target = MenuTarget(pet: self)
        let items = [
            NSMenuItem(title: "상태 보기 (클릭)", action: #selector(MenuTarget.panel(_:)), keyEquivalent: ""),
            NSMenuItem(title: "대시보드 보기", action: #selector(MenuTarget.dashboard(_:)), keyEquivalent: ""),
            NSMenuItem.separator(),
            NSMenuItem(title: state == .sleep ? "깨우기" : "재우기", action: #selector(MenuTarget.toggleSleep(_:)), keyEquivalent: ""),
            NSMenuItem(title: AppDelegate.shared?.muted == true ? "경고 다시 켜기" : "경고 \(Int(PetConfig.muteMinutes))분 끄기",
                       action: #selector(MenuTarget.toggleMute(_:)), keyEquivalent: ""),
            NSMenuItem(title: "데브몬 삭제 (종료)", action: #selector(MenuTarget.quit(_:)), keyEquivalent: ""),
        ]
        for item in items {
            if !item.isSeparatorItem { item.target = target; item.representedObject = target }
            menu.addItem(item)
        }
        NSMenu.popUpContextMenu(menu, with: e, for: v)
    }

    func leave() { leaving = true; sparkleBurst() }
    func close() { window.orderOut(nil); window.close() }

    // MARK: 레이어 (실행 중 화면)

    let bodyLayer = CALayer(), glowLayer = CALayer(), bubbleLayer = CALayer()
    var particleLayers: [CALayer] = []
    var shownKey: SpriteKey?
    var shownBubble: BubbleArt?

    func setupLayers() {
        guard let root = view.layer else { return }
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        for l in [glowLayer, bodyLayer, bubbleLayer] {
            l.contentsScale = scale
            l.magnificationFilter = .nearest
            l.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull(), "transform": NSNull(),
                         "opacity": NSNull(), "hidden": NSNull()]
            root.addSublayer(l)
        }
        bodyLayer.anchorPoint = CGPoint(x: 0.5, y: 0)
        bodyLayer.bounds = CGRect(x: 0, y: 0, width: Sprites.width, height: Sprites.height)
        bubbleLayer.anchorPoint = CGPoint(x: 0.5, y: 0)
        bubbleLayer.magnificationFilter = .linear
        glowLayer.bounds = CGRect(x: 0, y: 0, width: 44, height: 44)
        glowLayer.cornerRadius = 22
    }

    /// 매 프레임: 바뀐 것만 레이어에 반영 (픽셀을 다시 칠하지 않음 → CPU 거의 안 씀)
    func syncLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let relief = reliefTime > 0, on = lampOn
        let sy = Pet.baseY + hopY

        let key = SpriteKey(pose: currentPose, level: level, relief: relief, lampOn: on)
        if key != shownKey { bodyLayer.contents = Sprites.image(key); shownKey = key }
        bodyLayer.position = CGPoint(x: (Pet.W / 2).rounded(), y: sy)
        let t = CATransform3DScale(CATransform3DMakeRotation(tilt, 0, 0, 1), squash, 1 / squash, 1)
        if !CATransform3DEqualToTransform(bodyLayer.transform, t) { bodyLayer.transform = t }

        glowLayer.isHidden = !on
        if on {
            glowLayer.backgroundColor = Sprites.lampColor(level, relief: relief).withAlphaComponent(0.22).cgColor
            glowLayer.position = CGPoint(x: (Pet.W / 2).rounded(), y: sy + Sprites.height - PetConfig.px)
        }

        let showBubble = bubbleAge < PetConfig.bubbleDuration
        bubbleLayer.isHidden = !showBubble
        if showBubble {
            if bubbleArt == nil {
                bubbleArt = makeBubble(small: bubbleText.small, big: bubbleText.big, line: hex(0x22252B),
                                       bigColor: Words.bigColor(bubbleText.level), maxWidth: Pet.W - 4)
            }
            if let art = bubbleArt {
                if shownBubble?.image !== art.image {
                    bubbleLayer.contents = art.image
                    bubbleLayer.bounds = CGRect(origin: .zero, size: art.size)
                    shownBubble = art
                }
                let popIn = min(1, bubbleAge / 0.15)
                let fadeOut = min(1, (PetConfig.bubbleDuration - bubbleAge) / 0.3)
                bubbleLayer.opacity = Float(max(0, min(popIn, fadeOut)))
                let sc = 0.7 + 0.3 * popIn
                bubbleLayer.transform = CATransform3DMakeScale(sc, sc, 1)
                bubbleLayer.position = CGPoint(x: (Pet.W / 2).rounded(), y: sy + Sprites.height + 4)
            }
        }

        // 파티클: 레이어를 재사용
        while particleLayers.count < particles.count {
            let l = CALayer()
            l.magnificationFilter = .nearest
            l.anchorPoint = .zero
            l.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull(), "opacity": NSNull(), "hidden": NSNull()]
            view.layer?.addSublayer(l)
            particleLayers.append(l)
        }
        for (i, l) in particleLayers.enumerated() {
            guard i < particles.count else { l.isHidden = true; continue }
            let p = particles[i]
            let img = Sprites.particleImage(p.sprite, p.color)
            if l.contents as! CGImage? !== img {
                l.contents = img
                l.bounds = CGRect(x: 0, y: 0, width: CGFloat(p.sprite[0].count) * p.scale, height: CGFloat(p.sprite.count) * p.scale)
            }
            l.isHidden = false
            l.position = CGPoint(x: p.pos.x.rounded(), y: p.pos.y.rounded())
            l.opacity = Float(max(0, min(1, (p.life - p.age) / 0.4)))
        }
        CATransaction.commit()
    }

    // MARK: 그리기 (미리보기 PNG용)

    var currentPose: Sprites.Pose {
        var p = Sprites.Pose()
        p.dir = dir > 0 ? 1 : -1
        let f = Int(stepPhase)
        switch level {
        case .spike:  p.face = .panic
        case .dupe:   p.face = .worry
        case .orphan: p.face = .meh
        case .ok:     p.face = .happy
        }
        if reliefTime > 0 { p.face = .relief }
        if hopT >= 0 {
            p.legs = .tuck; p.arms = .up
        } else {
            switch state {
            case .walk:    p.legs = .walk(f); p.arms = .swing(f / 2)
            case .idle:    p.legs = .stand; p.arms = .down
            case .sit:     p.legs = .sit; p.arms = .down
            case .sleep:   p.legs = .sit; p.arms = .down; p.face = .sleep
            case .glide:   p.legs = .dangle(f); p.arms = .up
            case .dragged: p.legs = .dangle(f); p.arms = .wave(f)
            case .alarm:   p.legs = .stand; p.arms = .up
            case .worry:   p.legs = .stand; p.arms = .down
            }
        }
        if blinking > 0 { p.blink = true }
        return p
    }

    var hopY: CGFloat {
        guard hopT >= 0 else { return 0 }
        let (h, total) = state == .alarm ? (PetConfig.alarmHopHeight, PetConfig.alarmHopTime) : (PetConfig.hopHeight, PetConfig.hopTime)
        let t = hopT / total
        return (4 * h * t * (1 - t)).rounded()
    }

    /// 경고등 켜짐 여부 (🔴 빠르게, 🟡 천천히, 해결 땐 초록 켜짐)
    var lampOn: Bool {
        if reliefTime > 0 { return true }
        switch level {
        case .spike: return sin(clock * .pi * 2 * 3) > 0
        case .dupe:  return sin(clock * .pi * 2 * 0.8) > 0
        default:     return false
        }
    }

    func draw(in rect: CGRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let px = PetConfig.px
        let sx = ((rect.width - Sprites.width) / 2).rounded()
        let sy = Pet.baseY + hopY
        let relief = reliefTime > 0
        let on = lampOn

        // 경고등 불빛 번짐
        if on {
            let c = Sprites.lampColor(level, relief: relief)
            let lampCenter = CGPoint(x: sx + 12 * px, y: sy + CGFloat(Sprites.rows - 1) * px)
            for (radius, alpha) in [(22.0, 0.10), (15.0, 0.16), (9.0, 0.24)] as [(CGFloat, CGFloat)] {
                c.withAlphaComponent(alpha).setFill()
                ctx.fillEllipse(in: CGRect(x: lampCenter.x - radius, y: lampCenter.y - radius, width: radius * 2, height: radius * 2))
            }
        }

        // 몸은 (포즈, 레벨, 경고등) 조합별로 한 번만 그려 둔 이미지를 씀 → 매 프레임 픽셀 수백 개를 안 칠함
        let img = Sprites.image(SpriteKey(pose: currentPose, level: level, relief: relief, lampOn: on))
        ctx.saveGState()
        ctx.translateBy(x: sx + Sprites.width / 2, y: sy)
        ctx.rotate(by: tilt)
        ctx.scaleBy(x: squash, y: 1 / squash)
        ctx.translateBy(x: -Sprites.width / 2, y: 0)
        ctx.interpolationQuality = tilt.magnitude > 0.02 ? .low : .none
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: Sprites.width, height: Sprites.height))
        ctx.restoreGState()
        _ = px

        for p in particles { drawParticle(ctx, p) }

        if bubbleAge < PetConfig.bubbleDuration {
            drawBubble(ctx, rect: rect, bottom: sy + Sprites.height + 4)
        }
    }

    func drawParticle(_ ctx: CGContext, _ p: Particle) {
        let a = max(0, min(1, (p.life - p.age) / 0.4))
        let s = p.scale, h = CGFloat(p.sprite.count)
        p.color.withAlphaComponent(a).setFill()
        for (r, line) in p.sprite.enumerated() {
            for (c, ch) in line.enumerated() where ch == "X" {
                ctx.fill(CGRect(x: (p.pos.x + CGFloat(c) * s).rounded(), y: (p.pos.y + (h - 1 - CGFloat(r)) * s).rounded(), width: s, height: s))
            }
        }
    }

    func drawBubble(_ ctx: CGContext, rect: CGRect, bottom: CGFloat) {
        if bubbleArt == nil {
            bubbleArt = makeBubble(small: bubbleText.small, big: bubbleText.big, line: hex(0x22252B),
                                   bigColor: Words.bigColor(bubbleText.level), maxWidth: rect.width - 4)
        }
        guard let art = bubbleArt else { return }
        let popIn = min(1, bubbleAge / 0.15)
        let fadeOut = min(1, (PetConfig.bubbleDuration - bubbleAge) / 0.3)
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
    @objc func toggleMute(_ sender: Any?) { AppDelegate.shared?.toggleMute() }
    @objc func dashboard(_ sender: Any?) { AppDelegate.shared?.openDashboard() }
    @objc func panel(_ sender: Any?) { _ = AppDelegate.shared?.togglePanel() }
    @objc func quit(_ sender: Any?) {
        pet?.leave()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
    }
}

// MARK: - 상태 패널 (펫 클릭 → 지금 문제 + 범인 목록 + kill -9)

struct TopRow {
    let pid: Int32
    let name: String
    let cpu: Double
    let memMB: Double
    let ports: [Int]
}

/// 패널에 보여줄 한 번의 수집 결과
struct Snapshot {
    let report: Report
    let topCPU: [TopRow]
    let topMem: [TopRow]
    let totalCPU: Double          // 전체 %CPU (100 = 코어 1개)
    let cpuHistory: [Double]      // 0...1 (전체 코어 대비)

    static func make(_ r: Report, procs: [Proc], history: [Double]) -> Snapshot {
        func row(_ p: Proc) -> TopRow { TopRow(pid: p.pid, name: p.name, cpu: p.cpu, memMB: p.memMB, ports: p.serverPorts) }
        let total = procs.reduce(0) { $0 + $1.cpu }
        return Snapshot(report: r,
                        topCPU: procs.filter { $0.cpu >= 1 }.sorted { $0.cpu > $1.cpu }.prefix(5).map(row),
                        topMem: procs.sorted { $0.memMB > $1.memMB }.prefix(5).map(row),
                        totalCPU: total, cpuHistory: history)
    }
}

/// kill -9. 내 프로세스만, 1번·데브몬 자신은 안 됨.
enum Killer {
    static func owner(_ pid: Int32) -> UInt32? {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        return proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size ? info.pbsi_uid : nil
    }
    static func canKill(_ pid: Int32) -> Bool { pid > 1 && pid != getpid() && owner(pid) == getuid() }

    /// 성공하면 nil, 실패하면 이유
    static func kill9(_ pid: Int32) -> String? {
        guard pid > 1, pid != getpid() else { return "이건 끌 수 없어요" }
        guard let uid = owner(pid) else { return nil }               // 이미 없음 → 꺼진 걸로 봄
        guard uid == getuid() else { return "내 프로세스가 아니라 못 꺼요" }
        if Darwin.kill(pid, SIGKILL) == 0 || errno == ESRCH { return nil }
        return String(cString: strerror(errno))
    }
}

final class ActionButton: NSButton {
    var onClick: () -> Void = {}
    convenience init(_ title: String, danger: Bool = false, enabled: Bool = true, _ f: @escaping () -> Void) {
        self.init(frame: .zero)
        self.title = title
        onClick = f
        target = self
        action = #selector(fire)
        bezelStyle = .rounded
        controlSize = .small
        font = .systemFont(ofSize: 11, weight: danger ? .semibold : .regular)
        if danger { bezelColor = .systemRed }
        isEnabled = enabled
        sizeToFit()
    }
    @objc func fire() { onClick() }
}

final class FlippedView: NSView { override var isFlipped: Bool { true } }

/// 전체 CPU 미니 그래프 (최근 2분)
final class GraphView: NSView {
    var values: [Double] = []
    var color: NSColor = .systemGreen
    override func draw(_ r: NSRect) {
        let b = bounds
        NSColor(white: 1, alpha: 0.06).setFill()
        NSBezierPath(roundedRect: b, xRadius: 6, yRadius: 6).fill()
        NSColor(white: 1, alpha: 0.10).setStroke()
        for f in [0.5] {
            let y = b.minY + b.height * f
            let p = NSBezierPath(); p.move(to: CGPoint(x: b.minX + 4, y: y)); p.line(to: CGPoint(x: b.maxX - 4, y: y))
            p.setLineDash([2, 3], count: 2, phase: 0); p.stroke()
        }
        guard values.count > 1 else { return }
        let n = 40, step = (b.width - 8) / CGFloat(n - 1)
        let vs = values.suffix(n)
        let x0 = b.maxX - 4 - step * CGFloat(vs.count - 1)
        let line = NSBezierPath()
        for (i, v) in vs.enumerated() {
            let pt = CGPoint(x: x0 + step * CGFloat(i), y: b.minY + 3 + (b.height - 6) * CGFloat(min(max(v, 0), 1)))
            if i == 0 { line.move(to: pt) } else { line.line(to: pt) }
        }
        let fill = line.copy() as! NSBezierPath
        fill.line(to: CGPoint(x: b.maxX - 4, y: b.minY + 3)); fill.line(to: CGPoint(x: x0, y: b.minY + 3)); fill.close()
        color.withAlphaComponent(0.18).setFill(); fill.fill()
        color.setStroke(); line.lineWidth = 1.5; line.stroke()
    }
}

final class StatusPanel {
    static let width: CGFloat = 400
    let panel: NSPanel
    let scroll = NSScrollView()
    let content = FlippedView()
    var snapshot: Snapshot?
    var pending: String?              // 확인 대기 중인 kill: "p<pid>" 또는 "g<그룹>"
    var pendingTimer: Timer?
    var toast: (text: String, ok: Bool, at: Date)?
    var onKilled: () -> Void = {}
    var onDashboard: () -> Void = {}

    var isVisible: Bool { panel.isVisible }

    init(above level: NSWindow.Level) {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: StatusPanel.width, height: 300),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = NSWindow.Level(rawValue: level.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.appearance = NSAppearance(named: .darkAqua)

        let fx = NSVisualEffectView()
        fx.material = .hudWindow
        fx.blendingMode = .behindWindow
        fx.state = .active
        fx.maskImage = StatusPanel.roundedMask(14)   // 레이어로 깎으면 창 테두리·그림자는 네모로 남음
        panel.contentView = fx

        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = content
        scroll.autoresizingMask = [.width, .height]
        scroll.frame = fx.bounds
        fx.addSubview(scroll)
    }

    static func roundedMask(_ r: CGFloat) -> NSImage {
        let d = r * 2 + 1
        let img = NSImage(size: NSSize(width: d, height: d), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
            return true
        }
        img.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
        img.resizingMode = .stretch
        return img
    }

    // MARK: 열고 닫기

    func show(near pet: NSRect, snapshot s: Snapshot?) {
        snapshot = s
        pending = nil
        render(force: true)
        place(near: pet)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.15; panel.animator().alphaValue = 1 }
    }

    func hide() {
        pending = nil
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.12; panel.animator().alphaValue = 0 },
                                             completionHandler: { [weak self] in self?.panel.orderOut(nil) })
    }

    /// 펫 머리 위에 띄움. 위에 자리가 없으면 옆/아래로, 화면 밖으로는 안 나감.
    func place(near pet: NSRect) {
        let size = panel.frame.size
        let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x: pet.midX, y: pet.minY + 40)) } ?? NSScreen.main!
        let vf = screen.visibleFrame
        var x = pet.midX - size.width / 2
        var y = pet.minY + Pet.baseY + Sprites.height + 50
        if y + size.height > vf.maxY { y = vf.maxY - size.height - 8 }
        x = min(max(x, vf.minX + 8), vf.maxX - size.width - 8)
        y = max(y, vf.minY + 8)
        panel.setFrameOrigin(CGPoint(x: x, y: y))
    }

    /// 새 수집 결과. 마우스가 패널 위에 있으면 줄이 밀려 잘못 누르지 않게 다시 그리지 않음.
    func update(_ s: Snapshot) {
        snapshot = s
        guard isVisible else { return }
        if panel.frame.contains(NSEvent.mouseLocation) { return }
        render(force: false)
    }

    // MARK: kill

    func ask(_ key: String) {
        pending = key
        pendingTimer?.invalidate()
        pendingTimer = Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { [weak self] _ in
            guard let self, self.pending == key else { return }
            self.pending = nil; self.render(force: true)
        }
        render(force: true)
    }

    func cancel() { pending = nil; render(force: true) }

    func kill(_ targets: [(pid: Int32, name: String)]) {
        pending = nil
        var failed: [String] = []
        for t in targets { if let err = Killer.kill9(t.pid) { failed.append("PID \(t.pid): \(err)") } }
        let done = targets.count - failed.count
        if failed.isEmpty {
            toast = (targets.count == 1 ? "\(targets[0].name) (PID \(targets[0].pid)) 껐어요" : "\(done)개 껐어요", true, Date())
        } else {
            toast = ((done > 0 ? "\(done)개 껐고, " : "") + "실패 \(failed.count)개 · " + failed[0], false, Date())
        }
        render(force: true)
        if done > 0 { onKilled() }
    }

    // MARK: 그리기

    func render(force: Bool) {
        content.subviews.forEach { $0.removeFromSuperview() }
        let W = StatusPanel.width, pad: CGFloat = 16
        var y: CGFloat = 14

        func text(_ s: String, size: CGFloat = 12, weight: NSFont.Weight = .regular, color: NSColor = .labelColor,
                  mono: Bool = false, x: CGFloat = pad, width: CGFloat? = nil) -> NSTextField {
            let f = NSTextField(labelWithString: s)
            f.font = mono ? .monospacedDigitSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
            f.textColor = color
            f.lineBreakMode = .byTruncatingTail
            f.maximumNumberOfLines = 1
            f.sizeToFit()
            f.frame = NSRect(x: x, y: y, width: width ?? (W - x - pad), height: ceil(f.frame.height))
            content.addSubview(f)
            return f
        }
        func section(_ title: String, color: NSColor) {
            y += 8
            _ = text(title, size: 11, weight: .bold, color: color)
            y += 18
        }
        /// 이름 + 정보 한 줄, 오른쪽에 kill 버튼 (누르면 그 자리에서 확인)
        func procRow(pid: Int32, name: String, label: String? = nil, info: String, sub: String? = nil, nameWidth: CGFloat = 140) {
            let key = "p\(pid)"
            let rowY = y
            if pending == key {
                let ok = ActionButton("kill -9", danger: true) { [weak self] in self?.kill([(pid, name)]) }
                let no = ActionButton("취소") { [weak self] in self?.cancel() }
                ok.frame.origin = CGPoint(x: W - pad - ok.frame.width, y: rowY - 2)
                no.frame.origin = CGPoint(x: ok.frame.minX - 4 - no.frame.width, y: rowY - 2)
                content.addSubview(ok); content.addSubview(no)
                _ = text("정말 끌까요? PID \(pid) \(name)", size: 12, weight: .semibold, color: .systemRed,
                         width: no.frame.minX - pad - 6)
            } else {
                let can = Killer.canKill(pid)
                let b = ActionButton("kill -9", enabled: can) { [weak self] in self?.ask(key) }
                if !can { b.toolTip = "내 프로세스가 아니거나 이미 꺼졌어요" }
                b.frame.origin = CGPoint(x: W - pad - b.frame.width, y: rowY - 2)
                content.addSubview(b)
                _ = text(label ?? name, size: 12, weight: .medium, width: nameWidth)
                _ = text(info, size: 11, color: .secondaryLabelColor, mono: true, x: pad + nameWidth + 6,
                         width: b.frame.minX - (pad + nameWidth + 6) - 6)
            }
            y += 24
            if let sub, pending != key { y -= 6; _ = text(sub, size: 10, color: .systemRed.withAlphaComponent(0.85)); y += 18 }
        }
        /// 중복·고아 그룹: 그룹 제목 + "전체 kill" + 프로세스 줄 (최대 6개)
        func groupBlock(_ g: Group, color: NSColor) {
            let key = "g\(g.label)"
            let targets = g.procs.map { (pid: $0.pid, name: g.name) }
            let rowY = y
            if pending == key {
                let ok = ActionButton("\(g.procs.count)개 전부 kill -9", danger: true) { [weak self] in self?.kill(targets) }
                let no = ActionButton("취소") { [weak self] in self?.cancel() }
                ok.frame.origin = CGPoint(x: W - pad - ok.frame.width, y: rowY - 2)
                no.frame.origin = CGPoint(x: ok.frame.minX - 4 - no.frame.width, y: rowY - 2)
                content.addSubview(ok); content.addSubview(no)
                _ = text("\(g.name) 전부 끌까요?", size: 12, weight: .semibold, color: .systemRed, width: no.frame.minX - pad - 6)
            } else {
                let b = ActionButton("전체 kill") { [weak self] in self?.ask(key) }
                b.frame.origin = CGPoint(x: W - pad - b.frame.width, y: rowY - 2)
                content.addSubview(b)
                _ = text("\(g.name) ×\(g.procs.count)", size: 12, weight: .semibold, color: color, width: b.frame.minX - pad - 6)
            }
            y += 20
            if !g.reason.isEmpty { _ = text(g.reason, size: 10, color: .tertiaryLabelColor); y += 16 }
            for p in g.procs.prefix(6) {
                let ports = p.ports.isEmpty ? "포트 없음" : ":" + p.ports.map(String.init).joined(separator: ",")
                procRow(pid: p.pid, name: g.name, label: "  PID \(p.pid)", info: "\(ports)  \(Fmt.cpu(p.cpu))  \(Fmt.mem(p.memMB))  \(p.etime)", nameWidth: 92)
            }
            if g.procs.count > 6 { _ = text("  …외 \(g.procs.count - 6)개 (전체 kill로 한 번에)", size: 11, color: .tertiaryLabelColor); y += 18 }
            y += 4
        }

        guard let s = snapshot else {
            _ = text("살펴보는 중…", size: 13, weight: .semibold); y += 24
            finish(height: y + 10); return
        }
        let r = s.report
        let levelColor: NSColor = [NSColor.systemGreen, .systemGray, .systemYellow, .systemRed][r.level.rawValue]

        // 머리: 레벨 점 + 한 줄 요약 + 닫기
        let close = ActionButton("✕") { [weak self] in self?.hide() }
        close.isBordered = false
        close.frame.origin = CGPoint(x: W - pad - close.frame.width + 4, y: y - 2)
        content.addSubview(close)
        _ = text("●", size: 13, color: levelColor, width: 16)
        _ = text(r.level == .ok ? "다 괜찮아요" : r.headline, size: 13, weight: .bold, x: pad + 18, width: close.frame.minX - pad - 22)
        close.removeFromSuperview(); content.addSubview(close)   // 글자 위에 덮이지 않게 맨 위로
        y += 22
        if let t = toast, Date().timeIntervalSince(t.at) < 8 {
            _ = text((t.ok ? "✓ " : "✕ ") + t.text, size: 11, weight: .medium, color: t.ok ? .systemGreen : .systemOrange)
            y += 18
        }

        // 전체 CPU 그래프
        y += 4
        let cores = Double(ProcessInfo.processInfo.activeProcessorCount)
        let pct = Int((s.totalCPU / cores).rounded())
        _ = text("내 프로세스 CPU \(pct)%  (코어 \(Int(cores))개 기준) · 최근 2분", size: 11, color: .secondaryLabelColor)
        y += 16
        let g = GraphView(frame: NSRect(x: pad, y: y, width: W - pad * 2, height: 44))
        g.values = s.cpuHistory
        g.color = pct >= 70 ? .systemRed : pct >= 40 ? .systemYellow : .systemGreen
        content.addSubview(g)
        y += 50

        if !r.spikes.isEmpty {
            section("🔥 갑자기 많이 먹는 중", color: .systemRed)
            for sp in r.spikes {
                let why: String
                switch sp.kind {
                case .cpuSpike: why = "CPU 급증"
                case .cpuSustained: why = "CPU 계속 높음"
                case .memSpike: why = "메모리 급증"
                case .memHuge: why = "메모리 과다"
                }
                let mins = Int((Date().timeIntervalSince1970 - sp.since) / 60)
                procRow(pid: sp.pid, name: sp.name, info: "PID \(sp.pid)  \(Fmt.cpu(sp.cpu))  \(Fmt.mem(sp.memMB))",
                        sub: "\(why) · \(mins < 1 ? "방금" : "\(mins)분째")")
            }
        }
        if !r.dupes.isEmpty {
            section("🟡 같은 서버가 여러 개", color: .systemYellow)
            for d in r.dupes { groupBlock(d, color: .systemYellow) }
        }
        if !r.orphans.isEmpty {
            section("⚪ 주인 없는 빌드 찌꺼기", color: .systemGray)
            for o in r.orphans { groupBlock(o, color: .labelColor) }
        }

        section("CPU 많이 쓰는 순", color: .secondaryLabelColor)
        if s.topCPU.isEmpty { _ = text("  조용해요", size: 11, color: .tertiaryLabelColor); y += 18 }
        for p in s.topCPU { procRow(pid: p.pid, name: p.name, info: "PID \(p.pid)  \(Fmt.cpu(p.cpu))  \(Fmt.mem(p.memMB))\(Fmt.ports(p.ports))") }
        section("메모리 많이 쓰는 순", color: .secondaryLabelColor)
        for p in s.topMem { procRow(pid: p.pid, name: p.name, info: "PID \(p.pid)  \(Fmt.mem(p.memMB))  \(Fmt.cpu(p.cpu))\(Fmt.ports(p.ports))") }

        // 아래: 대시보드
        y += 8
        let dash = ActionButton("대시보드 보기") { [weak self] in self?.onDashboard() }
        dash.frame.origin = CGPoint(x: pad, y: y)
        content.addSubview(dash)
        _ = text("kill -9는 바로 꺼져요 (저장 안 된 작업은 사라짐)", size: 10, color: .tertiaryLabelColor,
                 x: dash.frame.maxX + 8)
        y += 30
        finish(height: y)
    }

    private func finish(height: CGFloat) {
        let W = StatusPanel.width
        content.frame = NSRect(x: 0, y: 0, width: W, height: height)
        let screenH = (panel.screen ?? NSScreen.main)?.visibleFrame.height ?? 800
        let h = min(height, screenH * 0.8)
        // 위쪽 모서리를 기준으로 크기 조절 (패널이 아래로 자라게)
        var f = panel.frame
        f.origin.y += f.height - h
        f.size = CGSize(width: W, height: h)
        if f.minY < 8, let vf = (panel.screen ?? NSScreen.main)?.visibleFrame { f.origin.y = max(vf.minY + 8, f.minY) }
        panel.setFrame(f, display: true)
        panel.invalidateShadow()
    }
}

enum Fmt {
    static func cpu(_ v: Double) -> String { "\(Int(v.rounded()))%" }
    static func mem(_ mb: Double) -> String { mb >= 1024 ? String(format: "%.1fGB", mb / 1024) : "\(Int(mb))MB" }
    static func ports(_ p: [Int]) -> String { p.isEmpty ? "" : "  :" + p.map(String.init).joined(separator: ",") }
}

// MARK: - 알림 (🔴 경고가 새로 생길 때 한 번)

final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let enabledKey = "notifyEnabled"
    static let repeatAfter: Double = 30 * 60       // 같은 프로세스·같은 경고는 30분에 한 번만

    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: Notifier.enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Notifier.enabledKey) }
    }
    var onClick: () -> Void = {}
    private var sent: [String: Double] = [:]
    private var allowed: Bool?                       // nil: 아직 모름, false: 시스템 알림 못 씀 → osascript
    private var center: UNUserNotificationCenter? { Bundle.main.bundleIdentifier == nil ? nil : .current() }

    func setup() {
        guard let center else { allowed = false; return }
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { ok, err in
            Notifier.log("알림 권한 \(ok) \(err.map { "\($0)" } ?? "")")
            DispatchQueue.main.async { self.allowed = ok }
        }
    }

    /// 새 🔴 경고가 있으면 알림 하나 (한 번에 여러 개 생겨도 가장 심한 것 하나만)
    func check(_ r: Report, muted: Bool) {
        guard enabled, !muted else { return }
        let now = Date().timeIntervalSince1970
        for (k, t) in sent where now - t > Notifier.repeatAfter { sent.removeValue(forKey: k) }
        guard let sp = r.spikes.first(where: { sent["\($0.pid):\($0.kind.rawValue)"] == nil }) else { return }
        for s in r.spikes { sent["\(s.pid):\(s.kind.rawValue)"] = now }   // 같이 생긴 건 묶어서 한 번
        let what: String
        switch sp.kind {
        case .cpuSpike: what = "CPU 급증"
        case .cpuSustained: what = "CPU 계속 높음"
        case .memSpike: what = "메모리 급증"
        case .memHuge: what = "메모리 과다"
        }
        let more = r.spikes.count > 1 ? " 외 \(r.spikes.count - 1)개" : ""
        post(title: "데브몬: \(what)", body: "\(sp.detail)\(more)\n눌러서 확인하고 끌 수 있어요")
    }

    static func log(_ s: String) {
        guard ProcessInfo.processInfo.environment["DEVMON_DEBUG"] != nil else { return }
        FileHandle.standardError.write("[devmon] \(s)\n".data(using: .utf8)!)
    }

    private func post(title: String, body: String) {
        Notifier.log("알림 보냄 allowed=\(String(describing: allowed)) \(title) / \(body)")
        guard allowed != false, let center else { return fallback(title, body) }
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        center.add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil)) { err in
            if let err { Notifier.log("알림 실패 \(err) → osascript"); DispatchQueue.main.async { self.fallback(title, body) } }
        }
    }

    /// 서명 없는 앱이라 시스템 알림이 막혔을 때: osascript로 띄움 (클릭해도 패널은 안 열림)
    private func fallback(_ title: String, _ body: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", "on run argv", "-e", "display notification (item 2 of argv) with title (item 1 of argv)",
                       "-e", "end run", title, body.replacingOccurrences(of: "\n", with: " · ")]
        try? p.run()
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        DispatchQueue.main.async { self.onClick() }
        done()
    }
}

// MARK: - 앱

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static weak var shared: AppDelegate?
    var pet: Pet!
    var statusItem: NSStatusItem!
    var headlineItem: NSMenuItem!
    var muteItem: NSMenuItem!
    var timer: Timer?
    var lastTick = CACurrentMediaTime()

    let detector = Detector()
    let queue = DispatchQueue(label: "devmon.collect", qos: .utility)
    var collecting = false
    var lastReport: Report?
    var snapshot: Snapshot?
    var cpuHistory: [Double] = []
    var statusPanel: StatusPanel!
    let notifier = Notifier()
    var notifyItem: NSMenuItem!
    var muteUntil: Date?
    var muted: Bool { (muteUntil ?? .distantPast) > Date() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "🖥"
        let menu = NSMenu()
        menu.delegate = self
        headlineItem = NSMenuItem(title: "살펴보는 중…", action: nil, keyEquivalent: "")
        headlineItem.isEnabled = false
        menu.addItem(headlineItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "상태 보기", action: #selector(showPanelFromMenu), keyEquivalent: "p"))
        menu.addItem(NSMenuItem(title: "대시보드 보기", action: #selector(openDashboard), keyEquivalent: "d"))
        muteItem = NSMenuItem(title: "", action: #selector(toggleMute), keyEquivalent: "m")
        menu.addItem(muteItem)
        notifyItem = NSMenuItem(title: "알림 받기", action: #selector(toggleNotify), keyEquivalent: "")
        menu.addItem(notifyItem)
        menu.addItem(NSMenuItem(title: "불러오기", action: #selector(summon), keyEquivalent: "s"))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        for item in menu.items where item.action != nil && item.action != #selector(NSApplication.terminate(_:)) { item.target = self }
        statusItem.menu = menu

        let vf = (NSScreen.main ?? NSScreen.screens[0])
        let a = Pet.area(of: vf)
        pet = Pet(at: CGPoint(x: .random(in: a.minX...a.maxX), y: a.minY))
        pet.enter(.idle, duration: 1.2)
        pet.sparkleBurst()

        notifier.onClick = { [weak self] in self?.showPanelFromMenu() }
        notifier.setup()
        statusPanel = StatusPanel(above: pet.window.level)
        statusPanel.onDashboard = { [weak self] in self?.openDashboard() }
        statusPanel.onKilled = { [weak self] in
            self?.pet.sparkleBurst()
            // 꺼진 게 바로 반영되게 조금 뒤 다시 수집
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self?.collect() }
        }

        schedule(1 / PetConfig.fps)

        let c = Timer(timeInterval: Config.sampleInterval, repeats: true) { [weak self] _ in self?.collect() }
        c.tolerance = 0.5
        RunLoop.main.add(c, forMode: .common)
        collect()
        if ProcessInfo.processInfo.environment["DEVMON_PANEL"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { self.togglePanel() }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        headlineItem.title = lastReport?.headline ?? "살펴보는 중…"
        muteItem.title = muted ? "경고 다시 켜기" : "경고 \(Int(PetConfig.muteMinutes))분 끄기"
        notifyItem.state = notifier.enabled ? .on : .off
    }

    func tick() {
        let now = CACurrentMediaTime()
        let dt = CGFloat(min(now - lastTick, 0.3))
        lastTick = now
        pet?.update(dt)
        // 펫 상태에 맞춰 타이머 간격 조정
        let want = pet?.frameInterval ?? 0.25
        if abs((timer?.timeInterval ?? 0) - want) > 0.001 { schedule(want) }
    }

    func schedule(_ interval: Double) {
        timer?.invalidate()
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = interval * 0.25        // 타이머 묶음 처리 허용 → 깨어나는 횟수 감소
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// 백그라운드에서 수집·판정 → 메인 스레드에서 펫에 반영. 이전 수집이 안 끝났으면 건너뜀.
    func collect() {
        guard !collecting else { return }
        collecting = true
        queue.async { [weak self] in
            guard let self else { return }
            let procs = Collector.collect()
            let r = self.detector.update(procs)
            let cores = Double(ProcessInfo.processInfo.activeProcessorCount) * 100
            DispatchQueue.main.async {
                self.collecting = false
                self.lastReport = r
                self.cpuHistory.append(procs.reduce(0) { $0 + $1.cpu } / cores)
                if self.cpuHistory.count > 40 { self.cpuHistory.removeFirst(self.cpuHistory.count - 40) }
                self.pendingProcs = procs
                // 패널용 목록은 패널이 열려 있을 때만 만듦
                if self.statusPanel?.isVisible == true {
                    self.snapshot = Snapshot.make(r, procs: procs, history: self.cpuHistory)
                    self.statusPanel.update(self.snapshot!)
                }
                self.pet?.apply(r, muted: self.muted)
                self.notifier.check(r, muted: self.muted)
                self.statusItem.button?.title = self.muted ? "🔕" : ["🖥", "🧹", "⚠️", "🔥"][r.level.rawValue]
            }
        }
    }

    var pendingProcs: [Proc] = []      // 패널을 열 때 바로 보여줄 마지막 수집 결과

    /// 패널 열기/닫기. 열었으면 true.
    @discardableResult
    func togglePanel() -> Bool {
        if statusPanel.isVisible { statusPanel.hide(); return false }
        if let r = lastReport { snapshot = Snapshot.make(r, procs: pendingProcs, history: cpuHistory) }
        statusPanel.show(near: pet.window.frame, snapshot: snapshot)
        return true
    }

    @objc func toggleNotify() { notifier.enabled.toggle() }

    @objc func showPanelFromMenu() {
        if !statusPanel.isVisible { togglePanel() }
    }

    @objc func toggleMute() {
        muteUntil = muted ? nil : Date().addingTimeInterval(PetConfig.muteMinutes * 60)
        if let r = lastReport { pet.apply(r, muted: muted) }
        statusItem.button?.title = muted ? "🔕" : "🖥"
    }

    // MARK: 대시보드 (앱 안의 dashboard.py를 띄우고 브라우저로 염)

    var dashboardProcess: Process?
    static let dashboardPort: UInt16 = 9999

    static func isListening(_ port: UInt16) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        return withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
        }
    }

    @objc func openDashboard() {
        let port = AppDelegate.dashboardPort
        let url = URL(string: "http://127.0.0.1:\(port)")!
        if AppDelegate.isListening(port) { NSWorkspace.shared.open(url); return }
        guard let script = Bundle.main.url(forResource: "dashboard", withExtension: "py") else {
            alert("대시보드 파일(dashboard.py)이 앱 안에 없어요. ./build.sh devmon 으로 다시 빌드해 주세요."); return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = [script.path, "--no-open", "--no-notify", "--idle-exit", "--port", "\(port)"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch {
            alert("python3를 실행할 수 없어요. 터미널에서 xcode-select --install 로 Command Line Tools를 설치해 주세요."); return
        }
        dashboardProcess = p
        // 서버가 뜰 때까지 잠깐 기다렸다가 열기 (메인 스레드 안 막음)
        DispatchQueue.global().async {
            for _ in 0..<30 where !AppDelegate.isListening(port) { Thread.sleep(forTimeInterval: 0.1) }
            DispatchQueue.main.async { NSWorkspace.shared.open(url) }
        }
    }

    func alert(_ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "데브몬"
        a.informativeText = text
        a.runModal()
    }

    func applicationWillTerminate(_ notification: Notification) {
        dashboardProcess?.terminate()
    }

    @objc func summon() {
        let m = NSEvent.mouseLocation
        pet.enter(.walk)
        pet.target = CGPoint(x: m.x - Pet.W / 2, y: min(max(m.y - Pet.baseY - 20, pet.area.minY), pet.area.maxY))
        pet.speed = 160
    }
}

/// 디버그용: `DevMon --render-panel out.png` → 가짜 데이터로 상태 패널을 PNG로 저장
func renderPanel(to path: String) {
    let now = Date().timeIntervalSince1970
    let row = { (pid: Int32, port: [Int]) in GroupRow(pid: pid, ports: port, cpu: 0.4, memMB: 640, etime: "1:02:11") }
    let r = Report(time: now, level: .spike, headline: "🔥 MyApiApplication CPU 312% · PID 51184",
                   spikes: [Spike(pid: 51184, name: "MyApiApplication", kind: .cpuSpike, cpu: 312, memMB: 1800, detail: "", since: now - 40)],
                   dupes: [Group(label: "com.example.OrderApiApplication", name: "OrderApiApplication", reason: "같은 포트 8080을 같이 씀",
                                 procs: [row(52956, [8080]), row(53001, [8080])])],
                   orphans: [Group(label: "ExternalJavacProcess", name: "ExternalJavacProcess", reason: "IDE 빌드가 끝났는데 남은 javac",
                                   procs: (0..<9).map { row(60000 + Int32($0), []) })],
                   samples: 30)
    let top = [TopRow(pid: 51184, name: "MyApiApplication", cpu: 312, memMB: 1800, ports: [8081]),
               TopRow(pid: 701, name: "IntelliJ IDEA", cpu: 24, memMB: 8300, ports: [63342]),
               TopRow(pid: 812, name: "Google Chrome Helper", cpu: 9, memMB: 520, ports: [])]
    let hist: [Double] = (0..<40).map { (i: Int) -> Double in
        let d = Double(i)
        return i < 30 ? 0.08 + 0.03 * sin(d) : 0.32 + 0.02 * (d - 30)
    }
    let s = Snapshot(report: r, topCPU: top, topMem: top.sorted { $0.memMB > $1.memMB }, totalCPU: 345, cpuHistory: hist)
    let p = StatusPanel(above: .floating)
    p.snapshot = s
    p.pending = "p53001"
    p.toast = ("ExternalJavacProcess (PID 59999) 껐어요", true, Date())
    p.render(force: true)
    // 모든 버튼이 다른 글자에 가려지지 않았는지 (가운데를 누르면 그 버튼이 눌리는지)
    let buttons = p.content.subviews.compactMap { $0 as? ActionButton }
    let covered = buttons.filter { p.content.hitTest(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) !== $0 }
    print("버튼 \(buttons.count)개, 가려진 버튼 \(covered.count)개 \(covered.map(\.title))")
    let v = p.content
    let bg = NSView(frame: v.bounds); bg.wantsLayer = true
    bg.layer?.backgroundColor = NSColor(white: 0.13, alpha: 1).cgColor
    bg.appearance = NSAppearance(named: .darkAqua)
    v.removeFromSuperview(); bg.addSubview(v); v.frame.origin = .zero
    let w = NSWindow(contentRect: bg.bounds, styleMask: .borderless, backing: .buffered, defer: false)
    w.appearance = NSAppearance(named: .darkAqua)
    w.contentView = bg
    guard let rep = bg.bitmapImageRepForCachingDisplay(in: bg.bounds) else { return }
    bg.cacheDisplay(in: bg.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
}

/// 디버그용: `DevMon --render out.png` → 상태별 모습을 한 장의 PNG로 저장
func renderPreview(to path: String) {
    func fake(_ level: Level) -> Report {
        let now = Date().timeIntervalSince1970
        let spikes = level == .spike ? [Spike(pid: 51184, name: "MyApiApplication", kind: .cpuSpike, cpu: 312, memMB: 1800,
                                              detail: "", since: now - 180)] : []
        let row = GroupRow(pid: 52956, ports: [8080], cpu: 1, memMB: 600, etime: "1:00:00")
        let dupes = level == .dupe ? [Group(label: "a.OrderApiApplication", name: "OrderApiApplication", reason: "",
                                            procs: [row, row])] : []
        let orph = level == .orphan ? [Group(label: "x", name: "ExternalJavacProcess", reason: "", procs: Array(repeating: row, count: 60))] : []
        return Report(time: now, level: level, headline: "", spikes: spikes, dupes: dupes, orphans: orph, samples: 1)
    }
    // (상태, 레벨, 걸음, 점프 진행, 말풍선, 해결 표정)
    let shots: [(PetState, Level, CGFloat, CGFloat, Bool, Bool)] = [
        (.idle, .ok, 0, -1, true, false), (.walk, .ok, 0, -1, false, false), (.walk, .ok, 1, -1, false, false),
        (.sleep, .ok, 0, -1, false, false), (.alarm, .spike, 0, 0.19, true, false), (.worry, .dupe, 0, -1, true, false),
        (.idle, .orphan, 0, -1, true, false), (.idle, .ok, 0, 0.22, true, true),
    ]
    let sz = PetConfig.windowSize, scale: CGFloat = 2
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(sz.width * CGFloat(shots.count) * scale),
                               pixelsHigh: Int(sz.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let gc = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = gc
    let ctx = gc.cgContext
    ctx.scaleBy(x: scale, y: scale)
    hex(0xDDE6EE).setFill(); ctx.fill(CGRect(x: 0, y: 0, width: sz.width * CGFloat(shots.count), height: sz.height))
    let pet = Pet(at: .zero)
    pet.window.orderOut(nil)
    for (i, (st, lv, step, hop, bub, relief)) in shots.enumerated() {
        pet.state = st; pet.level = lv; pet.report = fake(lv); pet.stepPhase = step; pet.tilt = 0; pet.vel = .zero
        pet.hopT = hop; pet.particles = []; pet.dir = 1; pet.blinking = 0
        pet.clock = 0.08                                 // 경고등 켜진 순간
        pet.reliefTime = relief ? 2 : 0
        pet.bubbleAge = bub ? 1 : .infinity
        if bub { pet.bubbleText = relief ? ("문제 해결!", "휴~ 괜찮아졌어요", .ok) : Words.bubble(for: lv == .ok ? nil : pet.report) }
        pet.bubbleArt = nil
        if st == .alarm {
            pet.spawn(Sprites.sweat, color: hex(0x7EC8FF), scale: 2, at: CGPoint(x: Pet.W / 2 + 30, y: Pet.baseY + 44), vel: .zero, life: 1)
            pet.spawn(Sprites.sweat, color: hex(0x7EC8FF), scale: 2, at: CGPoint(x: Pet.W / 2 - 36, y: Pet.baseY + 38), vel: .zero, life: 1)
        }
        if st == .sleep { pet.spawn(Sprites.zzz, color: hex(0x7A8CA8), scale: 2, at: CGPoint(x: Pet.W / 2 + 24, y: Pet.baseY + 58), vel: .zero, life: 1) }
        ctx.saveGState()
        ctx.translateBy(x: CGFloat(i) * sz.width, y: 0)
        pet.draw(in: CGRect(origin: .zero, size: sz))
        ctx.restoreGState()
    }
    NSGraphicsContext.restoreGraphicsState()
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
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
        Proc(pid: pid, ppid: ppid, uid: me, cpu: cpu, memMB: mem, age: age, args: "",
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

    // 코어 1개 꽉 (무한루프) 갑자기 → 급증
    let d5 = Detector()
    for _ in 0..<20 { r = d5.update([P(500, nil, cpu: 3, name: "loop")], now: t); t += 3 }
    for _ in 0..<3 { r = d5.update([P(500, nil, cpu: 99, name: "loop")], now: t); t += 3 }
    check("평소 3% → 99% 3번 → CPU 급증 (약 9초)", r.spikes.first?.kind == .cpuSpike)

    // 빌드 도구는 순간 800%여도 급증 아님, 10분 넘게 계속이면 경고
    let d6 = Detector()
    for _ in 0..<20 { r = d6.update([P(600, gd, cpu: 2)], now: t); t += 3 }
    for _ in 0..<40 { r = d6.update([P(600, gd, cpu: 800)], now: t); t += 3 }
    check("GradleDaemon 빌드 중 800% 2분 → 경고 없음", r.level == .ok)
    for _ in 0..<165 { r = d6.update([P(600, gd, cpu: 800)], now: t); t += 3 }
    check("GradleDaemon 800% 10분 넘게 → 과부하", r.spikes.first?.kind == .cpuSustained)
    let d7 = Detector()
    for _ in 0..<20 { r = d7.update([P(700, jc, cpu: 2)], now: t); t += 3 }
    for _ in 0..<5 { r = d7.update([P(700, jc, cpu: 250)], now: t); t += 3 }
    check("javac 컴파일 250% → 급증 아님", r.level == .ok)

    // 코어 1개를 5분 넘게 계속 → 과부하 (원래 바빴어도)
    let d8 = Detector()
    for i in 0..<106 { r = d8.update([P(800, nil, cpu: i % 7 == 0 ? 80 : 100, name: "pinned")], now: t); t += 3 }
    check("100% 5분 계속 (가끔 80%) → 과부하", r.spikes.first?.kind == .cpuSustained)

    // 원래 바쁜 프로세스(평소 200%)는 급증 아님, 400%가 1분 넘게 지속되면 과부하
    let d2 = Detector()
    for _ in 0..<20 { r = d2.update([P(200, nil, cpu: 200, name: "ide")], now: t); t += 3 }
    check("원래 200%면 경고 없음", r.level == .ok)
    for _ in 0..<22 { r = d2.update([P(200, nil, cpu: 400, name: "ide")], now: t); t += 3 }
    check("400% 1분 지속 → 과부하", r.spikes.first?.kind == .cpuSustained)

    // 메모리: 1분 사이 +1.5GB → 급증, 17GB → 과다, IDE처럼 원래 9GB는 괜찮음
    let d3 = Detector()
    for i in 0..<21 { r = d3.update([P(300, nil, mem: 500 + Double(i) * 75, name: "leak")], now: t); t += 3 }
    check("1분에 +1.5GB → 메모리 급증", r.spikes.first?.kind == .memSpike)
    for _ in 0..<40 { r = d3.update([P(300, nil, mem: 2000, name: "leak")], now: t); t += 3 }
    check("2분 뒤에도 말풍선은 +1.5GB 유지 (+0MB 아님)", r.spikes.first?.kind == .memSpike && r.headline.contains("+1.5GB"))
    r = Detector().update([P(301, nil, mem: 17000, name: "big")], now: t)
    check("17GB → 메모리 과다", r.spikes.first?.kind == .memHuge)
    check("9GB 꾸준히 → 괜찮음", Detector().update([P(303, nil, mem: 9000, name: "ide")], now: t).level == .ok)
    let d4 = Detector()
    for i in 0..<21 { r = d4.update([P(302, nil, mem: 200 + Double(i) * 100, age: 10, name: "boot")], now: t); t += 3 }
    check("막 뜬 프로세스는 메모리 급증 판정 안 함", r.spikes.isEmpty)

    // kill -9: 1번·자기 자신은 막고, 내 프로세스는 실제로 끔
    check("kill: PID 1 금지", !Killer.canKill(1) && Killer.kill9(1) != nil)
    check("kill: 데브몬 자신 금지", !Killer.canKill(getpid()) && Killer.kill9(getpid()) != nil)
    let victim = Process()
    victim.executableURL = URL(fileURLWithPath: "/bin/sleep")
    victim.arguments = ["60"]
    if (try? victim.run()) != nil {
        let pid = victim.processIdentifier
        check("kill: 내 프로세스는 가능", Killer.canKill(pid))
        check("kill: kill -9 성공", Killer.kill9(pid) == nil)
        victim.waitUntilExit()
        check("kill: 실제로 꺼짐 (SIGKILL)", victim.terminationReason == .uncaughtSignal && victim.terminationStatus == SIGKILL)
        check("kill: 이미 꺼진 PID는 성공 처리", Killer.kill9(pid) == nil)
    } else { check("kill: 테스트용 sleep 실행", false) }

    print(failed == 0 ? "\n전부 통과" : "\n실패 \(failed)개")
    return failed == 0
}

let argv = CommandLine.arguments
if argv.contains("--bench") {   // 수집·판정 1회 비용 측정
    let d = Detector()
    _ = d.update(Collector.collect())
    var tc = 0.0, tu = 0.0
    for _ in 0..<20 {
        let a = CACurrentMediaTime(); let ps = Collector.collect(); let b = CACurrentMediaTime()
        _ = d.update(ps); let c = CACurrentMediaTime()
        tc += b - a; tu += c - b
    }
    let a = CACurrentMediaTime(); let pp = NativeCollector.listenPorts(Collector.collect().map(\.pid)); let b = CACurrentMediaTime()
    print(String(format: "collect %.1fms  update %.1fms  ports %.1fms (%d개 프로세스)", tc / 20 * 1000, tu / 20 * 1000, (b - a) * 1000, pp.count))
    exit(0)
}
if argv.contains("--procs") { procsMode(); exit(0) }
if argv.contains("--selftest") { exit(selfTest() ? 0 : 1) }
if argv.contains("--dump") {
    let n = argv.firstIndex(of: "--samples").flatMap { argv.indices.contains($0 + 1) ? Int(argv[$0 + 1]) : nil } ?? 1
    dumpMode(samples: n)
    exit(0)
}

if let i = argv.firstIndex(of: "--render-panel"), i + 1 < argv.count {
    _ = NSApplication.shared
    renderPanel(to: argv[i + 1])
    exit(0)
}
if let i = argv.firstIndex(of: "--render"), i + 1 < argv.count {
    _ = NSApplication.shared
    renderPreview(to: argv[i + 1])
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)   // Dock 아이콘 없이 메뉴바에만
app.run()
