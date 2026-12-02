import Foundation
import AppKit
import ApplicationServices

@_silgen_name("_AXUIElementGetWindow")
func _AXUIElementGetWindow(_ element: AXUIElement, _ wid: UnsafeMutablePointer<CGWindowID>) -> AXError

enum AX {
    static let messagingTimeout: Float = 2.0

    static func app(_ pid: pid_t) -> AXUIElement {
        let e = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(e, messagingTimeout)
        return e
    }
    static let system: AXUIElement = {
        let e = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(e, messagingTimeout)
        return e
    }()

    static func attrE(_ el: AXUIElement, _ a: String) -> (CFTypeRef?, AXError) {
        var v: CFTypeRef?
        let e = AXUIElementCopyAttributeValue(el, a as CFString, &v)
        return (e == .success ? v : nil, e)
    }
    static func attr(_ el: AXUIElement, _ a: String) -> CFTypeRef? { attrE(el, a).0 }
    static func str(_ el: AXUIElement, _ a: String) -> String? { attr(el, a) as? String }
    static func bool(_ el: AXUIElement, _ a: String) -> Bool? { (attr(el, a) as? NSNumber)?.boolValue }
    static func element(_ el: AXUIElement, _ a: String) -> AXUIElement? {
        guard let v = attr(el, a), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }
    static func elements(_ el: AXUIElement, _ a: String) -> [AXUIElement] {
        guard let v = attr(el, a), CFGetTypeID(v) == CFArrayGetTypeID() else { return [] }
        return (v as! [AnyObject]).compactMap { o in
            CFGetTypeID(o) == AXUIElementGetTypeID() ? (o as! AXUIElement) : nil
        }
    }
    static func children(_ el: AXUIElement) -> [AXUIElement] { elements(el, "AXChildren") }

    static func point(_ v: CFTypeRef?) -> CGPoint? {
        guard let v = v, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(v as! AXValue, .cgPoint, &p) ? p : nil
    }
    static func size(_ v: CFTypeRef?) -> CGSize? {
        guard let v = v, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(v as! AXValue, .cgSize, &s) ? s : nil
    }
    static func frame(_ el: AXUIElement) -> CGRect? {
        guard let p = point(attr(el, "AXPosition")), let s = size(attr(el, "AXSize")) else { return nil }
        return CGRect(origin: p, size: s)
    }
    static func pid(_ el: AXUIElement) -> pid_t? {
        var p: pid_t = 0
        return AXUIElementGetPid(el, &p) == .success ? p : nil
    }
    static func windowID(_ el: AXUIElement) -> CGWindowID? {
        var w: CGWindowID = 0
        return _AXUIElementGetWindow(el, &w) == .success && w != 0 ? w : nil
    }
    static func actions(_ el: AXUIElement) -> [String] {
        var arr: CFArray?
        guard AXUIElementCopyActionNames(el, &arr) == .success, let a = arr as? [String] else { return [] }
        return a
    }
    static func settable(_ el: AXUIElement, _ a: String) -> Bool {
        var b: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(el, a as CFString, &b) == .success && b.boolValue
    }
    @discardableResult
    static func set(_ el: AXUIElement, _ a: String, _ v: CFTypeRef) -> AXError {
        AXUIElementSetAttributeValue(el, a as CFString, v)
    }
    static func setBool(_ el: AXUIElement, _ a: String, _ b: Bool) -> AXError {
        set(el, a, (b ? kCFBooleanTrue : kCFBooleanFalse)!)
    }
    static func setPoint(_ el: AXUIElement, _ a: String, _ p: CGPoint) -> AXError {
        var pp = p
        return set(el, a, AXValueCreate(.cgPoint, &pp)!)
    }
    static func setSize(_ el: AXUIElement, _ a: String, _ s: CGSize) -> AXError {
        var ss = s
        return set(el, a, AXValueCreate(.cgSize, &ss)!)
    }
    @discardableResult
    static func perform(_ el: AXUIElement, _ action: String) -> AXError {
        AXUIElementPerformAction(el, action as CFString)
    }
    static func isAlive(_ el: AXUIElement) -> Bool {
        let (_, e) = attrE(el, "AXRole")
        return e != .invalidUIElement && e != .cannotComplete
    }

