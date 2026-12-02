import Foundation
import AppKit
import ApplicationServices

// MARK: - Shared helpers

func center(_ r: CGRect) -> CGPoint { CGPoint(x: r.midX, y: r.midY) }

/// Part of an element actually visible: clipped by enclosing scroll areas, its window and the screens.
func visibleRect(_ el: AXUIElement, _ f: CGRect) -> CGRect {
    var r = f
    var cur: AXUIElement? = AX.element(el, "AXParent")
    var hops = 0
    while let c = cur, hops < 30 {
        let role = AX.str(c, "AXRole") ?? ""
        if role == "AXScrollArea" || role == "AXWindow", let pf = AX.frame(c) { r = r.intersection(pf) }
        if role == "AXWindow" || role == "AXApplication" { break }
        cur = AX.element(c, "AXParent"); hops += 1
    }
    if let w = AX.element(el, "AXWindow"), let wf = AX.frame(w) { r = r.intersection(wf) }
    let screens = displays().map { $0.1 }.reduce(CGRect.null) { $0.union($1) }
    return r.intersection(screens)
}

func onAnyScreen(_ p: CGPoint) -> Bool { displays().contains { $0.1.insetBy(dx: -1, dy: -1).contains(p) } }

struct Resolved { var point: CGPoint; var el: AXUIElement?; var pid: pid_t?; var info: [String: Any] }

func registerNode(_ n: Node, pid: pid_t) -> String { Registry.shared.add(.ax(n.el, pid)) }

func resolveByText(_ text: String, app: NSRunningApplication, roles: Set<String>? = nil, index: Int = 0,
                   ocrFallback: Bool = true, root: AXUIElement? = nil) throws -> Resolved {
    let pid = app.processIdentifier
    let ms = searchElements(pid: pid, text: text, roles: roles, root: root).filter { $0.score > 0 }
    if !ms.isEmpty {
        let best = ms[min(max(0, index), ms.count - 1)]
        guard let f = best.node.frame else { throw Fail("matched '\(best.node.label)' but it has no position") }
        let id = registerNode(best.node, pid: pid)
        var info: [String: Any] = ["element": id, "matched_by": "accessibility", "match": nodeDict(best.node)]
        if ms.count > 1 {
            info["other_matches"] = ms.prefix(6).dropFirst().map { "\($0.node.role) \"\($0.node.label.prefix(40))\" \(rectStr($0.node.frame))" }
        }
        return Resolved(point: center(f), el: best.node.el, pid: pid, info: info)
    }
    if ocrFallback && CGPreflightScreenCaptureAccess() {
        let w = try? resolveWindow(Args(["app": "\(pid)"]), requireOne: false)
        var rect = displays().first?.1 ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        var wid: CGWindowID?
        if let w = w, let f = w.frame {
            if w.minimized { _ = focusWindow(w); sleepS(0.3) }
            rect = AX.frame(w.el) ?? f; wid = w.id
        }
        let shot = try capture(rect: rect, windowID: wid)
        let items = try runOCR(shot)
        let found = ocrFind(items, text, shotRect: shot.rect)
        if !found.isEmpty {
            let (it, r, _) = found[min(max(0, index), found.count - 1)]
            let id = Registry.shared.add(.rect(r, pid, it.text), prefix: "t")
            return Resolved(point: center(r), el: nil, pid: pid,
                            info: ["element": id, "matched_by": "ocr", "match": ["text": it.text, "frame": r, "confidence": Double(it.conf)]])
        }
    }
    throw Fail("no element or on-screen text matching '\(text)' in \(appName(app))",
               hint: "run observe {app:'\(appName(app))', ocr:true} to see available labels/text")
}

/// Resolve a point target from element id / text / x,y. Keys are prefixed for drag destinations.
func resolveTarget(_ a: Args, prefix p: String = "", app: NSRunningApplication?) throws -> Resolved? {
    if let id = a.str(p + "element") {
        guard let t = Registry.shared.get(id) else {
            throw Fail("unknown element id '\(id)'", hint: "ids come from observe/dialog/wait_for in this session; get fresh ids", next: ["tool": "observe", "args": ["app": app.map(appName) ?? ""]])
        }
        switch t {
        case .ax(let el, let pid):
            guard AX.isAlive(el) else { throw Fail("element \(id) no longer exists (UI changed)", hint: "get fresh ids", next: ["tool": "observe", "args": ["app": NSRunningApplication(processIdentifier: pid).map(appName) ?? ""]]) }
            let (n, _) = makeNode(el, depth: 0)
            guard let f = n.frame, f.width > 0 || f.height > 0 else { throw Fail("element \(id) has no on-screen position", extra: nodeDict(n)) }
            var info = nodeDict(n); info["element"] = id
            let vis = visibleRect(el, f)
            let clippedOut = vis.isEmpty || vis.width < 2 || vis.height < 2
            if clippedOut { info["warning"] = "element is scrolled out of view" }
            return Resolved(point: center(clippedOut ? f : vis), el: el, pid: pid, info: info)
        case .rect(let r, let pid, let text):
            return Resolved(point: center(r), el: nil, pid: pid, info: ["element": id, "text": text, "frame": r])
        }
    }
    if let t = a.str(p + "text") {
        let ap = try app ?? requireApp(nil)
        return try resolveByText(t, app: ap, index: a.int("index") ?? 0, ocrFallback: a.bool("ocr_fallback", true))
    }
    if let x = a.num(p + "x"), let y = a.num(p + "y") {
        return Resolved(point: CGPoint(x: x, y: y), el: nil, pid: app?.processIdentifier, info: [:])
    }
    return nil
}

/// Ensure the app is frontmost and the point lands on it. Returns diagnostic info or throws a clear reason.
func prepareMouseTarget(_ point: CGPoint, pid: pid_t?, activate: Bool, force: Bool) throws -> [String: Any] {
    var info: [String: Any] = [:]
    guard onAnyScreen(point) else { throw Fail("point (\(ri(point.x)),\(ri(point.y))) is outside every display", extra: ["displays": displays().map { $0.1 }]) }
    if let pid = pid, activate, let app = NSRunningApplication(processIdentifier: pid), !isFront(pid) {
        let r = activateApp(app)
        info["activation"] = r.steps
        if !r.ok && !force { throw Fail("could not bring \(appName(app)) to front", hint: "try window {action:'focus'} or pass force:true", extra: info) }
    }
    if let hit = windowAt(point) {
        if let pid = pid, hit.pid != pid, !force,
           let other = NSRunningApplication(processIdentifier: hit.pid), other.activationPolicy == .regular {
            throw Fail("point (\(ri(point.x)),\(ri(point.y))) is covered by '\(appName(other))', not the target app",
                       hint: "focus the target window first, then retry the click (or pass force:true)",
                       next: ["tool": "window", "args": ["action": "focus", "app": NSRunningApplication(processIdentifier: pid).map(appName) ?? ""]],
                       extra: ["hit": describeHit(point) as Any])
        }
        info["hit"] = describeHit(point)
    }
    return info
}

/// Compact "what does the UI look like now" summary, returned after actions so the model rarely needs another observe.
func uiState(_ pidHint: pid_t?, settleMs: Int = 100) -> [String: Any] {
    if settleMs > 0 { usleep(useconds_t(settleMs * 1000)) }
    guard let pid = frontmostPid() ?? pidHint, let app = NSRunningApplication(processIdentifier: pid) else { return [:] }
    var st: [String: Any] = ["front_app": appName(app)]
    let ae = AX.app(pid)
    if let w = AX.element(ae, "AXFocusedWindow") { st["window"] = AX.str(w, "AXTitle") ?? "" }
    if let f = AX.element(ae, "AXFocusedUIElement") {
        let (n, _) = makeNode(f, depth: 0, wantActions: false)
        var fd: [String: Any] = ["role": shortRole(n)]
        if !n.label.isEmpty { fd["label"] = String(n.label.prefix(40)) }
        if let v = n.value, !v.isEmpty, n.subrole != "AXSecureTextField" { fd["value_tail"] = String(v.suffix(60)) }
        st["focused"] = fd
    }
    if let d = findDialogs(app).first {
        let buttons = walkTree(d.el, maxDepth: 20, maxNodes: 800, timeBudget: 1.5, wantActions: false, resolveLabels: false,
                               keep: { $0.role == "AXButton" && !$0.label.isEmpty }, stopAfter: 8).nodes
        st["dialog"] = ["kind": d.kind, "buttons": buttons.map { $0.label }]
        st["next"] = "a dialog is open — use dialog {action:'inspect'} or dialog {action:'click', button:'…'}"
    }
    return st
}

// MARK: - permissions

func toolPermissions(_ a: Args) throws -> Reply {
    if a.bool("request", false) {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        _ = CGRequestScreenCaptureAccess()
    }
    let urls = ["accessibility": "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
                "screen_recording": "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"]
    var opened: String?
    if let w = a.str("open_settings"), let u = urls[w] ?? (w == "screen" ? urls["screen_recording"] : nil) {
        NSWorkspace.shared.open(URL(string: u)!); opened = u
    }
    let ax = AXIsProcessTrusted(), sc = CGPreflightScreenCaptureAccess(), pe = CGPreflightPostEventAccess()
    let host = responsibleApp()
    var missing: [String] = []
    if !ax { missing.append("accessibility") }
    if !sc { missing.append("screen_recording") }
    var j: [String: Any] = [
        "accessibility": ax, "screen_recording": sc, "post_events": pe, "all_granted": missing.isEmpty,
        "host_app": host?.name ?? "unknown", "host_app_path": host?.path ?? "",
        "note": "macOS grants these to the host app that launched mac-pilot (\(host?.name ?? "?")), not to mac-pilot itself.",
        "settings_urls": urls, "version": MP_VERSION,
    ]
    if !missing.isEmpty {
        j["missing"] = missing
        j["how_to_fix"] = missing.map { m in
            m == "accessibility"
            ? "System Settings > Privacy & Security > Accessibility: add & enable '\(host?.path ?? "host app")'  (open \"\(urls["accessibility"]!)\")"
            : "System Settings > Privacy & Security > Screen & System Audio Recording: add & enable '\(host?.path ?? "host app")'  (open \"\(urls["screen_recording"]!)\")"
        }
    }
    if let o = opened { j["opened"] = o }
    return Reply(j)
}

// MARK: - app

