import Foundation
import AppKit
import Darwin

let MP_VERSION = "1.0.0"

// MARK: - Errors / replies

struct Fail: Error {
    let reason: String
    var hint: String?
    var extra: [String: Any]
    init(_ reason: String, hint: String? = nil, next: [String: Any]? = nil, extra: [String: Any] = [:]) {
        self.reason = reason; self.hint = hint; self.extra = extra
        if let n = next { self.extra["next_call"] = n }   // copy-pasteable suggested call for weaker models
    }
}

struct Reply {
    var json: [String: Any]
    var lines: [String] = []
    var images: [(Data, String)] = []
    init(_ json: [String: Any], lines: [String] = [], images: [(Data, String)] = []) {
        var j = json
        if j["ok"] == nil { j["ok"] = true }
        self.json = j; self.lines = lines; self.images = images
    }
    var isError: Bool { (json["ok"] as? Bool) == false }
    var text: String {
        var s = toJSONString(json)
        if !lines.isEmpty { s += "\n" + lines.joined(separator: "\n") }
        return s
    }
}

func logErr(_ s: String) {
    FileHandle.standardError.write((s + "\n").data(using: .utf8)!)
}

// MARK: - JSON

func ri(_ x: CGFloat) -> Int { x.isFinite ? Int(x.rounded()) : 0 }

func jsonClean(_ v: Any) -> Any {
    let m = Mirror(reflecting: v)
    if m.displayStyle == .optional {
        if let c = m.children.first { return jsonClean(c.value) }
        return NSNull()
    }
    switch v {
    case is NSNull: return v
    case let s as String: return s
    case let n as NSNumber where !(type(of: v) is Bool.Type) && !(v is Int) && !(v is Double): return n
    case let b as Bool: return b
    case let i as Int: return i
    case let i as Int32: return Int(i)
    case let u as UInt32: return Int(u)
    case let u as UInt: return Int(u)
    case let d as Double: return d.isFinite ? (d * 1000).rounded() / 1000 : NSNull()
    case let f as Float: return Double(f).isFinite ? (Double(f) * 1000).rounded() / 1000 : NSNull()
    case let f as CGFloat: return Double(f).isFinite ? (Double(f) * 1000).rounded() / 1000 : NSNull()
    case let p as CGPoint: return ["x": ri(p.x), "y": ri(p.y)]
    case let s as CGSize: return ["w": ri(s.width), "h": ri(s.height)]
    case let r as CGRect: return ["x": ri(r.minX), "y": ri(r.minY), "w": ri(r.width), "h": ri(r.height)]
    case let d as [String: Any]:
        var o = [String: Any]()
        for (k, x) in d { o[k] = jsonClean(x) }
        return o
    case let a as [Any]: return a.map(jsonClean)
    case let n as NSNumber: return n
    default: return String(describing: v)
    }
}

func toJSONString(_ v: Any) -> String {
    let c = jsonClean(v)
    guard JSONSerialization.isValidJSONObject(c),
          let d = try? JSONSerialization.data(withJSONObject: c, options: [.sortedKeys, .withoutEscapingSlashes]),
          let s = String(data: d, encoding: .utf8) else { return "\(c)" }
    return s
}

func rectStr(_ r: CGRect?) -> String {
    guard let r = r else { return "@(?)" }
    return "@(\(ri(r.minX)),\(ri(r.minY)) \(ri(r.width))x\(ri(r.height)))"
}

func isCFBool(_ v: Any) -> Bool {
    guard let n = v as? NSNumber else { return false }
    return CFGetTypeID(n) == CFBooleanGetTypeID()
}

// MARK: - Args

struct Args {
    let d: [String: Any]
    init(_ d: [String: Any]) { self.d = d }
    func has(_ k: String) -> Bool { if let v = d[k] { return !(v is NSNull) }; return false }
    func str(_ k: String) -> String? {
        if let s = d[k] as? String { let t = s.trimmingCharacters(in: .whitespacesAndNewlines); return t.isEmpty ? nil : s }
        if let n = d[k] as? NSNumber, !isCFBool(n) { return n.stringValue }
        return nil
    }
    func rawStr(_ k: String) -> String? { d[k] as? String }
    func num(_ k: String) -> Double? {
        if let n = d[k] as? NSNumber { return isCFBool(n) ? nil : n.doubleValue }
        if let s = d[k] as? String { return Double(s.trimmingCharacters(in: .whitespaces)) }
        return nil
    }
    func int(_ k: String) -> Int? { num(k).map { Int($0) } }
    func bool(_ k: String) -> Bool? {
        if let b = d[k] as? Bool { return b }
        if let n = d[k] as? NSNumber { return n.boolValue }
        if let s = d[k] as? String { return ["true", "1", "yes", "on", "y"].contains(s.lowercased()) }
        return nil
    }
    func bool(_ k: String, _ def: Bool) -> Bool { bool(k) ?? def }
    func strList(_ k: String) -> [String]? {
        if let a = d[k] as? [Any] { return a.map { "\($0)" } }
        if let s = str(k) { return [s] }
        return nil
    }
    func obj(_ k: String) -> [String: Any]? { d[k] as? [String: Any] }
}

// MARK: - Timing / processes

func sleepS(_ s: Double) { if s > 0 { usleep(useconds_t(s * 1_000_000)) } }

@discardableResult
func waitUntil(_ timeout: Double, interval: Double = 0.1, _ cond: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    repeat {
        if cond() { return true }
        sleepS(interval)
    } while Date() < end
    return cond()
}

struct ProcResult { let status: Int32; let out: String; let err: String; let timedOut: Bool }