    static func multi(_ el: AXUIElement, _ names: [String]) -> [String: CFTypeRef] {
        var out: CFArray?
        var dict = [String: CFTypeRef]()
        let err = AXUIElementCopyMultipleAttributeValues(el, names as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &out)
        if err == .success, let arr = out as? [AnyObject], arr.count == names.count {
            for (i, v) in arr.enumerated() {
                if CFGetTypeID(v) == AXValueGetTypeID() && AXValueGetType(v as! AXValue) == .axError { continue }
                if v is NSNull { continue }
                dict[names[i]] = v
            }
        } else {
            for n in names { if let v = attr(el, n) { dict[n] = v } }
        }
        return dict
    }

    static func errText(_ e: AXError) -> String {
        switch e {
        case .success: return "success"
        case .failure: return "generic failure (the app refused the request)"
        case .illegalArgument: return "illegal argument"
        case .invalidUIElement: return "element no longer exists (UI changed) — run observe again"
        case .invalidUIElementObserver: return "invalid observer"
        case .cannotComplete: return "app did not respond in time (busy or showing a modal)"
        case .attributeUnsupported: return "attribute not supported by this element"
        case .actionUnsupported: return "action not supported by this element"
        case .notificationUnsupported: return "notification unsupported"
        case .notImplemented: return "app does not implement accessibility for this"
        case .notificationAlreadyRegistered: return "already registered"
        case .notificationNotRegistered: return "not registered"
        case .apiDisabled: return "Accessibility permission is not granted to the host app"
        case .noValue: return "no value"
        case .parameterizedAttributeUnsupported: return "parameterized attribute unsupported"
        case .notEnoughPrecision: return "not enough precision"
        @unknown default: return "AXError \(e.rawValue)"
        }
    }

    static func valueString(_ v: CFTypeRef?) -> String? {
        guard let v = v else { return nil }
        if let s = v as? String { return s }
        if CFGetTypeID(v) == CFBooleanGetTypeID() { return (v as! NSNumber).boolValue ? "1" : "0" }
        if let n = v as? NSNumber { return n.stringValue }
        if let u = v as? URL { return u.absoluteString }
        if let a = v as? NSAttributedString { return a.string }
        return nil
    }
}

// MARK: - Node description

struct Node {
    let el: AXUIElement
    let role: String
    let subrole: String?
    var label: String
    let value: String?
    let frame: CGRect?
    let enabled: Bool
    let focused: Bool
    let selected: Bool
    let identifier: String?
    let depth: Int
    var interactive: Bool
}

let interactiveRoles: Set<String> = [
    "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXComboBox",
    "AXTextField", "AXTextArea", "AXSecureTextField", "AXSearchField", "AXSlider", "AXIncrementor",
    "AXLink", "AXDisclosureTriangle", "AXMenuItem", "AXMenuBarItem", "AXColorWell", "AXDateField",
    "AXTimeField", "AXStepper", "AXSwitch", "AXTab", "AXRow", "AXCell", "AXDockItem", "AXToggle"
]
let maybeInteractiveRoles: Set<String> = ["AXGroup", "AXImage", "AXUnknown", "AXGenericElement", "AXListItem"]
let skipSubtreeRoles: Set<String> = ["AXScrollBar", "AXGrowArea", "AXMenuBar"]

let nodeAttrs = ["AXRole", "AXSubrole", "AXTitle", "AXDescription", "AXValue", "AXIdentifier", "AXEnabled",
                 "AXFocused", "AXPosition", "AXSize", "AXChildren", "AXHelp", "AXPlaceholderValue", "AXSelected"]

