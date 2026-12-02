import Foundation
import AppKit
import Carbon

// MARK: - Key codes (ANSI positions; work for shortcuts regardless of input method)

let keyCodes: [String: CGKeyCode] = [
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
    "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
    "=": 24, "equal": 24, "9": 25, "7": 26, "-": 27, "minus": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32,
    "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "quote": 39, "k": 40, ";": 41, "semicolon": 41,
    "\\": 42, "backslash": 42, ",": 43, "comma": 43, "/": 44, "slash": 44, "n": 45, "m": 46, ".": 47, "period": 47,
    "`": 50, "grave": 50,
    "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51, "escape": 53, "esc": 53,
    "forwarddelete": 117, "fwddelete": 117, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
    "left": 123, "right": 124, "down": 125, "up": 126, "arrowleft": 123, "arrowright": 124, "arrowdown": 125, "arrowup": 126,
    "kpenter": 76, "help": 114,
    "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101, "f10": 109,
    "f11": 103, "f12": 111, "f13": 105, "f14": 107, "f15": 113,
    "capslock": 57,
]

let modifierNames: [String: CGEventFlags] = [
    "cmd": .maskCommand, "command": .maskCommand, "⌘": .maskCommand, "meta": .maskCommand, "super": .maskCommand,
    "shift": .maskShift, "⇧": .maskShift,
    "opt": .maskAlternate, "option": .maskAlternate, "alt": .maskAlternate, "⌥": .maskAlternate,
    "ctrl": .maskControl, "control": .maskControl, "⌃": .maskControl,
    "fn": .maskSecondaryFn,
]

func parseCombo(_ combo0: String) throws -> (CGKeyCode, CGEventFlags, String) {
    var combo = combo0.trimmingCharacters(in: .whitespaces).lowercased()
    var key = ""
    if combo.hasSuffix("++") { key = "="; combo = String(combo.dropLast(2)); combo += "+shift" }
    var parts = combo.split(separator: "+").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    if key.isEmpty {
        guard let last = parts.popLast() else { throw Fail("empty key combo '\(combo0)'") }
        key = last
    }
    var flags: CGEventFlags = []
    for p in parts {
        guard let f = modifierNames[p] else { throw Fail("unknown modifier '\(p)' in '\(combo0)'", hint: "use cmd, shift, opt/alt, ctrl, fn") }
        flags.insert(f)
    }
    let aliases = ["plus": "=", "space": "space", "ret": "return", "bksp": "delete", "pgup": "pageup", "pgdn": "pagedown", "del": "delete"]
    let k = aliases[key] ?? key
    guard let code = keyCodes[k] else {
        throw Fail("unknown key '\(key)' in '\(combo0)'", hint: "examples: return, escape, tab, space, delete, up/down/left/right, f1-f12, a-z, 0-9")
    }
    if ["f1","f2","f3","f4","f5","f6","f7","f8","f9","f10","f11","f12","left","right","up","down","home","end","pageup","pagedown","forwarddelete"].contains(k) {
        flags.insert(.maskSecondaryFn)
        if ["left","right","up","down"].contains(k) { flags.insert(.maskNumericPad) }
    }
    return (code, flags, combo0)
}

let eventSource = CGEventSource(stateID: .hidSystemState)

func postKey(_ code: CGKeyCode, flags: CGEventFlags, pid: pid_t? = nil) {
    guard let down = CGEvent(keyboardEventSource: eventSource, virtualKey: code, keyDown: true),
          let up = CGEvent(keyboardEventSource: eventSource, virtualKey: code, keyDown: false) else { return }
    down.flags = flags; up.flags = flags
    if let p = pid { down.postToPid(p); usleep(12000); up.postToPid(p) }
    else { down.post(tap: .cghidEventTap); usleep(12000); up.post(tap: .cghidEventTap) }
    usleep(20000)
}

func typeUnicodeKeys(_ text0: String, delayMs: Int = 4, pid: pid_t? = nil) {
    let text = text0.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    for ch in text {
        if ch == "\n" || ch == "\r" { postKey(36, flags: [], pid: pid); continue }
        if ch == "\t" { postKey(48, flags: [], pid: pid); continue }
        let utf16 = Array(String(ch).utf16)
        guard let down = CGEvent(keyboardEventSource: eventSource, virtualKey: 0, keyDown: true),
              let up = CGEvent(keyboardEventSource: eventSource, virtualKey: 0, keyDown: false) else { continue }
        down.flags = []; up.flags = []
        down.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
        up.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
        if let p = pid { down.postToPid(p); up.postToPid(p) } else { down.post(tap: .cghidEventTap); up.post(tap: .cghidEventTap) }
        usleep(useconds_t(max(1, delayMs) * 1000))
    }
}

func currentInputSource() -> (id: String, asciiCapable: Bool) {
    guard let src = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return ("?", true) }
    var id = "?"
    if let p = TISGetInputSourceProperty(src, kTISPropertyInputSourceID) {
        id = Unmanaged<CFString>.fromOpaque(p).takeUnretainedValue() as String
    }
    var ascii = true
    if let p = TISGetInputSourceProperty(src, kTISPropertyInputSourceIsASCIICapable) {
        ascii = CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(p).takeUnretainedValue())
    }
    if TISGetInputSourceProperty(src, kTISPropertyInputModeID) != nil { ascii = false }
    return (id, ascii)
}

// MARK: - Mouse

func mouseButton(_ name: String) throws -> (CGMouseButton, CGEventType, CGEventType) {
    switch name.lowercased() {
    case "left", "": return (.left, .leftMouseDown, .leftMouseUp)
    case "right": return (.right, .rightMouseDown, .rightMouseUp)
    case "middle", "center": return (.center, .otherMouseDown, .otherMouseUp)
    default: throw Fail("unknown button '\(name)'", hint: "left | right | middle")
    }
}