func launchApp(_ spec: String, activate: Bool, waitWindow: Bool, timeout: Double) throws -> [String: Any] {
    guard let url = findAppURL(spec) else { throw Fail("application '\(spec)' not found", hint: "pass a bundle id (com.apple.TextEdit), exact app name, or full .app path") }
    let cfg = NSWorkspace.OpenConfiguration()
    cfg.activates = activate; cfg.addsToRecentItems = false
    let sem = DispatchSemaphore(value: 0)
    var launched: NSRunningApplication?
    var err: Error?
    NSWorkspace.shared.openApplication(at: url, configuration: cfg) { a, e in launched = a; err = e; sem.signal() }
    if sem.wait(timeout: .now() + max(5, timeout)) == .timedOut { throw Fail("launch of \(url.lastPathComponent) timed out") }
    if let e = err { throw Fail("launch failed: \(e.localizedDescription)") }
    guard let app = launched else { throw Fail("launch returned no process") }
    var j = appInfo(app); j["path"] = url.path
    if waitWindow {
        let got = waitUntil(timeout, interval: 0.15) { !AX.elements(AX.app(app.processIdentifier), "AXWindows").isEmpty }
        j["has_window"] = got
        if !got { j["note"] = "no window appeared within \(timeout)s (app may be menu-bar only or still loading)" }
    }
    if activate {
        let r = activateApp(app)
        j["frontmost"] = r.ok
        j["activation"] = r.steps
    }
    return j
}

func toolApp(_ a: Args) throws -> Reply {
    let action = (a.str("action") ?? "list").lowercased()
    let spec = a.str("app") ?? a.str("name") ?? a.str("bundle_id") ?? a.str("path")
    let timeout = a.num("timeout") ?? 10
    switch action {
    case "list":
        let front = frontmostPid()
        let all = a.bool("include_background", false) ? NSWorkspace.shared.runningApplications.filter { !$0.isTerminated && $0.processIdentifier > 0 } : regularApps()
        let lines = all.map { ap -> String in
            var s = "\(ap.processIdentifier)\t\(appName(ap))\t\(ap.bundleIdentifier ?? "-")"
            if ap.processIdentifier == front { s += "\tFRONTMOST" }
            if ap.isHidden { s += "\thidden" }
            return s
        }
        return Reply(["action": "list", "count": all.count, "frontmost": front.flatMap { NSRunningApplication(processIdentifier: $0) }.map(appName) as Any,
                      "columns": "pid  name  bundle_id  flags"], lines: lines)
    case "launch", "open", "start":
        guard let s = spec else { throw Fail("launch needs name, bundle_id or path") }
        if let running = findRunningApp(s) {
            var j = appInfo(running); j["action"] = "launch"; j["already_running"] = true
            if a.bool("activate", true) {
                let r = try toolApp(Args(["action": "activate", "app": "\(running.processIdentifier)"]))
                j["frontmost"] = r.json["frontmost"]; j["activation"] = r.json["steps"]
                if r.isError { j["ok"] = false; j["reason"] = r.json["reason"] }
            }
            return Reply(j)
        }
        var j = try launchApp(s, activate: a.bool("activate", true), waitWindow: a.bool("wait_for_window", true), timeout: timeout)
        j["action"] = "launch"; j["already_running"] = false
        if a.bool("activate", true), (j["frontmost"] as? Bool) == false {
            j["ok"] = false; j["reason"] = "launched but could not be brought to front"
        }
        return Reply(j)
    case "activate", "switch", "focus", "front":
        guard let s = spec else { throw Fail("activate needs name/bundle_id/pid") }
        guard let app = findRunningApp(s) else {
            if a.bool("launch_if_needed", true) { return try toolApp(Args(["action": "launch", "app": s, "timeout": timeout])) }
            throw Fail("app '\(s)' is not running")
        }
        var steps: [String] = []
        if isHidden(app) { setHidden(app, false); steps.append("unhide") }
        // restore a minimized window if the app has no visible one
        let wins = windowsOf(app)
        if a.bool("restore", true), !wins.isEmpty, wins.allSatisfy({ $0.minimized }) {
            let r = focusWindow(wins[0])
            steps += r.steps
            var j = appInfo(app); j["action"] = "activate"; j["steps"] = steps; j["restored_window"] = wins[0].title
            j["frontmost"] = isFront(app.processIdentifier)
            if !r.ok { j["ok"] = false; j["reason"] = r.reason }
            return Reply(j)
        }
        let r = activateApp(app)
        steps += r.steps
        var j = appInfo(app); j["action"] = "activate"; j["frontmost"] = r.ok; j["steps"] = steps
        if wins.isEmpty { j["note"] = "app has no windows" }
        if !r.ok { j["ok"] = false; j["reason"] = "every activation strategy failed; another app may be holding focus (e.g. a system modal)" }
        return Reply(j)
    case "hide":
        let app = try requireApp(spec)
        let ok = setHidden(app, true)
        var j = appInfo(app); j["action"] = "hide"; j["hidden"] = isHidden(app)
        if !ok { j["ok"] = false; j["reason"] = "app did not hide (it may refuse hiding while showing a modal)" }
        return Reply(j)
    case "unhide", "show":
        let app = try requireApp(spec)
        let ok = setHidden(app, false)
        var j = appInfo(app); j["action"] = "unhide"; j["hidden"] = isHidden(app)
        if !ok { j["ok"] = false; j["reason"] = "app is still hidden" }
        return Reply(j)
    case "quit", "terminate", "close":
        let app = try requireApp(spec)
        var j = appInfo(app); j["action"] = "quit"
        let force = a.bool("force", false)
        _ = force ? app.forceTerminate() : app.terminate()
        let qstart = Date()
        if waitUntil(timeout, interval: 0.1, { !procAlive(app.processIdentifier) || (Date().timeIntervalSince(qstart) > 1.2 && !findDialogs(app).isEmpty) }), !procAlive(app.processIdentifier) {
            j["terminated"] = true; return Reply(j)
        }
        j["terminated"] = false; j["ok"] = false
        let dlg = findDialogs(app)
        if !dlg.isEmpty {
            j["reason"] = "app is still running — it is showing a dialog (probably unsaved changes)"
            j["hint"] = "use dialog {action:'inspect', app:'\(appName(app))'} then click the right button, or quit with force:true"
        } else {
            j["reason"] = "app did not quit within \(timeout)s"; j["hint"] = "retry with force:true"
        }
        return Reply(j)
    default:
        throw Fail("unknown app action '\(action)'", hint: "list | launch | activate | hide | unhide | quit")
    }
}

// MARK: - window

func toolWindow(_ a: Args) throws -> Reply {
    let action = (a.str("action") ?? "list").lowercased()
    if action == "list" {
        var apps: [NSRunningApplication]
        if let s = a.str("app") { apps = [try requireApp(s)] } else { apps = regularApps() }
        var all: [[String: Any]] = []
        var lines: [String] = []
        for ap in apps {
            for w in windowsOf(ap) {
                all.append(w.dict)
                var s = "\(w.id.map { String($0) } ?? "-")\t\(appName(ap))\t\"\(w.title)\"\t\(rectStr(w.frame))"
                if w.minimized { s += "\tMINIMIZED" }
                if w.focused { s += "\tfocused" }
                if let sr = w.subrole, sr != "AXStandardWindow" { s += "\t\(sr)" }
                lines.append(s)
            }
        }
        return Reply(["action": "list", "count": all.count, "columns": "window_id  app  title  frame  flags"], lines: lines)
    }
    guard let w = try resolveWindow(a) else { throw Fail("window not found") }
    var j: [String: Any] = ["action": action, "window": w.dict]
    switch action {
    case "focus", "restore", "raise", "activate", "unminimize":
        let r = focusWindow(w)
        j["steps"] = r.steps
        if !r.ok { j["ok"] = false; j["reason"] = r.reason }
        j["window_after"] = windowsOf(w.app).first(where: { CFEqual($0.el, w.el) })?.dict
    case "move", "resize", "set_frame":
        if w.minimized { _ = focusWindow(w) }
        var target = AX.frame(w.el) ?? .zero
        if let x = a.num("x") { target.origin.x = x }
        if let y = a.num("y") { target.origin.y = y }
        if let wd = a.num("width") { target.size.width = wd }
        if let h = a.num("height") { target.size.height = h }
        var errs: [String] = []
        if action != "resize" { let e = AX.setPoint(w.el, "AXPosition", target.origin); if e != .success { errs.append("position: \(AX.errText(e))") } }
        if action != "move" { let e = AX.setSize(w.el, "AXSize", target.size); if e != .success { errs.append("size: \(AX.errText(e))") } }
        if action == "set_frame" { _ = AX.setPoint(w.el, "AXPosition", target.origin) }
        sleepS(0.15)
        let after = AX.frame(w.el)
        j["requested"] = target; j["frame_after"] = after
        if let f = after {
            let posOK = action == "resize" || (abs(f.minX - target.minX) < 3 && abs(f.minY - target.minY) < 3)
            let sizeOK = action == "move" || (abs(f.width - target.width) < 3 && abs(f.height - target.height) < 3)
            if !posOK || !sizeOK {
                j["ok"] = false
                j["reason"] = errs.isEmpty ? "window did not reach the requested frame (app/screen constraints: min/max size, screen edge)" : errs.joined(separator: "; ")
            }
        } else { j["ok"] = false; j["reason"] = "could not read frame back" }
    case "minimize":
        let e = AX.setBool(w.el, "AXMinimized", true)
        let ok = waitUntil(2) { AX.bool(w.el, "AXMinimized") == true }
        if !ok { j["ok"] = false; j["reason"] = "window did not minimize: \(AX.errText(e))" }
    case "close":
        let before = windowsOf(w.app).count
        var method = "AXCloseButton"
        if let b = AX.element(w.el, "AXCloseButton"), AX.perform(b, "AXPress") == .success {
        } else {
            method = "cmd+w"
            _ = focusWindow(w); postKey(13, flags: .maskCommand)
        }
        j["method"] = method
        let gone = waitUntil(2.5) { !AX.isAlive(w.el) || windowsOf(w.app).count < before }
        if !gone {
            j["ok"] = false
            if !findDialogs(w.app).isEmpty {
                j["reason"] = "window is still open — a dialog appeared (probably 'save changes?')"
                j["hint"] = "use dialog {action:'inspect', app:'\(appName(w.app))'}"
            } else { j["reason"] = "window did not close" }
        }
    default:
        throw Fail("unknown window action '\(action)'", hint: "list | focus | move | resize | set_frame | minimize | close")
    }
    return Reply(j)
}

// MARK: - observe

struct Scope { var app: NSRunningApplication?; var win: Win?; var rect: CGRect; var windowID: CGWindowID?; var root: AXUIElement? }