func makeNode(_ el: AXUIElement, depth: Int, wantActions: Bool = true) -> (Node, [AXUIElement]) {
    let m = AX.multi(el, nodeAttrs)
    let role = (m["AXRole"] as? String) ?? "AXUnknown"
    let sub = m["AXSubrole"] as? String
    let title = (m["AXTitle"] as? String) ?? ""
    let desc = (m["AXDescription"] as? String) ?? ""
    let val = AX.valueString(m["AXValue"])
    let ph = (m["AXPlaceholderValue"] as? String) ?? ""
    let help = (m["AXHelp"] as? String) ?? ""
    var label = !title.isEmpty ? title : (!desc.isEmpty ? desc : "")
    if label.isEmpty, role == "AXStaticText" || role == "AXHeading", let v = val { label = v }
    if label.isEmpty && !ph.isEmpty { label = ph }
    if label.isEmpty && !help.isEmpty { label = help }
    if label.isEmpty, let sr = sub, let chrome = ["AXCloseButton": "close", "AXMinimizeButton": "minimize", "AXZoomButton": "zoom", "AXFullScreenButton": "full screen"][sr] {
        label = chrome
    }
    var frame: CGRect?
    if let p = AX.point(m["AXPosition"]), let s = AX.size(m["AXSize"]) { frame = CGRect(origin: p, size: s) }
    let kids: [AXUIElement] = {
        guard let v = m["AXChildren"], CFGetTypeID(v) == CFArrayGetTypeID() else { return [] }
        return (v as! [AnyObject]).compactMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil }
    }()
    var interactive = interactiveRoles.contains(role) || (sub.map { interactiveRoles.contains($0) } ?? false)
    if wantActions && !interactive && maybeInteractiveRoles.contains(role) {
        let acts = AX.actions(el)
        if acts.contains(where: { $0 == "AXPress" || $0 == "AXConfirm" || $0 == "AXPick" || $0 == "AXOpen" }) {
            interactive = true
        }
    }
    let n = Node(el: el, role: role, subrole: sub, label: label,
                 value: (role == "AXStaticText" && val == label) ? nil : val,
                 frame: frame, enabled: (m["AXEnabled"] as? NSNumber)?.boolValue ?? true,
                 focused: (m["AXFocused"] as? NSNumber)?.boolValue ?? false,
                 selected: (m["AXSelected"] as? NSNumber)?.boolValue ?? false,
                 identifier: m["AXIdentifier"] as? String, depth: depth, interactive: interactive)
    return (n, kids)
}

/// Look a few levels down for a text label (icon buttons, table rows…)
func deepLabel(_ el: AXUIElement, maxDepth: Int = 3) -> String? {
    var stack: [(AXUIElement, Int)] = AX.children(el).map { ($0, 1) }
    var visited = 0
    while !stack.isEmpty && visited < 40 {
        let (e, d) = stack.removeFirst(); visited += 1
        let m = AX.multi(e, ["AXRole", "AXTitle", "AXValue", "AXDescription"])
        for k in ["AXTitle", "AXDescription", "AXValue"] {
            if let s = m[k] as? String, !s.trimmingCharacters(in: .whitespaces).isEmpty { return s }
        }
        if d < maxDepth { stack.append(contentsOf: AX.children(e).map { ($0, d + 1) }) }
    }
    return nil
}

/// Text label sitting next to a control in the same row (System Settings style: "Label ........ [switch]").
func siblingLabel(_ el: AXUIElement) -> String? {
    guard let parent = AX.element(el, "AXParent"), let myF = AX.frame(el) else { return nil }
    var best: (String, CGFloat)?
    for c in AX.children(parent) where !CFEqual(c, el) {
        let m = AX.multi(c, ["AXRole", "AXValue", "AXTitle", "AXPosition", "AXSize"])
        guard (m["AXRole"] as? String) == "AXStaticText" else { continue }
        let t = ((m["AXValue"] as? String) ?? (m["AXTitle"] as? String) ?? "").trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, let p = AX.point(m["AXPosition"]), let sz = AX.size(m["AXSize"]) else { continue }
        let f = CGRect(origin: p, size: sz)
        // same row (vertical overlap) and to the left, or directly above
        let sameRow = f.maxY > myF.minY - 4 && f.minY < myF.maxY + 4 && f.maxX <= myF.minX + 4
        let above = f.maxY <= myF.minY + 2 && myF.minY - f.maxY < 24 && abs(f.minX - myF.minX) < 40
        guard sameRow || above else { continue }
        let dist = sameRow ? myF.minX - f.maxX : 1000 + (myF.minY - f.maxY)
        if best == nil || dist < best!.1 { best = (t, dist) }
    }
    return best?.0
}