func runProc(_ path: String, _ args: [String], timeout: Double) -> ProcResult {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let o = Pipe(), e = Pipe()
    p.standardOutput = o; p.standardError = e; p.standardInput = FileHandle.nullDevice
    let done = DispatchSemaphore(value: 0)
    p.terminationHandler = { _ in done.signal() }
    do { try p.run() } catch { return ProcResult(status: -1, out: "", err: "\(error)", timedOut: false) }
    var outData = Data(), errData = Data()
    let g = DispatchGroup()
    g.enter(); DispatchQueue.global().async { outData = o.fileHandleForReading.readDataToEndOfFile(); g.leave() }
    g.enter(); DispatchQueue.global().async { errData = e.fileHandleForReading.readDataToEndOfFile(); g.leave() }
    var to = false
    if done.wait(timeout: .now() + timeout) == .timedOut {
        to = true
        p.terminate()
        if done.wait(timeout: .now() + 1) == .timedOut {
            kill(p.processIdentifier, SIGKILL)
            _ = done.wait(timeout: .now() + 1)
        }
    }
    _ = g.wait(timeout: .now() + 2)
    return ProcResult(status: to ? -9 : p.terminationStatus,
                      out: String(data: outData, encoding: .utf8) ?? "",
                      err: String(data: errData, encoding: .utf8) ?? "",
                      timedOut: to)
}

/// Run a block on the main thread synchronously (safe if already on main).
func onMain<T>(_ f: () -> T) -> T {
    if Thread.isMainThread { return f() }
    return DispatchQueue.main.sync(execute: f)
}

// MARK: - Process ancestry (who owns TCC permissions)

func parentPid(_ pid: pid_t) -> pid_t? {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
    let pp = info.kp_eproc.e_ppid
    return pp > 0 ? pp : nil
}

func pidPath(_ pid: pid_t) -> String? {
    var buf = [CChar](repeating: 0, count: 4096)
    let n = proc_pidpath(pid, &buf, UInt32(buf.count))
    return n > 0 ? String(cString: buf) : nil
}

/// Outermost .app bundle among this process's ancestors (the app macOS charges permissions to).
func responsibleApp() -> (name: String, path: String)? {
    var pid: pid_t? = getpid()
    var found: String?
    var hops = 0
    while let p = pid, p > 1, hops < 40 {
        if let path = pidPath(p), let r = path.range(of: ".app/") {
            found = String(path[..<r.lowerBound]) + ".app"
        }
        pid = parentPid(p); hops += 1
    }
    guard let f = found else { return nil }
    return ((f as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: ""), f)
}

/// Live check (NSRunningApplication.isTerminated is a cached KVO value; guard pid > 0 so kill(-1, 0) never broadcasts).
func procAlive(_ pid: pid_t) -> Bool {
    guard pid > 0 else { return false }
    if kill(pid, 0) == 0 { return true }
    return errno == EPERM
}

// MARK: - Text normalisation

private let negations = ["don't ", "do not ", "dont ", "dontsave", "donotsave", "not ", "no ", "never ", "不要", "不", "別", "勿", "無需", "取消"]

func norm(_ s: String) -> String {
    if s.isEmpty { return "" }
    var out = String(); out.reserveCapacity(s.count)
    var inSpace = true, dots = 0
    for scalar in s.lowercased().unicodeScalars {
        if scalar == "." { dots += 1; continue }
        if dots > 0 {
            if dots < 3 { for _ in 0..<dots { out.append(".") }; inSpace = false }
            dots = 0
        }
        switch scalar {
        case "\u{2026}": continue
        case " ", "\t", "\n", "\r", "\u{00a0}", "\u{3000}":
            if !inSpace { out.append(" "); inSpace = true }
        case "\u{2018}", "\u{2019}", "\u{ff07}": out.append("'"); inSpace = false
        case "\u{201c}", "\u{201d}": out.append("\""); inSpace = false
        case "：": out.append(":"); inSpace = false
        case "（": out.append("("); inSpace = false
        case "）": out.append(")"); inSpace = false
        default: out.unicodeScalars.append(scalar); inSpace = false
        }
    }
    if dots > 0 && dots < 3 { for _ in 0..<dots { out.append(".") }; inSpace = false }
    if inSpace && !out.isEmpty { out.removeLast() }
    return out
}

func matchScoreNorm(_ hay: String?, _ n: String) -> Int {
    guard !n.isEmpty, let h0 = hay, !h0.isEmpty else { return 0 }
    let h = norm(h0)
    if h.isEmpty { return 0 }
    if h == n { return 3 }
    // never let "Save" match "Don't Save"/"Don’t Save" or 「儲存」 match 「不儲存」 unless asked for the negative form
    let hNeg = negations.contains(where: { h.hasPrefix($0) }) && !h.hasPrefix("不透明")
    if hNeg && !negations.contains(where: { n.hasPrefix($0) }) { return 0 }
    if h.hasPrefix(n) { return 2 }
    if h.contains(n) { return 1 }
    return 0
}

/// 3 = exact, 2 = prefix, 1 = contains, 0 = no match
func matchScore(_ hay: String?, _ needle: String) -> Int {
    matchScoreNorm(hay, norm(needle))
}

func tmpFile(_ ext: String) -> String {
    let dir = NSTemporaryDirectory() + "mac-pilot"
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    // prune old files (> 1h)
    if let items = try? FileManager.default.contentsOfDirectory(atPath: dir) {
        let cutoff = Date().addingTimeInterval(-3600)
        for it in items {
            let p = dir + "/" + it
            if let a = try? FileManager.default.attributesOfItem(atPath: p), let m = a[.modificationDate] as? Date, m < cutoff {
                try? FileManager.default.removeItem(atPath: p)
            }
        }
    }
    return dir + "/" + UUID().uuidString.prefix(8) + "." + ext
}