func resolveScope(_ a: Args) throws -> Scope {
    let ds = displays()
    let mainRect = ds.first(where: { $0.0 == CGMainDisplayID() })?.1 ?? ds.first?.1 ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
    if let r = a.obj("region"), let x = Args(r).num("x"), let y = Args(r).num("y"), let w = Args(r).num("width") ?? Args(r).num("w"), let h = Args(r).num("height") ?? Args(r).num("h") {
        return Scope(app: nil, win: nil, rect: CGRect(x: x, y: y, width: w, height: h), windowID: nil, root: nil)
    }
    if a.str("app")?.lowercased() == "screen" || a.bool("full_screen", false) {
        var rect = mainRect
        if let i = a.int("display"), i >= 0, i < ds.count { rect = ds[i].1 }
        return Scope(app: nil, win: nil, rect: rect, windowID: nil, root: nil)
    }
    let app = try requireApp(a.str("app"))
    if let w = try resolveWindow(Args(a.d.merging(["app": "\(app.processIdentifier)"]) { _, n in n }), requireOne: false) {
        return Scope(app: app, win: w, rect: w.frame ?? mainRect, windowID: w.id, root: w.el)
    }
    return Scope(app: app, win: nil, rect: mainRect, windowID: nil, root: AX.app(app.processIdentifier))
}

func toolObserve(_ a: Args) throws -> Reply {
    var sc = try resolveScope(a)
    var j: [String: Any] = [:]
    var lines: [String] = []
    var images: [(Data, String)] = []
    if let ap = sc.app { j["app"] = appName(ap); j["pid"] = Int(ap.processIdentifier); j["frontmost"] = isFront(ap.processIdentifier) }
    if let w = sc.win { j["window"] = w.dict } else { j["region"] = sc.rect }
    let interactiveOnly = a.bool("interactive_only", true)
    let maxDepth = a.int("max_depth") ?? 30
    let maxEl = a.int("max_elements") ?? 300
    if a.bool("ax", true), let root = sc.root, let ap = sc.app {
        func run() -> WalkResult {
            walkTree(root, maxDepth: maxDepth, maxNodes: 10000, timeBudget: a.num("time_budget") ?? 8,
                     clip: interactiveOnly ? sc.rect.insetBy(dx: -2, dy: -2) : nil,
                     keep: { n in interactiveOnly ? n.interactive : (n.interactive || !n.label.isEmpty || (n.value?.isEmpty == false)) },
                     stopAfter: maxEl)
        }
        var res = run()
        let windowChrome: Set<String> = ["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton"]
        let contentCount = res.nodes.filter { !windowChrome.contains($0.subrole ?? "") }.count
        if contentCount < 3 {
            // Electron/Chromium apps expose their tree only after this flag
            let ae = AX.app(ap.processIdentifier)
            if AX.setBool(ae, "AXManualAccessibility", true) == .success || AX.setBool(ae, "AXEnhancedUserInterface", true) == .success {
                sleepS(0.6); let r2 = run()
                if r2.nodes.count > res.nodes.count { res = r2; j["ax_enhanced"] = true }
            }
        }
        let coords = a.bool("coords") ?? (a.bool("screenshot", false) || !interactiveOnly)
        if interactiveOnly { res.nodes = dedupeWrappers(res.nodes) }
        lines.append("elements (\(interactiveOnly ? "interactive" : "all labelled"); click by id\(coords ? "; @(x,y wxh) = screen points" : "")):")
        for n in res.nodes { lines.append(nodeLine(registerNode(n, pid: ap.processIdentifier), n, indent: !interactiveOnly, coords: coords)) }
        j["element_count"] = res.nodes.count
        j["nodes_scanned"] = res.visited
        if res.truncated { j["truncated"] = res.truncReason }
        if res.nodes.filter({ !windowChrome.contains($0.subrole ?? "") }).count < 3 {
            j["hint"] = "accessibility tree is sparse here — call observe again with ocr:true (text + clickable ids) or screenshot:true (grid image)"
        }
    }
    let wantOCR = a.bool("ocr", false), wantShot = a.bool("screenshot", false)
    if wantOCR || wantShot {
        if let w = sc.win, w.minimized || (sc.app.map(isHidden) ?? false) {
            if a.bool("restore", true) {
                let r = focusWindow(w); j["restored_for_capture"] = r.steps; sleepS(0.35)
                if let f = AX.frame(w.el) { sc.rect = f }
            } else { throw Fail("window is minimized/hidden; cannot capture pixels", hint: "pass restore:true or window action:'focus'") }
        }
        let shot = try capture(rect: sc.rect, windowID: sc.windowID, engine: a.str("engine") ?? "auto")
        j["capture"] = ["engine": shot.engine, "attempts": shot.attempts]
        if wantOCR {
            let items = try runOCR(shot, languages: a.strList("languages"), fast: a.bool("ocr_fast", false))
            let minConf = Float(a.num("min_confidence") ?? 0.3)
            let kept = items.filter { $0.conf >= minConf }
            lines.append("ocr text (logical screen coords; ids clickable):")
            for it in kept {
                let id = Registry.shared.add(.rect(it.rect, sc.app?.processIdentifier, it.text), prefix: "t")
                lines.append("\(id) \"\(it.text)\" \(rectStr(it.rect))\(it.conf < 0.3 ? " conf=\(String(format: "%.2f", it.conf))" : "")")
            }
            j["ocr_count"] = kept.count
        }
        if wantShot {
            let r = try renderGrid(shot, maxWidth: min(a.int("max_width") ?? 1280, 1280), grid: a.bool("grid", true), format: a.str("format") ?? "jpeg")
            images.append((r.data, r.mime))
            j["screenshot"] = ["image_px": ["w": r.width, "h": r.height], "origin": ["x": ri(shot.rect.minX), "y": ri(shot.rect.minY)],
                               "logical_size": shot.rect.size, "px_per_pt": r.pxPerPt, "grid_step_pt": r.step,
                               "labels": "grid labels are absolute logical screen coordinates — pass them straight to click x/y",
                               "convert": "screen_x = origin.x + image_px_x / px_per_pt ; screen_y = origin.y + image_px_y / px_per_pt",
                               "file": r.path, "bytes": r.data.count]
        }
    }
    return Reply(j, lines: lines, images: images)
}

// MARK: - click

func toolClick(_ a: Args) throws -> Reply {
    let app = try a.str("app").map { try requireApp($0) }
    guard let t = try resolveTarget(a, app: app) else { throw Fail("click needs element, text, or x+y") }
    var button = (a.str("button") ?? "left").lowercased()
    var count = a.int("count") ?? (a.bool("double", false) ? 2 : 1)
    if button == "double" { button = "left"; count = 2 }
    let flags = try parseModifiers(a.strList("modifiers"))
    let pid = t.pid ?? app?.processIdentifier
    var j = t.info
    j["point"] = t.point; j["button"] = button; j["count"] = count

    if let dest = try resolveTarget(a, prefix: "to_", app: app) {
        j.merge(try prepareMouseTarget(t.point, pid: pid, activate: a.bool("activate", true), force: a.bool("force", false))) { _, n in n }
        guard onAnyScreen(dest.point) else { throw Fail("drag destination is off-screen") }
        try dragMouse(from: t.point, to: dest.point, button: button, duration: a.num("duration") ?? 0.5, flags: flags)
        j["action"] = "drag"; j["to"] = dest.point; j["to_info"] = dest.info; j["method"] = "mouse-drag"; j["status"] = "posted"
        j["drop_hit"] = describeHit(dest.point)
        return Reply(j)
    }

    if t.info["enabled"] as? Bool == false && !a.bool("force", false) {
        throw Fail("element '\(t.info["label"] ?? "")' is disabled — clicking it would do nothing", hint: "satisfy whatever enables it first (fill required fields, select an item), or pass force:true", extra: t.info)
    }
    let prefer = (a.str("prefer") ?? "auto").lowercased()
    if let el = t.el, button == "left", count == 1, flags.isEmpty, prefer != "mouse" {
        let acts = AX.actions(el)
        let act = acts.contains("AXPress") ? "AXPress" : (acts.contains("AXConfirm") ? "AXConfirm" : (acts.contains("AXPick") ? "AXPick" : nil))
        if let act = act {
            let before = AX.valueString(AX.attr(el, "AXValue"))
            let e = AX.perform(el, act)
            if e == .success || e == .cannotComplete {
                j["method"] = act
                j["status"] = e == .success ? "done" : "sent_no_ack"
                if e == .cannotComplete { j["note"] = "action was delivered but the app didn't answer in time — usually because it opened a modal/dialog. Verify with observe." }
                usleep(80000)
                if AX.isAlive(el), let after = AX.valueString(AX.attr(el, "AXValue")), after != before { j["value_before"] = before; j["value_after"] = after }
                if a.bool("report_state", true) { j["state_after"] = uiState(pid, settleMs: 70) }
                return Reply(j)
            }
            j["ax_error"] = "\(act): \(AX.errText(e)) — falling back to mouse"
        }
    }
    if t.info["warning"] != nil && !a.bool("force", false) {
        let targetApp = app ?? pid.flatMap { NSRunningApplication(processIdentifier: $0) }
        throw Fail("target is scrolled out of view", hint: "scroll it into view first (or pass force:true)",
                   next: ["tool": "scroll", "args": ["app": targetApp.map(appName) ?? "", "direction": "down"]], extra: j)
    }
    j.merge(try prepareMouseTarget(t.point, pid: pid, activate: a.bool("activate", true), force: a.bool("force", false))) { _, n in n }
    try clickMouse(at: t.point, button: button, count: count, flags: flags)
    j["method"] = "mouse-event"; j["status"] = "posted"
    if a.bool("report_state", true) { j["state_after"] = uiState(pid, settleMs: 70) }
    return Reply(j)
}

// MARK: - set_value