/// Drop AXRow/AXCell wrappers whose label is repeated by a control inside them (saves tokens, avoids duplicate ids).
func dedupeWrappers(_ nodes: [Node]) -> [Node] {
    let normed = nodes.map { norm($0.label) }
    let inner = nodes.indices.filter { nodes[$0].role != "AXRow" && nodes[$0].role != "AXCell" }
    let cells = nodes.indices.filter { nodes[$0].role == "AXCell" }
    return nodes.indices.compactMap { idx in
        let n = nodes[idx]
        guard n.role == "AXRow" || n.role == "AXCell", let f = n.frame else { return n }
        let box = f.insetBy(dx: -2, dy: -2)
        let nl = normed[idx]
        if inner.contains(where: { j in nodes[j].frame.map { box.contains($0) } == true && (nl.isEmpty || normed[j] == nl) }) { return nil }
        if n.role == "AXRow", cells.contains(where: { j in normed[j] == nl && nodes[j].frame.map { box.contains($0) } == true }) { return nil }
        return n
    }
}

struct WalkResult { var nodes: [Node]; var visited: Int; var truncated: Bool; var truncReason: String? }

private let stateValueRoles: Set<String> = ["AXCheckBox", "AXSwitch", "AXRadioButton", "AXPopUpButton", "AXSlider", "AXComboBox", "AXTextField", "AXTextArea", "AXIncrementor"]

func walkTree(_ root: AXUIElement, maxDepth: Int, maxNodes: Int = 8000, timeBudget: Double = 6,
              clip: CGRect? = nil, wantActions: Bool = true, resolveLabels: Bool = true,
              keep: (Node) -> Bool, stopAfter: Int = Int.max) -> WalkResult {
    var res = WalkResult(nodes: [], visited: 0, truncated: false, truncReason: nil)
    let deadline = Date().addingTimeInterval(timeBudget)
    var stack: [(AXUIElement, Int)] = [(root, 0)]
    while let (el, d) = stack.popLast() {
        if res.visited >= maxNodes { res.truncated = true; res.truncReason = "node budget \(maxNodes)"; break }
        if Date() > deadline { res.truncated = true; res.truncReason = "time budget \(timeBudget)s"; break }
        res.visited += 1
        var (n, kids) = makeNode(el, depth: d, wantActions: wantActions)
        var visible = true
        if let c = clip, let f = n.frame {
            // zero-size elements are scrolled-out/virtualised rows: check before expensive deepLabel/siblingLabel IPCs
            visible = (f.width >= 1 || f.height >= 1) && f.intersects(c)
        }
        if visible && resolveLabels && n.interactive && n.label.isEmpty {
            if n.value == nil || stateValueRoles.contains(n.role) {
                if let dl = (n.value == nil ? deepLabel(el) : nil) ?? siblingLabel(el) { n.label = dl }
                else if maybeInteractiveRoles.contains(n.role) { n.interactive = false }   // unlabeled pressable groups are noise
            }
        }
        if visible && keep(n) {
            res.nodes.append(n)
            if res.nodes.count >= stopAfter { res.truncated = true; res.truncReason = "element limit \(stopAfter)"; break }
        }
        if d < maxDepth && !skipSubtreeRoles.contains(n.role) {
            for k in kids.reversed() { stack.append((k, d + 1)) }
        } else if d >= maxDepth && !kids.isEmpty {
            res.truncated = true; res.truncReason = res.truncReason ?? "max_depth \(maxDepth)"
        }
    }
    return res
}

// MARK: - Element registry (ids handed to the model)

enum Target {
    case ax(AXUIElement, pid_t)
    case rect(CGRect, pid_t?, String)
}

final class Registry {
    static let shared = Registry()
    private var items: [String: Target] = [:]
    private var order: [String] = []
    private var counter = 0
    func add(_ t: Target, prefix: String = "e") -> String {
        counter += 1
        let id = "\(prefix)\(counter)"
        items[id] = t; order.append(id)
        if order.count > 30000 {
            for k in order.prefix(10000) { items.removeValue(forKey: k) }
            order.removeFirst(10000)
        }
        return id
    }
    func get(_ id: String) -> Target? { items[id.trimmingCharacters(in: .whitespaces)] }
}

func shortRole(_ n: Node) -> String {
    let r = n.subrole.flatMap { ["AXSecureTextField", "AXSearchField", "AXSwitch", "AXTabButton", "AXToggle"].contains($0) ? $0 : nil } ?? n.role
    return r.hasPrefix("AX") ? String(r.dropFirst(2)) : r
}