func moveMouse(_ p: CGPoint) {
    CGEvent(mouseEventSource: eventSource, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(30000)
}

func clickMouse(at p: CGPoint, button: String, count: Int, flags: CGEventFlags) throws {
    let (btn, dt, ut) = try mouseButton(button)
    moveMouse(p)
    for i in 1...max(1, count) {
        guard let d = CGEvent(mouseEventSource: eventSource, mouseType: dt, mouseCursorPosition: p, mouseButton: btn),
              let u = CGEvent(mouseEventSource: eventSource, mouseType: ut, mouseCursorPosition: p, mouseButton: btn) else {
            throw Fail("could not create mouse event")
        }
        d.setIntegerValueField(.mouseEventClickState, value: Int64(i))
        u.setIntegerValueField(.mouseEventClickState, value: Int64(i))
        d.flags = flags; u.flags = flags
        d.post(tap: .cghidEventTap); usleep(25000); u.post(tap: .cghidEventTap)
        usleep(count > 1 ? 40000 : 30000)
    }
}

func dragMouse(from a: CGPoint, to b: CGPoint, button: String, duration: Double, flags: CGEventFlags) throws {
    let (btn, dt, ut) = try mouseButton(button)
    let dragType: CGEventType = btn == .left ? .leftMouseDragged : (btn == .right ? .rightMouseDragged : .otherMouseDragged)
    moveMouse(a)
    guard let d = CGEvent(mouseEventSource: eventSource, mouseType: dt, mouseCursorPosition: a, mouseButton: btn) else { throw Fail("mouse event failed") }
    d.flags = flags; d.post(tap: .cghidEventTap)
    usleep(80000)
    let steps = max(8, Int(duration * 60))
    for i in 1...steps {
        let t = CGFloat(i) / CGFloat(steps)
        let p = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        if let m = CGEvent(mouseEventSource: eventSource, mouseType: dragType, mouseCursorPosition: p, mouseButton: btn) {
            m.flags = flags; m.post(tap: .cghidEventTap)
        }
        usleep(useconds_t(duration / Double(steps) * 1_000_000))
    }
    usleep(60000)
    guard let u = CGEvent(mouseEventSource: eventSource, mouseType: ut, mouseCursorPosition: b, mouseButton: btn) else { throw Fail("mouse event failed") }
    u.flags = flags; u.post(tap: .cghidEventTap)
    usleep(50000)
}

func scrollWheel(at p: CGPoint, dx: Int32, dy: Int32, pixels: Bool) {
    moveMouse(p)
    let unit: CGScrollEventUnit = pixels ? .pixel : .line
    // send in small chunks so apps animate & accept it
    var rx = dx, ry = dy
    while rx != 0 || ry != 0 {
        let sx = rx == 0 ? 0 : (rx > 0 ? min(rx, pixels ? 40 : 3) : max(rx, pixels ? -40 : -3))
        let sy = ry == 0 ? 0 : (ry > 0 ? min(ry, pixels ? 40 : 3) : max(ry, pixels ? -40 : -3))
        CGEvent(scrollWheelEvent2Source: eventSource, units: unit, wheelCount: 2, wheel1: sy, wheel2: sx, wheel3: 0)?.post(tap: .cghidEventTap)
        rx -= sx; ry -= sy
        usleep(16000)
    }
}

func parseModifiers(_ list: [String]?) throws -> CGEventFlags {
    var f: CGEventFlags = []
    for m in list ?? [] {
        for part in m.lowercased().split(separator: "+") {
            guard let x = modifierNames[String(part).trimmingCharacters(in: .whitespaces)] else { throw Fail("unknown modifier '\(part)'") }
            f.insert(x)
        }
    }
    return f
}

// MARK: - Clipboard

typealias ClipSnapshot = [[(NSPasteboard.PasteboardType, Data)]]

enum Clip {
    static var pb: NSPasteboard { NSPasteboard.general }
    static func snapshot() -> ClipSnapshot {
        (pb.pasteboardItems ?? []).map { item in item.types.compactMap { t in item.data(forType: t).map { (t, $0) } } }
    }
    static func restore(_ s: ClipSnapshot) {
        pb.clearContents()
        if s.isEmpty { return }
        let items: [NSPasteboardItem] = s.map { pairs in
            let it = NSPasteboardItem()
            for (t, d) in pairs { it.setData(d, forType: t) }
            return it
        }
        pb.writeObjects(items)
    }
    static func set(_ text: String, transient: Bool = false) -> Bool {
        pb.clearContents()
        let it = NSPasteboardItem()
        it.setString(text, forType: .string)
        if transient {
            it.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
            it.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType"))
        }
        return pb.writeObjects([it])
    }
    static func get() -> String? { pb.string(forType: .string) }
}

/// Paste text via clipboard, restoring the user's clipboard afterwards.
func pasteText(_ text: String, pid: pid_t?, didChange: (() -> Bool)? = nil) throws -> [String: Any] {
    let snap = Clip.snapshot()
    guard Clip.set(text, transient: true) else { throw Fail("could not write to clipboard") }
    let cc = Clip.pb.changeCount
    usleep(30000)
    postKey(9, flags: .maskCommand, pid: pid) // cmd+v
    if let check = didChange {
        if waitUntil(0.35, interval: 0.025, check) { usleep(25000) }
    } else {
        usleep(350000)
    }
    var restored = false
    if Clip.pb.changeCount == cc { Clip.restore(snap); restored = true }
    return ["method": "clipboard-paste", "clipboard_restored": restored, "clipboard_items_saved": snap.count]
}