func toolSetValue(_ a: Args) throws -> Reply {
    let app = try a.str("app").map { try requireApp($0) }
    var el: AXUIElement?
    var info: [String: Any] = [:]
    if let id = a.str("element") {
        guard case .ax(let e, _)? = Registry.shared.get(id) else { throw Fail("'\(id)' is not an accessibility element id (OCR ids can't take values)", hint: "use observe to get e-ids") }
        guard AX.isAlive(e) else { throw Fail("element \(id) no longer exists", hint: "run observe again") }
        el = e; info["element"] = id
    } else if let label = a.str("label") ?? a.str("text") {
        let ap = try app ?? requireApp(nil)
        let roles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSlider", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXIncrementor", "AXSearchField", "AXSecureTextField", "AXSwitch", "AXDateField"]
        let r = try resolveByText(label, app: ap, roles: roles, ocrFallback: false)
        el = r.el; info = r.info
    }
    guard let e = el else { throw Fail("set_value needs element (id) or label") }
    guard a.has("value") else { throw Fail("set_value needs value") }
    let raw = a.d["value"]!
    let (n, _) = makeNode(e, depth: 0, wantActions: false)
    let isSecure = n.subrole == "AXSecureTextField"
    info["role"] = n.role; info["label"] = n.label
    let before = AX.valueString(AX.attr(e, "AXValue"))
    info["value_before"] = isSecure ? (before.map { _ in "•••" } as Any) : (before as Any)
    var method = ""
    switch n.role {
    case "AXCheckBox", "AXRadioButton", "AXSwitch", "AXToggle":
        let want: Bool = (raw as? Bool) ?? Args(["v": raw]).bool("v") ?? true
        let cur = before == "1"
        if cur != want || n.role == "AXRadioButton" && !cur {
            let err = AX.perform(e, "AXPress")
            if err != .success && err != .cannotComplete { throw Fail("toggle failed: \(AX.errText(err))", extra: info) }
            method = "AXPress (toggle)"
        } else { method = "already in requested state" }
        _ = waitUntil(1) { (AX.valueString(AX.attr(e, "AXValue")) == "1") == want }
        let after = AX.valueString(AX.attr(e, "AXValue"))
        info["value_after"] = after; info["method"] = method
        if (after == "1") != want { info["ok"] = false; info["reason"] = "state did not change to \(want)" }
        return Reply(info)
    case "AXPopUpButton", "AXMenuButton":
        let want = "\(raw)"
        AX.perform(e, "AXPress"); sleepS(0.35)
        var items: [AXUIElement] = []
        for c in AX.children(e) where AX.str(c, "AXRole") == "AXMenu" { items += AX.children(c) }
        let titles = items.map { AX.str($0, "AXTitle") ?? "" }
        guard let best = items.enumerated().map({ ($0.element, matchScore(titles[$0.offset], want)) }).filter({ $0.1 > 0 }).max(by: { $0.1 < $1.1 }) else {
            postKey(53, flags: [])
            throw Fail("no option '\(want)' in popup", extra: ["options": titles.filter { !$0.isEmpty }])
        }
        AX.perform(best.0, "AXPress"); sleepS(0.25)
        let after = AX.valueString(AX.attr(e, "AXValue")) ?? AX.str(e, "AXTitle")
        info["value_after"] = after; info["method"] = "open popup + AXPress option"
        if matchScore(after, want) == 0 { info["ok"] = false; info["reason"] = "popup shows '\(after ?? "")' after selecting" }
        return Reply(info)
    default:
        let isNumeric = ["AXSlider", "AXIncrementor", "AXScrollBar", "AXValueIndicator"].contains(n.role)
        let v: CFTypeRef
        if isNumeric {
            guard let d = Args(["v": raw]).num("v") else { throw Fail("\(n.role) needs a numeric value") }
            v = NSNumber(value: d)
        } else { v = "\(raw)" as CFString }
        if !AX.settable(e, "AXValue") {
            throw Fail("\(n.role) '\(n.label)' does not allow direct value writes", hint: "use click to focus it then type_text", extra: info)
        }
        if !isNumeric { _ = AX.setBool(e, "AXFocused", true) }
        let err = AX.set(e, "AXValue", v)
        method = "AXValue"
        if err != .success { throw Fail("write failed: \(AX.errText(err))", hint: "fallback: type_text with element id", extra: info) }
        usleep(80000)
        info["method"] = method
        if isSecure {
            info["verified"] = "skipped (password field hides its value)"
            return Reply(info)
        }
        let after = AX.valueString(AX.attr(e, "AXValue"))
        info["value_after"] = after
        let ok: Bool
        if isNumeric, let d = Double(after ?? ""), let w = Args(["v": raw]).num("v") { ok = abs(d - w) < max(0.01, abs(w) * 0.02) || after != before }
        else { ok = after == "\(raw)" }
        if !ok { info["ok"] = false; info["reason"] = "value read back as '\(after ?? "nil")' (app may have rejected/clamped it)" }
        return Reply(info)
    }
}

// MARK: - type_text

func focusedElement(_ pid: pid_t) -> AXUIElement? {
    AX.element(AX.app(pid), "AXFocusedUIElement")
}

func toolTypeText(_ a: Args) throws -> Reply {
    guard let text = a.rawStr("text") else { throw Fail("type_text needs text") }
    var app = try a.str("app").map { try requireApp($0) }
    var j: [String: Any] = ["chars": text.count]
    var targetEl: AXUIElement?
    if let id = a.str("element") {
        guard let t = Registry.shared.get(id) else { throw Fail("unknown element id '\(id)'") }
        switch t {
        case .ax(let e, let pid):
            guard AX.isAlive(e) else { throw Fail("element \(id) no longer exists", hint: "run observe again") }
            targetEl = e
            if app == nil { app = NSRunningApplication(processIdentifier: pid) }
        case .rect(let r, let pid, _):
            if app == nil, let p = pid { app = NSRunningApplication(processIdentifier: p) }
            _ = try prepareMouseTarget(center(r), pid: app?.processIdentifier, activate: true, force: false)
            try clickMouse(at: center(r), button: "left", count: 1, flags: [])
        }
    }
    let background = a.bool("background", false)
    if let ap = app, !background, !isFront(ap.processIdentifier) {
        let r = activateApp(ap); j["activation"] = r.steps
        if !r.ok { throw Fail("could not bring \(appName(ap)) to front for typing", hint: "use background:true to post keys to the process directly") }
    }
    if let e = targetEl {
        let fe = AX.setBool(e, "AXFocused", true)
        if !waitUntil(0.6, { AX.bool(e, "AXFocused") == true }) {
            if let f = AX.frame(e) { try clickMouse(at: center(f), button: "left", count: 1, flags: []); j["focus"] = "clicked element (AXFocused: \(AX.errText(fe)))" }
        } else { j["focus"] = "AXFocused" }
    }
    let pid = app?.processIdentifier ?? frontmostPid()
    let watchEl = targetEl ?? pid.flatMap(focusedElement)
    let before = watchEl.flatMap { AX.valueString(AX.attr($0, "AXValue")) }
    if a.bool("clear", false) {
        postKey(0, flags: .maskCommand, pid: background ? pid : nil); postKey(51, flags: [], pid: background ? pid : nil)
        j["cleared"] = true
    }
    let src = currentInputSource()
    let isASCII = text.unicodeScalars.allSatisfy { $0.isASCII }
    var method = (a.str("method") ?? "auto").lowercased()
    if method == "auto" { method = (isASCII && src.asciiCapable && text.count <= 400) ? "keys" : "paste" }
    if background && method == "paste" {
        method = "keys"; j["note"] = "background mode cannot paste (⌘V needs focus); sent unicode key events to the process instead"
    }
    j["input_source"] = src.id
    let isSecureField = watchEl.map { AX.str($0, "AXSubrole") == "AXSecureTextField" } ?? false
    var confirmedPaste = false
    if method == "paste" {
        let prePaste = a.bool("clear", false) ? (watchEl.flatMap { AX.valueString(AX.attr($0, "AXValue")) }) : before
        let checkChange: (() -> Bool)? = (!isSecureField && watchEl != nil && prePaste != nil) ? {
            guard let w = watchEl, AX.isAlive(w), let cur = AX.valueString(AX.attr(w, "AXValue")) else { return false }
            if cur != prePaste { confirmedPaste = true; return true }
            return false
        } : nil
        j.merge(try pasteText(text, pid: background ? pid : nil, didChange: checkChange)) { _, n in n }
    } else {
        typeUnicodeKeys(text, delayMs: a.int("delay_ms") ?? 4, pid: background ? pid : nil)
        j["method"] = "unicode-key-events"
    }
    let pressedEnter = a.bool("press_enter", false)
    if pressedEnter { usleep(50000); postKey(36, flags: [], pid: background ? pid : nil); j["pressed_enter"] = true }
    if !confirmedPaste || pressedEnter { usleep(pressedEnter ? 80000 : 100000) }
    if isSecureField {
        j["verified"] = "skipped (password field hides its value)"
    } else if let w = watchEl, AX.isAlive(w), let after = AX.valueString(AX.attr(w, "AXValue")) {
        let normText = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let probe = String(normText.trimmingCharacters(in: .whitespacesAndNewlines).suffix(20))
        let ok = probe.isEmpty || after.contains(probe) || (pressedEnter && after != before)
        j["verified"] = ok
        j["field_value_tail"] = String(after.suffix(80))
        if !ok && !pressedEnter {
            j["ok"] = false
            j["reason"] = "text was sent but the focused field does not contain it — focus may be elsewhere"
            j["hint"] = "pass element:<id of the text field> or click the field first"
        }
    } else if j["verified"] == nil {
        j["verified"] = "unknown (focused element has no readable value)"
    }
    if a.bool("report_state", true) && (pressedEnter || j["ok"] as? Bool == false) { j["state_after"] = uiState(pid, settleMs: 0) }
    return Reply(j)
}

// MARK: - hotkey

func toolHotkey(_ a: Args) throws -> Reply {
    guard let keys = a.strList("keys") ?? a.strList("key") else { throw Fail("hotkey needs keys, e.g. 'cmd+shift+g' or ['cmd+a','delete']") }
    let app = try a.str("app").map { try requireApp($0) }
    let background = a.bool("background", false)
    var j: [String: Any] = ["keys": keys]
    if let ap = app, !background, !isFront(ap.processIdentifier) {
        let r = activateApp(ap); j["activation"] = r.steps
        if !r.ok { throw Fail("could not bring \(appName(ap)) to front", hint: "pass background:true to send keys to the process without focusing") }
    }
    let combos = try keys.flatMap { k in k.contains(",") && k.count > 1 ? k.split(separator: ",").map(String.init) : [k] }.map { try parseCombo($0) }
    let rep = max(1, min(a.int("repeat") ?? 1, 200))
    let total = combos.count * rep
    var sent = 0
    for _ in 0..<rep {
        for c in combos {
            postKey(c.0, flags: c.1, pid: background ? app?.processIdentifier : nil)
            sent += 1
            if sent < total { usleep(useconds_t((a.num("delay_ms") ?? 40) * 1000)) }
        }
    }
    j["sent"] = total
    j["target"] = background ? "pid \(app?.processIdentifier ?? -1)" : (frontmostPid().flatMap { NSRunningApplication(processIdentifier: $0) }.map(appName) ?? "?")
    j["status"] = "posted"
    if a.bool("report_state", true) { j["state_after"] = uiState(app?.processIdentifier, settleMs: 100) }
    return Reply(j)
}

// MARK: - scroll