func nodeLine(_ id: String, _ n: Node, indent: Bool = false, coords: Bool = true) -> String {
    var s = indent ? String(repeating: "  ", count: min(n.depth, 20)) : ""
    s += "\(id) \(shortRole(n))"
    s += " \"\(n.label.replacingOccurrences(of: "\n", with: " ").prefix(80))\""
    if let v = n.value, !v.isEmpty, v != n.label {
        let secure = n.subrole == "AXSecureTextField"
        s += " val=\"\(secure ? "•••" : String(v.replacingOccurrences(of: "\n", with: "⏎").prefix(80)))\""
    }
    if coords { s += " " + rectStr(n.frame) }
    if !n.enabled { s += " disabled" }
    if n.focused { s += " focused" }
    if n.selected { s += " selected" }
    if let i = n.identifier, !i.isEmpty, i.count < 40 { s += " id=\(i)" }
    return s
}

func nodeDict(_ n: Node) -> [String: Any] {
    var d: [String: Any] = ["role": n.role, "label": n.label]
    if let s = n.subrole { d["subrole"] = s }
    if let v = n.value { d["value"] = String(v.prefix(200)) }
    if let f = n.frame { d["frame"] = f }
    if !n.enabled { d["enabled"] = false }
    return d
}

// MARK: - Apps

func appName(_ a: NSRunningApplication) -> String {
    a.localizedName ?? a.bundleURL?.deletingPathExtension().lastPathComponent ?? "pid \(a.processIdentifier)"
}

func appInfo(_ a: NSRunningApplication) -> [String: Any] {
    ["name": appName(a), "pid": Int(a.processIdentifier), "bundle_id": a.bundleIdentifier ?? ""]
}

func findRunningApp(_ spec0: String) -> NSRunningApplication? {
    let spec = spec0.trimmingCharacters(in: .whitespaces)
    if let pid = Int32(spec), pid > 0, let a = NSRunningApplication(processIdentifier: pid), !a.isTerminated { return a }
    var s = spec.lowercased()
    if s.hasSuffix(".app") { s = String(s.dropLast(4)) }
    if s.hasPrefix("/") { s = ((s as NSString).lastPathComponent as NSString).deletingPathExtension }
    let all = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated && $0.processIdentifier > 0 }
    let regular = all.filter { $0.activationPolicy == .regular }
    func keys(_ a: NSRunningApplication) -> [String] {
        [a.bundleIdentifier?.lowercased(), a.localizedName?.lowercased(),
         a.bundleURL?.deletingPathExtension().lastPathComponent.lowercased(),
         a.executableURL?.lastPathComponent.lowercased()].compactMap { $0 }
    }
    for pool in [regular, all] {
        if let a = pool.first(where: { keys($0).contains(s) }) { return a }
    }
    for pool in [regular, all] {
        if let a = pool.first(where: { ($0.localizedName?.lowercased().contains(s) ?? false) }) { return a }
    }
    // NSWorkspace's list is refreshed asynchronously; a just-launched app may be missing. Scan live processes.
    let known = Set(all.map { $0.processIdentifier })
    for a in liveAppProcesses() where !known.contains(a.processIdentifier) {
        if keys(a).contains(s) || (a.localizedName?.lowercased().contains(s) ?? false) { return a }
    }
    return nil
}

func liveAppProcesses() -> [NSRunningApplication] {
    var pids = [pid_t](repeating: 0, count: 4096)
    let n = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
    var out: [NSRunningApplication] = []
    for p in pids.prefix(max(0, n)) where p > 0 {
        guard let path = pidPath(p), path.contains(".app/Contents/MacOS/"),
              let a = NSRunningApplication(processIdentifier: p), a.processIdentifier > 0, !a.isTerminated else { continue }
        out.append(a)
    }
    return out
}

func frontmostPid() -> pid_t? {
    if let el = AX.element(AX.system, "AXFocusedApplication"), let p = AX.pid(el) { return p }
    return NSWorkspace.shared.frontmostApplication?.processIdentifier
}

func requireApp(_ spec: String?) throws -> NSRunningApplication {
    if let s = spec {
        if let a = findRunningApp(s) { return a }
        throw Fail("app '\(s)' is not running", hint: "launch it first", next: ["tool": "app", "args": ["action": "launch", "app": s]])
    }
    if let p = frontmostPid(), let a = NSRunningApplication(processIdentifier: p) { return a }
    throw Fail("no frontmost app could be determined")
}

func findAppURL(_ spec0: String) -> URL? {
    let spec = spec0.trimmingCharacters(in: .whitespaces)
    if spec.hasPrefix("/") || spec.hasPrefix("~") {
        let p = (spec as NSString).expandingTildeInPath
        if FileManager.default.fileExists(atPath: p) { return URL(fileURLWithPath: p) }
    }
    if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: spec) { return u }
    var s = spec.lowercased()
    if s.hasSuffix(".app") { s = String(s.dropLast(4)) }
    let dirs = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities",
                NSHomeDirectory() + "/Applications", "/System/Library/CoreServices"]
    var contains: URL?
    for d in dirs {
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: d) else { continue }
        for it in items where it.hasSuffix(".app") {
            let p = d + "/" + it
            let fsName = String(it.dropLast(4)).lowercased()
            let disp = FileManager.default.displayName(atPath: p).lowercased().replacingOccurrences(of: ".app", with: "")
            if fsName == s || disp == s { return URL(fileURLWithPath: p) }
            if contains == nil && (disp.contains(s) || fsName.contains(s)) && s.count >= 3 { contains = URL(fileURLWithPath: p) }
        }
    }
    let q = "kMDItemContentType == \"com.apple.application-bundle\" && (kMDItemDisplayName == \"\(spec)\"c || kMDItemFSName == \"\(spec).app\"c)"
    let r = runProc("/usr/bin/mdfind", [q], timeout: 5)
    if let first = r.out.split(separator: "\n").first, !first.isEmpty { return URL(fileURLWithPath: String(first)) }
    return contains
}

// MARK: - Activation (multi-strategy, verified)

func isFront(_ pid: pid_t) -> Bool { frontmostPid() == pid }

/// Hidden state read through AX (NSRunningApplication.isHidden is a cached KVO value and can be stale).
func isHidden(_ app: NSRunningApplication) -> Bool {
    AX.bool(AX.app(app.processIdentifier), "AXHidden") ?? app.isHidden
}

@discardableResult
func setHidden(_ app: NSRunningApplication, _ hide: Bool) -> Bool {
    _ = hide ? app.hide() : app.unhide()
    if waitUntil(0.6, interval: 0.05, { isHidden(app) == hide }) { return true }
    _ = AX.setBool(AX.app(app.processIdentifier), "AXHidden", hide)
    return waitUntil(1.5, interval: 0.05) { isHidden(app) == hide }
}

func activateApp(_ app: NSRunningApplication, timeout: Double = 1.0) -> (ok: Bool, steps: [String]) {
    var steps: [String] = []
    let pid = app.processIdentifier
    if isHidden(app) { setHidden(app, false); steps.append("unhide") }
    if isFront(pid) { steps.append("already frontmost"); return (true, steps) }
    let strategies: [(String, () -> Void)] = [
        ("NSRunningApplication.activate", { _ = app.activate(options: [.activateAllWindows]) }),
        ("AXFrontmost", { _ = AX.setBool(AX.app(pid), "AXFrontmost", true) }),
        ("NSWorkspace.openApplication", {
            guard let url = app.bundleURL else { return }
            let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = true; cfg.addsToRecentItems = false
            let sem = DispatchSemaphore(value: 0)
            NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, _ in sem.signal() }
            _ = sem.wait(timeout: .now() + 3)
        }),
        ("osascript activate", {
            if let b = app.bundleIdentifier {
                _ = runProc("/usr/bin/osascript", ["-e", "tell application id \"\(b)\" to activate"], timeout: 5)
            }
        }),
    ]
    for (name, f) in strategies {
        f()
        if waitUntil(timeout, interval: 0.05, { isFront(pid) }) { steps.append(name + " ✓"); return (true, steps) }
        steps.append(name + " ✗")
    }
    return (false, steps)
}

// MARK: - Windows