func toolScroll(_ a: Args) throws -> Reply {
    let app = try a.str("app").map { try requireApp($0) }
    var t = try resolveTarget(a, app: app)
    if t == nil {
        let w = try resolveWindow(Args(["app": app.map { "\($0.processIdentifier)" } as Any].compactMapValues { $0 is NSNull ? nil : $0 }))
        guard let f = w?.frame else { throw Fail("scroll needs element, text, x+y, or an app with a window") }
        t = Resolved(point: center(f), el: nil, pid: w?.app.processIdentifier, info: ["window": w!.title])
    }
    let dir = (a.str("direction") ?? "down").lowercased()
    let amount = Int32(a.int("amount") ?? 5)
    var dx: Int32 = 0, dy: Int32 = 0
    switch dir {
    case "down": dy = -amount
    case "up": dy = amount
    case "left": dx = amount
    case "right": dx = -amount
    default: throw Fail("direction must be up/down/left/right")
    }
    var j = t!.info
    j.merge(try prepareMouseTarget(t!.point, pid: t!.pid, activate: a.bool("activate", false), force: a.bool("force", false))) { _, n in n }
    // read scroll position before/after when we can find a scroll area
    func scrollPos() -> String? {
        guard let h = windowAt(t!.point) else { return nil }
        var e: AXUIElement? = h.el
        for _ in 0..<12 {
            guard let c = e else { break }
            if AX.str(c, "AXRole") == "AXScrollArea" {
                let v = AX.element(c, "AXVerticalScrollBar").flatMap { AX.valueString(AX.attr($0, "AXValue")) }
                let hz = AX.element(c, "AXHorizontalScrollBar").flatMap { AX.valueString(AX.attr($0, "AXValue")) }
                let content = (AX.elements(c, "AXContents").first ?? AX.children(c).first).flatMap { AX.point(AX.attr($0, "AXPosition")) }
                return "v=\(v.map { String(format: "%.3f", Double($0) ?? 0) } ?? "-") h=\(hz.map { String(format: "%.3f", Double($0) ?? 0) } ?? "-") content_origin=\(content.map { "\(ri($0.x)),\(ri($0.y))" } ?? "-")"
            }
            e = AX.element(c, "AXParent")
        }
        return nil
    }
    let before = scrollPos()
    scrollWheel(at: t!.point, dx: dx, dy: dy, pixels: a.bool("pixels", false))
    usleep(150000)
    let after = scrollPos()
    j["point"] = t!.point; j["direction"] = dir; j["amount"] = Int(amount); j["status"] = "posted"
    if let b = before, let af = after {
        j["scroll_before"] = b; j["scroll_after"] = af
        j["moved"] = b != af
        if b == af { j["note"] = "scroll position unchanged — already at the edge or the area isn't scrollable" }
    }
    return Reply(j)
}

// MARK: - menu

func menuItems(_ el: AXUIElement) -> [AXUIElement] {
    if AX.str(el, "AXRole") == "AXMenuBar" { return AX.children(el) }
    var out: [AXUIElement] = []
    for c in AX.children(el) {
        if AX.str(c, "AXRole") == "AXMenu" { out += AX.children(c) } else { out.append(c) }
    }
    return out
}

func menuTitle(_ el: AXUIElement) -> String { AX.str(el, "AXTitle") ?? "" }

func shortcutStr(_ el: AXUIElement) -> String {
    let m = AX.multi(el, ["AXMenuItemCmdChar", "AXMenuItemCmdModifiers", "AXMenuItemCmdVirtualKey"])
    guard let ch = m["AXMenuItemCmdChar"] as? String, !ch.isEmpty else { return "" }
    let mods = (m["AXMenuItemCmdModifiers"] as? NSNumber)?.intValue ?? 0
    var s = ""
    if mods & 4 != 0 { s += "⌃" }
    if mods & 2 != 0 { s += "⌥" }
    if mods & 1 != 0 { s += "⇧" }
    if mods & 8 == 0 { s += "⌘" }
    return s + ch
}

func toolMenu(_ a: Args) throws -> Reply {
    let app = try requireApp(a.str("app"))
    let action = (a.str("action") ?? (a.has("path") ? "click" : "list")).lowercased()
    let ae = AX.app(app.processIdentifier)
    guard let bar = AX.element(ae, "AXMenuBar") else { throw Fail("\(appName(app)) exposes no menu bar", hint: "activate the app first; some background-only apps have no menus") }
    var path: [String] = []
    if let arr = a.d["path"] as? [Any] { path = arr.map { "\($0)" } }
    else if let s = a.str("path") { path = s.components(separatedBy: CharacterSet(charactersIn: ">›→")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
    var cur = bar
    var trail: [String] = []
    for seg in path {
        let kids = menuItems(cur).filter { !menuTitle($0).isEmpty }
        var scored = kids.map { ($0, matchScore(menuTitle($0), seg)) }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }
        if scored.isEmpty {
            // tolerate a longer query than the real title ('科學型' → '科學'), longest title wins
            scored = kids.filter { let t = norm(menuTitle($0)); return t.count >= 2 && norm(seg).hasPrefix(t) }
                .sorted { menuTitle($0).count > menuTitle($1).count }.map { ($0, 1) }
        }
        guard let hit = scored.first else {
            throw Fail("menu item '\(seg)' not found under '\(trail.joined(separator: " > ").isEmpty ? "menu bar" : trail.joined(separator: " > "))'",
                       extra: ["available": kids.map(menuTitle)])
        }
        cur = hit.0; trail.append(menuTitle(hit.0))
    }
    if action == "list" {
        let depth = a.int("depth") ?? (path.isEmpty ? 1 : 2)
        var lines: [String] = []
        func dump(_ el: AXUIElement, _ d: Int) {
            for it in menuItems(el) {
                let t = menuTitle(it)
                if t.isEmpty { continue }
                let en = AX.bool(it, "AXEnabled") ?? true
                let mark = (AX.str(it, "AXMenuItemMarkChar") ?? "").isEmpty ? "" : "✓ "
                let sc = shortcutStr(it)
                let hasSub = AX.children(it).contains { AX.str($0, "AXRole") == "AXMenu" }
                lines.append(String(repeating: "  ", count: d) + mark + t + (sc.isEmpty ? "" : "  [\(sc)]") + (hasSub ? "  ›" : "") + (en ? "" : "  (disabled)"))
                if d + 1 < depth && hasSub { dump(it, d + 1) }
            }
        }
        dump(cur, 0)
        return Reply(["action": "list", "app": appName(app), "path": trail], lines: lines)
    }
    guard !path.isEmpty else { throw Fail("menu click needs path, e.g. '檔案 > 儲存' or ['File','Save…']") }
    if a.bool("activate", true) && !isFront(app.processIdentifier) { _ = activateApp(app) }
    let enabled = AX.bool(cur, "AXEnabled") ?? true
    var j: [String: Any] = ["action": "click", "app": appName(app), "path": trail]
    if !enabled { throw Fail("menu item '\(trail.joined(separator: " > "))' is disabled right now", extra: j) }
    if AX.children(cur).contains(where: { AX.str($0, "AXRole") == "AXMenu" }) {
        j["note"] = "item has a submenu; pressed it to open the submenu"
    }
    let e = AX.perform(cur, "AXPress")
    if e == .success { j["status"] = "done" }
    else if e == .cannotComplete { j["status"] = "sent_no_ack"; j["note"] = "app didn't answer in time — usually it opened a modal/dialog. Verify with observe or dialog inspect." }
    else { throw Fail("menu press failed: \(AX.errText(e))", extra: j) }
    j["method"] = "AXPress on menu item"
    if a.bool("report_state", true) { j["state_after"] = uiState(app.processIdentifier) }
    return Reply(j)
}

// MARK: - dialog

struct Dialog { let el: AXUIElement; let kind: String; let window: AXUIElement; let app: NSRunningApplication }

func findDialogs(_ app: NSRunningApplication) -> [Dialog] {
    let ae = AX.app(app.processIdentifier)
    var wins = AX.elements(ae, "AXWindows")
    if let f = AX.element(ae, "AXFocusedWindow"), let i = wins.firstIndex(where: { CFEqual($0, f) }) { wins.insert(wins.remove(at: i), at: 0) }
    var out: [Dialog] = []
    func kids(_ v: CFTypeRef?) -> [AXUIElement] {
        guard let v = v, CFGetTypeID(v) == CFArrayGetTypeID() else { return [] }
        return (v as! [AnyObject]).compactMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil }
    }
    func sheets(_ children: [AXUIElement], _ w: AXUIElement, _ depth: Int) {
        guard depth < 4 else { return }
        for c in children where AX.str(c, "AXRole") == "AXSheet" {
            sheets(AX.children(c), w, depth + 1)       // deepest sheet first
            out.append(Dialog(el: c, kind: "sheet", window: w, app: app))
        }
    }
    for w in wins {
        let m = AX.multi(w, ["AXSubrole", "AXCancelButton", "AXDefaultButton", "AXChildren"])
        sheets(kids(m["AXChildren"]), w, 0)
        let sr = (m["AXSubrole"] as? String) ?? ""
        if sr == "AXDialog" || sr == "AXSystemDialog" || sr == "AXSystemFloatingWindow"
            || (m["AXCancelButton"] != nil && m["AXDefaultButton"] != nil) {
            out.append(Dialog(el: w, kind: sr.isEmpty ? "dialog-window" : sr, window: w, app: app))
        }
    }
    return out
}

func locateDialog(_ a: Args) throws -> Dialog {
    var apps: [NSRunningApplication] = []
    if let s = a.str("app") { apps = [try requireApp(s)] }
    else {
        if let p = frontmostPid(), let f = NSRunningApplication(processIdentifier: p) { apps.append(f) }
        apps += regularApps().filter { !apps.contains($0) }
        apps += NSWorkspace.shared.runningApplications.filter {
            ["com.apple.UserNotificationCenter", "com.apple.SecurityAgent", "com.apple.CoreServicesUIAgent"].contains($0.bundleIdentifier ?? "")
        }
    }
    let wait = a.num("timeout") ?? 2
    var found: Dialog?
    waitUntil(wait, interval: 0.2) {
        for ap in apps { if let d = findDialogs(ap).first { found = d; return true } }
        return false
    }
    guard let d = found else {
        throw Fail("no dialog/sheet found\(a.str("app").map { " in \($0)" } ?? "")",
                   hint: "open it first (e.g. menu path '檔案 > 儲存' or hotkey cmd+s), or check observe")
    }
    return d
}

struct DialogScan { let nodes: [Node]; let textFields: [Node]; let messages: [String] }

func scanDialog(_ d: Dialog) -> DialogScan {
    var msgs: [String] = []
    let res = walkTree(d.el, maxDepth: 30, maxNodes: 3000, timeBudget: 4, keep: { n in
        if n.role == "AXStaticText" && !n.label.isEmpty && n.depth <= 12 && msgs.count < 12 { msgs.append(n.label) }
        return n.interactive
    }, stopAfter: 200)
    let deduped = dedupeWrappers(res.nodes)
    return DialogScan(nodes: deduped,
                      textFields: deduped.filter { ["AXTextField", "AXComboBox", "AXTextArea"].contains($0.role) },
                      messages: msgs)
}

func describeDialog(_ d: Dialog, scan preScan: DialogScan? = nil, wantLines: Bool = true, coords: Bool = false) -> ([String: Any], [String], DialogScan) {
    let sc = preScan ?? scanDialog(d)
    var lines: [String] = []
    if wantLines {
        for n in sc.nodes { lines.append(nodeLine(registerNode(n, pid: d.app.processIdentifier), n, coords: coords)) }
    }
    var j: [String: Any] = ["app": appName(d.app), "kind": d.kind, "title": AX.str(d.el, "AXTitle") ?? AX.str(d.window, "AXTitle") ?? ""]
    if !sc.messages.isEmpty { j["message"] = sc.messages.prefix(6).joined(separator: " | ") }
    if let db = (try? dialogButton(d, "default", nodes: sc.nodes)) { j["default_button"] = AX.str(db, "AXTitle") ?? "" }
    if let cb = (try? dialogButton(d, "cancel", nodes: sc.nodes)) { j["cancel_button"] = AX.str(cb, "AXTitle") ?? "" }
    if let nameField = sc.textFields.first(where: { $0.identifier == "saveAsNameTextField" }) {
        j["file_panel"] = "save"; j["filename"] = nameField.value ?? ""
    } else if sc.nodes.contains(where: { $0.role == "AXOutline" || $0.role == "AXBrowser" || $0.identifier == "PathControl" }) {
        j["file_panel"] = "open"
    }
    return (j, lines, sc)
}

func dialogButton(_ d: Dialog, _ name: String, nodes preNodes: [Node]? = nil) throws -> AXUIElement {
    let n = norm(name)
    if ["default", "ok", "confirm", "primary"].contains(n), let b = AX.element(d.el, "AXDefaultButton") ?? AX.element(d.window, "AXDefaultButton") { return b }
    if n == "cancel", let b = AX.element(d.el, "AXCancelButton") ?? AX.element(d.window, "AXCancelButton") { return b }
    let nodes = preNodes ?? scanDialog(d).nodes
    if ["default", "confirm", "primary"].contains(n) {
        let buttons = nodes.filter { $0.role == "AXButton" && $0.enabled }
        for w in ["儲存", "存儲", "save", "打開", "開啟", "open", "選擇", "choose", "好", "確定", "ok", "繼續", "continue", "取代", "replace"] {
            if let b = buttons.first(where: { matchScore($0.label, w) >= 2 }) { return b.el }
        }
    }
    let synonyms: [String: [String]] = [
        "save": ["儲存", "存儲", "save"], "cancel": ["取消", "cancel"], "ok": ["好", "確定", "ok", "確認"],
        "open": ["打開", "開啟", "open"], "replace": ["取代", "替換", "replace"], "delete": ["刪除", "delete"],
        "don't save": ["不儲存", "不要儲存", "don't save", "delete"],
    ]
    let wanted = [name] + (synonyms[n] ?? [])
    let buttons = nodes.filter { $0.role == "AXButton" }
    for w in wanted {
        if let b = buttons.map({ ($0, matchScore($0.label, w)) }).filter({ $0.1 > 0 }).max(by: { $0.1 < $1.1 }) { return b.0.el }
    }
    throw Fail("no button '\(name)' in dialog", extra: ["buttons": buttons.map { $0.label }])
}

func pressAndConfirmGone(_ d: Dialog, _ btn: AXUIElement) -> [String: Any] {
    var j: [String: Any] = ["button": AX.str(btn, "AXTitle") ?? ""]
    let e = AX.perform(btn, "AXPress")
    j["press"] = e == .success ? "done" : (e == .cannotComplete ? "sent_no_ack" : AX.errText(e))
    if e != .success && e != .cannotComplete, let f = AX.frame(btn) {
        try? clickMouse(at: center(f), button: "left", count: 1, flags: []); j["press"] = "mouse-click fallback"
    }
    j["dialog_closed"] = waitUntil(2.5, interval: 0.1) { !AX.isAlive(d.el) || AX.str(d.el, "AXRole") == nil }
    return j
}

func setTextField(_ f: AXUIElement, _ text: String, pid: pid_t) -> (Bool, String) {
    _ = AX.setBool(f, "AXFocused", true)
    if AX.set(f, "AXValue", text as CFString) == .success {
        usleep(100000)
        if AX.valueString(AX.attr(f, "AXValue")) == text { return (true, "AXValue") }
    }
    _ = AX.setBool(f, "AXFocused", true)
    if let fr = AX.frame(f) { try? clickMouse(at: center(fr), button: "left", count: 1, flags: []) }
    postKey(0, flags: .maskCommand)
    _ = try? pasteText(text, pid: nil)
    usleep(150000)
    return (AX.valueString(AX.attr(f, "AXValue")) == text, "select-all + paste")
}

func goToFolder(_ d: Dialog, _ dir: String) throws -> [String: Any] {
    let pid = d.app.processIdentifier
    var j: [String: Any] = ["path": dir]
    if !isFront(pid) { _ = activateApp(d.app) }
    _ = AX.setBool(d.window, "AXMain", true); AX.perform(d.window, "AXRaise")
    func allTextFields() -> [AXUIElement] {
        var out: [AXUIElement] = []
        for w in AX.elements(AX.app(pid), "AXWindows") {
            out += walkTree(w, maxDepth: 40, maxNodes: 4000, timeBudget: 3, wantActions: false, resolveLabels: false,
                            keep: { ["AXTextField", "AXComboBox"].contains($0.role) }).nodes.map { $0.el }
        }
        return out
    }
    let before = allTextFields()
    postKey(5, flags: [.maskCommand, .maskShift]) // cmd+shift+g
    var field: AXUIElement?
    waitUntil(3, interval: 0.15) {
        field = allTextFields().first { f in !before.contains { CFEqual($0, f) } }
        return field != nil
    }
    guard let f = field else { throw Fail("'Go to folder' field did not appear after ⌘⇧G", hint: "make sure the dialog is a file open/save panel and is frontmost") }
    let (ok, how) = setTextField(f, dir, pid: pid)
    j["entered_via"] = how
    if !ok { j["warning"] = "could not verify path text in the go-to field" }
    usleep(250000)
    postKey(36, flags: [])
    j["field_closed"] = waitUntil(3, interval: 0.1) { !AX.isAlive(f) || AX.str(f, "AXRole") == nil }
    if !(j["field_closed"] as? Bool ?? false) {
        postKey(36, flags: []); j["field_closed"] = waitUntil(2) { !AX.isAlive(f) }
    }
    if !(j["field_closed"] as? Bool ?? false) { throw Fail("go-to-folder sheet stayed open (path may not exist: \(dir))", extra: j) }
    usleep(300000)
    return j
}

func toolDialog(_ a: Args) throws -> Reply {
    let action = (a.str("action") ?? "inspect").lowercased()
    let d = try locateDialog(a)
    let wantLines = action == "inspect" || action == "list"
    var (j, lines, sc) = describeDialog(d, wantLines: wantLines, coords: a.bool("coords", false))
    j["action"] = action
    switch action {
    case "inspect", "list":
        return Reply(j, lines: lines)
    case "click", "press":
        guard let b = a.str("button") else { throw Fail("dialog click needs button (label, or default/cancel)") }
        let btn = try dialogButton(d, b, nodes: sc.nodes)
        j.merge(pressAndConfirmGone(d, btn)) { _, n in n }
        if !(j["dialog_closed"] as? Bool ?? false) {
            // a follow-up sheet may have appeared (e.g. replace?) — report it
            if let nd = findDialogs(d.app).first { j["next_dialog"] = describeDialog(nd, wantLines: false).0 }
            j["note"] = "dialog still present after press (it may have shown a follow-up question)"
        }
        if a.bool("report_state", true) { j["state_after"] = uiState(d.app.processIdentifier, settleMs: 0) }
        return Reply(j)
    case "set_filename", "input", "type":
        guard let text = a.rawStr("filename") ?? a.rawStr("text") else { throw Fail("needs filename/text") }
        let tfs = sc.textFields
        let field: Node?
        if let fid = a.str("field") { field = tfs.first { matchScore($0.label, fid) > 0 || $0.identifier == fid } }
        else { field = tfs.first { $0.identifier == "saveAsNameTextField" } ?? tfs.first }
        guard let f = field else { throw Fail("dialog has no text field", extra: j) }
        let (ok, how) = setTextField(f.el, text, pid: d.app.processIdentifier)
        j["entered_via"] = how; j["value_after"] = AX.valueString(AX.attr(f.el, "AXValue"))
        if !ok { j["ok"] = false; j["reason"] = "field value did not match after writing" }
        return Reply(j)
    case "set_path", "goto", "navigate":
        guard let p = a.str("path") else { throw Fail("set_path needs path") }
        j.merge(try goToFolder(d, (p as NSString).expandingTildeInPath)) { _, n in n }
        return Reply(j)
    case "save_as", "save":
        guard let p0 = a.str("path") else { throw Fail("save_as needs path (full file path)") }
        let p = (p0 as NSString).expandingTildeInPath
        let dir = (p as NSString).deletingLastPathComponent, name = (p as NSString).lastPathComponent
        let started = Date().addingTimeInterval(-1)
        func freshFile(_ path: String) -> Bool {
            guard let at = try? FileManager.default.attributesOfItem(atPath: path), let m = at[.modificationDate] as? Date else { return false }
            return m >= started
        }
        var steps: [String] = []
        if !dir.isEmpty && p.hasPrefix("/") {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue else { throw Fail("folder does not exist: \(dir)") }
            _ = try goToFolder(d, dir); steps.append("go to folder ✓")
        }
        // the dialog element may have been rebuilt; re-locate
        let d2 = (try? locateDialog(Args(["app": "\(d.app.processIdentifier)"]))) ?? d
        let sc2 = scanDialog(d2)
        guard let nameField = sc2.textFields.first(where: { $0.identifier == "saveAsNameTextField" }) ?? sc2.textFields.first else { throw Fail("save panel has no filename field", extra: j) }
        let (ok, how) = setTextField(nameField.el, name, pid: d.app.processIdentifier)
        steps.append("filename via \(how) " + (ok ? "✓" : "✗"))
        if !ok { throw Fail("could not set filename", extra: ["steps": steps]) }
        let btn = try dialogButton(d2, "default", nodes: sc2.nodes)
        var r = pressAndConfirmGone(d2, btn)
        steps.append("press \(r["button"] ?? "")")
        if !(r["dialog_closed"] as? Bool ?? false) || !findDialogs(d.app).isEmpty {
            sleepS(0.3)
            if let nd = findDialogs(d.app).first {
                let (nj, _, nsc) = describeDialog(nd, wantLines: false)
                if a.bool("overwrite", false), let rb = try? dialogButton(nd, "replace", nodes: nsc.nodes) {
                    r = pressAndConfirmGone(nd, rb); steps.append("confirm replace")
                } else if nd.kind == "sheet" && !CFEqual(nd.el, d2.el) {
                    j["steps"] = steps; j["follow_up_dialog"] = nj
                    throw Fail("a follow-up question appeared (file exists or format choice)", hint: "use dialog click with one of its buttons, or retry with overwrite:true", extra: j)
                }
            }
        }
        j["steps"] = steps
        if p.hasPrefix("/") {
            let exists = waitUntil(4, interval: 0.2) { freshFile(p) }
            j["file_exists"] = exists
            if !exists {
                // app may have appended an extension — only count files written by this save
                let siblings = (try? FileManager.default.contentsOfDirectory(atPath: dir))?.filter { $0.hasPrefix((name as NSString).deletingPathExtension) && freshFile(dir + "/" + $0) } ?? []
                j["ok"] = siblings.isEmpty ? false : true
                if siblings.isEmpty { j["reason"] = "file not found after saving" } else { j["saved_as"] = siblings }
            }
        }
        return Reply(j)
    default:
        throw Fail("unknown dialog action '\(action)'", hint: "inspect | click | set_filename | set_path | save_as")
    }
}