struct Win {
    let el: AXUIElement
    let app: NSRunningApplication
    let id: CGWindowID?
    let title: String
    let frame: CGRect?
    let minimized: Bool
    let main: Bool
    let focused: Bool
    let subrole: String?
    let index: Int
    var dict: [String: Any] {
        var d: [String: Any] = ["app": appName(app), "pid": Int(app.processIdentifier), "title": title, "index": index,
                                "minimized": minimized, "main": main, "focused": focused]
        if let i = id { d["window_id"] = Int(i) }
        if let f = frame { d["frame"] = f }
        if let s = subrole, s != "AXStandardWindow" { d["subrole"] = s }
        return d
    }
}

func windowsOf(_ app: NSRunningApplication) -> [Win] {
    let ae = AX.app(app.processIdentifier)
    let focused = AX.element(ae, "AXFocusedWindow")
    return AX.elements(ae, "AXWindows").enumerated().map { (i, w) in
        let m = AX.multi(w, ["AXTitle", "AXPosition", "AXSize", "AXMinimized", "AXMain", "AXSubrole"])
        var fr: CGRect?
        if let p = AX.point(m["AXPosition"]), let s = AX.size(m["AXSize"]) { fr = CGRect(origin: p, size: s) }
        return Win(el: w, app: app, id: AX.windowID(w), title: (m["AXTitle"] as? String) ?? "", frame: fr,
                   minimized: (m["AXMinimized"] as? NSNumber)?.boolValue ?? false,
                   main: (m["AXMain"] as? NSNumber)?.boolValue ?? false,
                   focused: focused.map { CFEqual($0, w) } ?? false,
                   subrole: m["AXSubrole"] as? String, index: i)
    }
}

func regularApps() -> [NSRunningApplication] {
    let all = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated && $0.processIdentifier > 0 }
    var apps = all.filter { $0.activationPolicy == .regular }
    let known = Set(all.map { $0.processIdentifier })
    apps += liveAppProcesses().filter { !known.contains($0.processIdentifier) && $0.activationPolicy == .regular }
    return apps
}

/// Resolve a window from args: window_id / title / index, scoped to app if given.
func resolveWindow(_ a: Args, requireOne: Bool = true) throws -> Win? {
    let wid = a.int("window_id").map { CGWindowID($0) }
    let title = a.str("title")
    let idx = a.int("index")
    var pool: [Win] = []
    if let s = a.str("app") {
        pool = windowsOf(try requireApp(s))
    } else if wid != nil || title != nil {
        for ap in regularApps() { pool += windowsOf(ap) }
    } else {
        pool = windowsOf(try requireApp(nil))
    }
    if let w = wid {
        if let f = pool.first(where: { $0.id == w }) { return f }
        throw Fail("window_id \(w) not found", hint: "run window {action:'list'} to see current ids")
    }
    if let t = title {
        let scored = pool.map { ($0, matchScore($0.title, t)) }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }
        if let f = scored.first { return f.0 }
        throw Fail("no window with title matching '\(t)'", extra: ["available": pool.map { $0.title }])
    }
    if let i = idx {
        if i >= 0 && i < pool.count { return pool[i] }
        throw Fail("window index \(i) out of range (\(pool.count) windows)")
    }
    if let f = pool.first(where: { $0.focused }) ?? pool.first(where: { $0.main }) ?? pool.first(where: { !$0.minimized }) ?? pool.first {
        return f
    }
    if requireOne {
        throw Fail("app has no windows", hint: "launch/activate the app or open a document first")
    }
    return nil
}

/// Bring a window to front: unhide app, unminimize, activate, raise, make main. Verified.
func focusWindow(_ w: Win) -> (ok: Bool, steps: [String], reason: String?) {
    var steps: [String] = []
    let app = w.app
    if isHidden(app) { setHidden(app, false); steps.append("unhide app"); sleepS(0.15) }
    if AX.bool(w.el, "AXMinimized") == true {
        let e = AX.setBool(w.el, "AXMinimized", false)
        let ok = waitUntil(2.0, interval: 0.05) { AX.bool(w.el, "AXMinimized") == false }
        steps.append("unminimize " + (ok ? "✓" : "✗ (\(AX.errText(e)))"))
        if !ok { return (false, steps, "could not unminimize window: \(AX.errText(e))") }
        sleepS(0.25)
    }
    let act = activateApp(app)
    steps += act.steps
    AX.perform(w.el, "AXRaise")
    _ = AX.setBool(w.el, "AXMain", true)
    _ = AX.set(AX.app(app.processIdentifier), "AXFocusedWindow", w.el)
    let ok = waitUntil(1.5, interval: 0.05) {
        guard isFront(app.processIdentifier) else { return false }
        if let f = AX.element(AX.app(app.processIdentifier), "AXFocusedWindow") { return CFEqual(f, w.el) }
        return AX.bool(w.el, "AXMain") == true
    }
    if !ok {
        if !isFront(app.processIdentifier) { return (false, steps, "app could not be brought to front (all activation strategies failed)") }
        return (false, steps, "app is frontmost but another of its windows kept focus")
    }
    steps.append("raised+focused ✓")
    return (true, steps, nil)
}