// MARK: - clipboard

func toolClipboard(_ a: Args) throws -> Reply {
    let action = (a.str("action") ?? "get").lowercased()
    switch action {
    case "get", "read":
        let s = Clip.get()
        let types = Clip.pb.types?.map { $0.rawValue } ?? []
        return Reply(["action": "get", "text": s as Any, "has_text": s != nil, "types": Array(types.prefix(12)), "change_count": Clip.pb.changeCount])
    case "set", "write":
        guard let t = a.rawStr("text") else { throw Fail("clipboard set needs text") }
        guard Clip.set(t) else { throw Fail("clipboard write failed") }
        let back = Clip.get()
        return Reply(["action": "set", "chars": t.count, "verified": back == t])
    case "clear":
        Clip.pb.clearContents()
        return Reply(["action": "clear", "verified": Clip.get() == nil])
    default: throw Fail("action must be get | set | clear")
    }
}

// MARK: - wait_for

func toolWaitFor(_ a: Args) throws -> Reply {
    let timeout = min(a.num("timeout") ?? 10, 300)
    let gone = a.bool("gone", false)
    let interval = a.num("interval") ?? (a.has("ocr_text") ? 0.8 : 0.25)
    var conds: [String] = []
    var lastState: [String: Any] = [:]
    var found: [String: Any] = [:]
    var checks: [() -> Bool] = []

    if let s = a.str("app_running") {
        conds.append("app_running=\(s)")
        checks.append { findRunningApp(s) != nil }
    }
    if let s = a.str("app_frontmost") {
        conds.append("app_frontmost=\(s)")
        checks.append { findRunningApp(s).map { isFront($0.processIdentifier) } ?? false }
    }
    if let t = a.str("window") ?? a.str("window_title") {
        conds.append("window~\(t)")
        let appSpec = a.str("app")
        checks.append {
            // an explicitly named app that isn't running yet must not fall back to other apps
            if appSpec != nil && appSpec.flatMap(findRunningApp) == nil { lastState["app"] = "not running yet"; return false }
            let apps = appSpec.flatMap(findRunningApp).map { [$0] } ?? regularApps()
            for ap in apps { if let w = windowsOf(ap).first(where: { matchScore($0.title, t) > 0 }) { found["window"] = w.dict; return true } }
            lastState["windows"] = apps.prefix(3).flatMap { windowsOf($0).map { $0.title } }
            return false
        }
    }
    if let t = a.str("element") ?? a.str("text") {
        conds.append("element~\(t)")
        let appSpec = a.str("app")
        let regTarget = t.range(of: "^[et][0-9]+$", options: .regularExpression) != nil ? Registry.shared.get(t) : nil
        checks.append {
            if case .ax(let el, _) = regTarget {
                guard AX.isAlive(el) else { return false }
                let (n, _) = makeNode(el, depth: 0, wantActions: false)
                if let f = n.frame, f.width < 1 && f.height < 1 { return false }
                found["element"] = t; found["match"] = nodeDict(n)
                return true
            }
            let query: String
            if case .rect(_, _, let txt) = regTarget { query = txt } else { query = t }
            if appSpec != nil && appSpec.flatMap(findRunningApp) == nil { lastState["app"] = "not running yet"; return false }
            guard let ap = appSpec.flatMap(findRunningApp) ?? frontmostPid().flatMap({ NSRunningApplication(processIdentifier: $0) }) else { return false }
            let ms = searchElements(pid: ap.processIdentifier, text: query, timeBudget: 2).filter { $0.score >= 10 }
            if let m = ms.first {
                found["element"] = registerNode(m.node, pid: ap.processIdentifier); found["match"] = nodeDict(m.node); return true
            }
            return false
        }
    }
    if let t = a.str("ocr_text") {
        conds.append("ocr~\(t)")
        let appSpec = a.str("app")
        checks.append {
            if appSpec != nil && appSpec.flatMap(findRunningApp) == nil { lastState["app"] = "not running yet"; return false }
            var rect = displays().first?.1 ?? .zero; var wid: CGWindowID?; var pid: pid_t?
            if let s = appSpec, let ap = findRunningApp(s), let w = try? resolveWindow(Args(["app": "\(ap.processIdentifier)"]), requireOne: false), let f = w.frame, !w.minimized {
                rect = f; wid = w.id; pid = ap.processIdentifier
            }
            guard let shot = try? capture(rect: rect, windowID: wid), let items = try? runOCR(shot, fast: false) else { return false }
            let hits = ocrFind(items, t, shotRect: shot.rect)
            if let h = hits.first {
                found["element"] = Registry.shared.add(.rect(h.1, pid, h.0.text), prefix: "t"); found["match"] = ["text": h.0.text, "frame": h.1]; return true
            }
            lastState["ocr_sample"] = items.prefix(8).map { $0.text }
            return false
        }
    }
    if a.bool("dialog", false) {
        conds.append("dialog")
        let appSpec = a.str("app")
        checks.append {
            if appSpec != nil && appSpec.flatMap(findRunningApp) == nil { lastState["app"] = "not running yet"; return false }
            let apps = appSpec.flatMap(findRunningApp).map { [$0] } ?? regularApps()
            for ap in apps { if let d = findDialogs(ap).first { found["dialog"] = describeDialog(d, wantLines: false).0; return true } }
            return false
        }
    }
    guard !checks.isEmpty else { throw Fail("wait_for needs a condition: window, element/text, ocr_text, dialog, app_running, app_frontmost") }
    let start = Date()
    let met = waitUntil(timeout, interval: interval) {
        found = [:]
        let all = checks.allSatisfy { $0() }
        return gone ? !all : all
    }
    var j: [String: Any] = ["conditions": conds, "gone": gone, "met": met, "elapsed_s": Date().timeIntervalSince(start)]
    if met { j.merge(found) { _, n in n } }
    else { j["ok"] = false; j["reason"] = "timed out after \(timeout)s"; j["last_state"] = lastState }
    return Reply(j)
}

// MARK: - Tool registry

struct ToolDef {
    let name: String
    let description: String
    let props: [String: Any]
    let required: [String]
    let needsAX: Bool
    let handler: (Args) throws -> Reply
    var schema: [String: Any] {
        ["name": name, "description": description,
         "inputSchema": ["type": "object", "properties": props, "required": required]]
    }
}

func P(_ type: String, _ desc: String, _ extra: [String: Any] = [:]) -> [String: Any] {
    var d: [String: Any] = ["description": desc]
    if type.contains("|") { d["type"] = type.split(separator: "|").map(String.init) } else { d["type"] = type }
    d.merge(extra) { _, n in n }
    return d
}

let appP = P("string", "App name, bundle id or pid")
let elemP = P("string", "Id from observe (e12 / t5)")
func E(_ desc: String, _ values: [String]) -> [String: Any] { P("string", desc, ["enum": values]) }