func windowAt(_ p: CGPoint) -> (pid: pid_t, el: AXUIElement)? {
    var el: AXUIElement?
    guard AXUIElementCopyElementAtPosition(AX.system, Float(p.x), Float(p.y), &el) == .success, let e = el,
          let pid = AX.pid(e) else { return nil }
    return (pid, e)
}

func describeHit(_ p: CGPoint) -> [String: Any]? {
    guard let h = windowAt(p) else { return nil }
    let (n, _) = makeNode(h.el, depth: 0, wantActions: false)
    var d = nodeDict(n)
    d["pid"] = Int(h.pid)
    if let a = NSRunningApplication(processIdentifier: h.pid) { d["app"] = appName(a) }
    return d
}

// MARK: - Search elements by text

/// Internal identifiers help find icon buttons ("sin" → id Sine) but must not pull text inputs
/// into a label search ("Save" must not hit saveAsNameTextField).
private let textInputRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXSecureTextField"]
func idScore(_ n: Node, _ q: String) -> Int {
    let pressable: Set<String> = ["AXButton", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton", "AXLink", "AXMenuItem", "AXDisclosureTriangle", "AXIncrementor"]
    if !pressable.contains(n.role) || textInputRoles.contains(n.subrole ?? "") { return 0 }
    return matchScoreNorm(n.identifier, q) - 1
}

struct Match { let node: Node; let score: Int }

func searchElements(pid: pid_t, text: String, roles: Set<String>? = nil, root: AXUIElement? = nil,
                    maxDepth: Int = 40, timeBudget: Double = 5) -> [Match] {
    let q = norm(text)
    if q.isEmpty { return [] }
    let ae = AX.app(pid)
    var roots: [AXUIElement] = []
    if let r = root { roots = [r] } else {
        if let f = AX.element(ae, "AXFocusedWindow") { roots.append(f) }
        for w in AX.elements(ae, "AXWindows") where !roots.contains(where: { CFEqual($0, w) }) { roots.append(w) }
        if roots.isEmpty { roots = [ae] }
    }
    let needActs = roles.map { !$0.isDisjoint(with: maybeInteractiveRoles) } ?? true
    var out: [Match] = []
    for r in roots {
        let res = walkTree(r, maxDepth: maxDepth, maxNodes: 6000, timeBudget: timeBudget, wantActions: needActs, keep: { n in
            if let rs = roles, !rs.contains(n.role) && !(n.subrole.map { rs.contains($0) } ?? false) { return false }
            // scrolled-out / virtualised (0x0 or position-less) elements can't be clicked or seen: never a match
            guard let f = n.frame, f.width >= 1 || f.height >= 1 else { return false }
            return max(matchScoreNorm(n.label, q), matchScoreNorm(n.value, q) - 1, idScore(n, q)) > 0
        })
        for n in res.nodes {
            var s = max(matchScoreNorm(n.label, q), matchScoreNorm(n.value, q) - 1, idScore(n, q)) * 10
            if n.interactive { s += 5 }
            // same label on a row/cell wrapper and the real control inside: prefer the control (it accepts AXPress)
            if ["AXButton", "AXLink", "AXMenuItem", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton"].contains(n.role) { s += 3 }
            if n.role == "AXRow" || n.role == "AXCell" { s -= 2 }
            if !n.enabled { s -= 8 }
            out.append(Match(node: n, score: s))
        }
        if out.contains(where: { $0.score >= 35 }) { break }
    }
    return out.sorted { $0.score > $1.score }
}