let tools: [ToolDef] = [
    ToolDef(name: "permissions",
            description: "Check Accessibility + Screen Recording permission of the host app and how to enable.",
            props: ["request": P("boolean", "Prompt system dialog"),
                    "open_settings": E("Open System Settings pane", ["accessibility", "screen_recording"])],
            required: [], needsAX: false, handler: toolPermissions),
    ToolDef(name: "app",
            description: "list | launch (starts or brings forward, waits for window) | activate (unhide + unminimize + front, verified) | hide | unhide | quit (reports blocking dialog; force:true kills).",
            props: ["action": E("Action", ["list", "launch", "activate", "hide", "unhide", "quit"]),
                    "app": P("string", "App name, bundle id, pid or .app path"),
                    "force": P("boolean", "quit: force-terminate"),
                    "timeout": P("number", "Seconds (default 10)")],
            required: ["action"], needsAX: false, handler: toolApp),
    ToolDef(name: "window",
            description: "list (window_id, title, frame, MINIMIZED) | focus (unminimize + raise, verified) | move x,y | resize width,height | set_frame | minimize | close.",
            props: ["action": E("Action", ["list", "focus", "move", "resize", "set_frame", "minimize", "close"]),
                    "app": appP, "title": P("string", "Title (partial)"), "window_id": P("integer", "From list"),
                    "x": P("number", "Screen x"), "y": P("number", "Screen y"),
                    "width": P("number", "Width"), "height": P("number", "Height")],
            required: ["action"], needsAX: true, handler: toolWindow),
    ToolDef(name: "observe",
            description: "START HERE. Text list of controls (`e12 Button \"Save\"`), no image. If sparse (canvas/games/VMs) retry with ocr:true (text → t-ids) or screenshot:true (≤1280px grid; labels = screen x/y). app:'screen' = display.",
            props: ["app": P("string", "App or 'screen' (default frontmost)"),
                    "title": P("string", "Window title"), "window_id": P("integer", "Window id"),
                    "ocr": P("boolean", "OCR text (ids t#)"), "screenshot": P("boolean", "Grid image (≤1280px)"),
                    "coords": P("boolean", "Include @(x,y wxh)"),
                    "interactive_only": P("boolean", "Controls only (default true); false = all labelled"),
                    "max_elements": P("integer", "Cap (default 300)"), "max_depth": P("integer", "Depth (default 30)"),
                    "region": P("object", "{x,y,width,height} screen rect"),
                    "format": E("Image format", ["jpeg", "png"]), "grid": P("boolean", "Draw grid (default true)"),
                    "engine": E("Capture engine", ["auto", "cli", "sck", "cg"])],
            required: [], needsAX: true, handler: toolObserve),
    ToolDef(name: "click",
            description: "Click ONE target: element (e#/t# id) OR text (label; OCR fallback) OR x+y. Drag: add to_element / to_text / to_x+to_y. Returns state_after.",
            props: ["element": elemP, "text": P("string", "Visible label/text"), "app": appP,
                    "x": P("number", "Screen x"), "y": P("number", "Screen y"),
                    "button": E("Button", ["left", "right", "middle", "double"]),
                    "modifiers": P("string", "e.g. 'cmd+shift'"),
                    "index": P("integer", "Match rank (0 = best)"),
                    "to_element": elemP, "to_text": P("string", "Drag target text"), "to_x": P("number", "Drag x"), "to_y": P("number", "Drag y"),
                    "prefer": E("auto = AXPress first; mouse = cursor event", ["auto", "mouse"]),
                    "force": P("boolean", "Ignore disabled/covered")],
            required: [], needsAX: true, handler: toolClick),
    ToolDef(name: "set_value",
            description: "Set control directly: text field, slider (number), checkbox/switch (true/false), popup (option). Verified.",
            props: ["element": elemP, "label": P("string", "Control label if no id"), "app": appP,
                    "value": P("string", "Text, number, true/false, or option")],
            required: ["value"], needsAX: true, handler: toolSetValue),
    ToolDef(name: "type_text",
            description: "Type into focused field or element. Non-ASCII/IME → clipboard paste (restored). Verified.",
            props: ["text": P("string", "Text to type"), "element": elemP, "app": appP,
                    "press_enter": P("boolean", "Press Return after"), "clear": P("boolean", "Select-all + delete first"),
                    "method": E("Method", ["auto", "keys", "paste"]),
                    "background": P("boolean", "Post to process without focus")],
            required: ["text"], needsAX: true, handler: toolTypeText),
    ToolDef(name: "hotkey",
            description: "Press shortcut or key sequence: 'cmd+c', 'cmd+shift+g', 'return', 'escape', 'cmd+a, delete'.",
            props: ["keys": P("string", "Combo or comma-separated list"), "app": appP,
                    "repeat": P("integer", "Repeat count"), "background": P("boolean", "Send without focusing")],
            required: ["keys"], needsAX: true, handler: toolHotkey),
    ToolDef(name: "scroll",
            description: "Scroll up/down/left/right over element, text, x+y, or window center. Reports moved.",
            props: ["direction": E("Direction", ["up", "down", "left", "right"]), "amount": P("integer", "Lines (default 5)"),
                    "element": elemP, "text": P("string", "Target text"), "x": P("number", "Screen x"), "y": P("number", "Screen y"), "app": appP],
            required: ["direction"], needsAX: true, handler: toolScroll),
    ToolDef(name: "menu",
            description: "Menu bar without mouse: list | click path 'File > Save' / '檔案 > 儲存' (partial match OK).",
            props: ["app": appP, "action": E("Action", ["list", "click"]), "path": P("string", "Path joined by >"),
                    "depth": P("integer", "list depth")],
            required: [], needsAX: true, handler: toolMenu),
    ToolDef(name: "dialog",
            description: "Sheets/dialogs: inspect | click button (label or default/cancel) | set_filename | set_path (⌘⇧G) | save_as full path (folder + name + Save, verified; overwrite:true replaces).",
            props: ["action": E("Action", ["inspect", "click", "set_filename", "set_path", "save_as"]), "app": appP,
                    "button": P("string", "Label or default/cancel"), "filename": P("string", "File name"),
                    "path": P("string", "Folder or full file path"),
                    "overwrite": P("boolean", "Confirm Replace"), "timeout": P("number", "Wait seconds (default 2)")],
            required: [], needsAX: true, handler: toolDialog),
    ToolDef(name: "clipboard",
            description: "get | set text | clear clipboard.",
            props: ["action": E("Action", ["get", "set", "clear"]), "text": P("string", "Text for set")],
            required: ["action"], needsAX: false, handler: toolClipboard),
    ToolDef(name: "wait_for",
            description: "Wait instead of sleeping: text (control label/value), window (title), ocr_text, dialog:true, app_running, app_frontmost. gone:true waits for disappearance.",
            props: ["app": appP, "text": P("string", "Control label/value"), "window": P("string", "Window title"),
                    "ocr_text": P("string", "On-screen text"), "dialog": P("boolean", "Dialog/sheet open"),
                    "app_running": P("string", "App name"), "app_frontmost": P("string", "App name"),
                    "gone": P("boolean", "Wait until gone"), "timeout": P("number", "Seconds (default 10)")],
            required: [], needsAX: true, handler: toolWaitFor),
    ToolDef(name: "batch",
            description: "Run steps in one call: [{\"tool\":\"click\",\"args\":{\"element\":\"e5\"}},{\"tool\":\"type_text\",\"args\":{\"text\":\"hi\",\"press_enter\":true}}]. Stops on error or unexpected dialog.",
            props: ["steps": P("array", "{tool, args} items", ["items": ["type": "object"]]),
                    "stop_on_dialog": P("boolean", "Stop if unexpected dialog opens (default true)")],
            required: ["steps"], needsAX: true, handler: toolBatch),
]

let liteTools: Set<String> = ["app", "observe", "click", "type_text", "hotkey", "dialog", "wait_for", "menu"]
var activeTools: [ToolDef] {
    let profile = (ProcessInfo.processInfo.environment["MAC_PILOT_PROFILE"] ?? (CommandLine.arguments.contains("--lite") ? "lite" : "full")).lowercased()
    return profile == "lite" ? tools.filter { liteTools.contains($0.name) } : tools
}

let argAliases: [String: [String: String]] = [
    "app": ["name": "app", "app_name": "app", "application": "app", "bundle_id": "app", "path": "app"],
    "window": ["name": "app", "app_name": "app", "application": "app", "id": "window_id", "w": "width", "h": "height"],
    "observe": ["name": "app", "app_name": "app", "application": "app"],
    "click": ["name": "app", "app_name": "app", "application": "app", "label": "text", "id": "element"],
    "set_value": ["name": "app", "app_name": "app", "application": "app", "id": "element", "text": "label"],
    "type_text": ["name": "app", "app_name": "app", "application": "app", "id": "element", "value": "text"],
    "hotkey": ["name": "app", "app_name": "app", "application": "app", "key": "keys", "combo": "keys", "shortcut": "keys"],
    "scroll": ["name": "app", "app_name": "app", "application": "app", "id": "element", "label": "text"],
    "menu": ["name": "app", "app_name": "app", "application": "app"],
    "dialog": ["name": "app", "app_name": "app", "application": "app", "label": "button"],
    "wait_for": ["name": "app", "app_name": "app", "application": "app", "element": "text", "window_title": "window"],
]

let extraKnownArgs: [String: Set<String>] = [
    "app": ["include_background", "activate", "wait_for_window", "launch_if_needed", "restore"],
    "window": ["index"],
    "observe": ["full_screen", "display", "index", "ax", "time_budget", "restore", "languages", "ocr_fast", "min_confidence", "max_width"],
    "click": ["count", "double", "activate", "duration", "ocr_fallback", "report_state"],
    "type_text": ["delay_ms", "report_state"],
    "hotkey": ["delay_ms", "report_state"],
    "scroll": ["index", "ocr_fallback", "activate", "force", "pixels"],
    "menu": ["activate", "report_state"],
    "dialog": ["text", "field", "coords", "report_state"],
    "wait_for": ["interval", "element"],
]

func toolBatch(_ a: Args) throws -> Reply {
    guard let steps = a.d["steps"] as? [Any], !steps.isEmpty else { throw Fail("batch needs steps: [{tool, args}]") }
    if steps.count > 25 { throw Fail("batch is limited to 25 steps") }
    var results: [[String: Any]] = []
    var stopped: String?
    var lastTool = ""
    for (i, raw) in steps.enumerated() {
        guard let st = raw as? [String: Any], let name = st["tool"] as? String else { stopped = "step \(i) is not {tool, args}"; break }
        if name == "batch" { stopped = "nested batch not allowed"; break }
        var args = st["args"] as? [String: Any] ?? [:]
        if ["click", "type_text", "hotkey", "menu", "dialog"].contains(name) { args["report_state"] = false }
        let r = callTool(name, args)
        lastTool = name
        var c = r.json
        c.removeValue(forKey: "tool"); c["step"] = i; c["tool"] = name
        if !r.lines.isEmpty { c["lines"] = Array(r.lines.prefix(60)) }
        results.append(c)
        if r.isError { stopped = "step \(i) (\(name)) failed: \(r.json["reason"] ?? "")"; break }
        if a.bool("stop_on_dialog", true), i < steps.count - 1, !["dialog", "wait_for"].contains(name) {
            let next = (steps[i + 1] as? [String: Any])?["tool"] as? String
            if next != "dialog", next != "wait_for" {
                if name == "menu" || name == "hotkey" { usleep(60000) }
                let targetApp = (args["app"] as? String).flatMap(findRunningApp) ?? frontmostPid().flatMap { NSRunningApplication(processIdentifier: $0) }
                if let ap = targetApp, !findDialogs(ap).isEmpty {
                    stopped = "a dialog appeared after step \(i) — remaining steps skipped"; break
                }
            }
        }
    }
    let settle = ["observe", "wait_for", "dialog", "window", "app", "permissions", "clipboard"].contains(lastTool) ? 0 : 80
    var j: [String: Any] = ["steps_run": results.count, "steps_total": steps.count, "results": results, "state_after": uiState(nil, settleMs: settle)]
    if let s = stopped { j["ok"] = false; j["reason"] = s }
    return Reply(j)
}

func callTool(_ name: String, _ args0: [String: Any]) -> Reply {
    guard let t = tools.first(where: { $0.name == name }) else {
        return Reply(["ok": false, "reason": "unknown tool '\(name)'", "available": tools.map { $0.name }])
    }
    var args = args0
    for (from, to) in argAliases[name] ?? [:] where args[from] != nil && args[to] == nil {
        // wait_for.element / click.id etc.: accept common mix-ups, keep e#/t# ids intact for wait_for
        if name == "wait_for" && from == "element", let v = args[from] as? String, v.range(of: "^[et][0-9]+$", options: .regularExpression) != nil { continue }
        args[to] = args.removeValue(forKey: from)
    }
    let known = Set(t.props.keys).union(extraKnownArgs[name] ?? [])
    let unknown = args.keys.filter { !known.contains($0) }.sorted()
    let screenOnly = name == "observe" && ((args["app"] as? String)?.lowercased() == "screen" || args["region"] != nil)
    if t.needsAX && !screenOnly && !AXIsProcessTrusted() {
        let host = responsibleApp()
        return Reply(["ok": false, "tool": name,
                      "reason": "Accessibility permission is not granted to '\(host?.name ?? "host app")'",
                      "hint": "System Settings > Privacy & Security > Accessibility: add & enable \(host?.path ?? "the host app"), then retry. Open: open \"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility\""])
    }
    let start = Date()
    do {
        var r = try t.handler(Args(args))
        r.json["tool"] = name
        if !unknown.isEmpty { r.json["ignored_args"] = unknown }
        r.json["ms"] = Int(Date().timeIntervalSince(start) * 1000)
        return r
    } catch let f as Fail {
        var j: [String: Any] = ["ok": false, "tool": name, "reason": f.reason]
        if !unknown.isEmpty { j["ignored_args"] = unknown }
        if let h = f.hint { j["hint"] = h }
        j.merge(f.extra) { o, _ in o }
        j["ms"] = Int(Date().timeIntervalSince(start) * 1000)
        return Reply(j)
    } catch {
        return Reply(["ok": false, "tool": name, "reason": "\(error)"])
    }
}
