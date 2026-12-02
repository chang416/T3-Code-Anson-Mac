import Foundation
import AppKit

// MARK: - MCP stdio server (newline-delimited JSON-RPC 2.0)

let outLock = NSLock()
func send(_ obj: [String: Any]) {
    guard let d = try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes]) else { return }
    outLock.lock(); defer { outLock.unlock() }
    FileHandle.standardOutput.write(d)
    FileHandle.standardOutput.write("\n".data(using: .utf8)!)
}

let supportedProtocols = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
let worker = DispatchQueue(label: "mac-pilot.worker")

func handle(_ msg: [String: Any]) {
    let id = msg["id"]
    let method = msg["method"] as? String ?? ""
    let params = msg["params"] as? [String: Any] ?? [:]
    func respond(_ result: [String: Any]) { if let id = id { send(["jsonrpc": "2.0", "id": id, "result": result]) } }
    func error(_ code: Int, _ m: String) { if let id = id { send(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": m]]) } }
    switch method {
    case "initialize":
        let req = params["protocolVersion"] as? String ?? ""
        respond(["protocolVersion": supportedProtocols.contains(req) ? req : "2025-06-18",
                 "capabilities": ["tools": ["listChanged": false]],
                 "serverInfo": ["name": "mac-pilot", "version": MP_VERSION],
                 "instructions": "macOS desktop control. Loop: observe (text list of controls with ids, no image) → act by id (click/type_text/set_value/menu/dialog) → read state_after. Only if observe is sparse use ocr:true, then screenshot:true. Use wait_for instead of sleeping, batch for multi-step sequences. Every result has ok; on failure follow reason/next_call."])
    case "notifications/initialized", "notifications/cancelled", "initialized": break
    case "ping": respond([:])
    case "tools/list": respond(["tools": activeTools.map { $0.schema }])
    case "tools/call":
        let name = params["name"] as? String ?? ""
        let args = params["arguments"] as? [String: Any] ?? [:]
        let r = callTool(name, args)
        var content: [[String: Any]] = [["type": "text", "text": r.text]]
        for (data, mime) in r.images { content.append(["type": "image", "data": data.base64EncodedString(), "mimeType": mime]) }
        respond(["content": content, "isError": r.isError])
    case "resources/list": respond(["resources": []])
    case "prompts/list": respond(["prompts": []])
    default:
        if id != nil { error(-32601, "method not found: \(method)") }
    }
}

func runServer() {
    setvbuf(stdout, nil, _IONBF, 0)
    DispatchQueue.global().async {
        while let line = readLine(strippingNewline: true) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { continue }
            guard let d = t.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: d) else {
                send(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "parse error"]]); continue
            }
            let msgs: [[String: Any]] = (obj as? [[String: Any]]) ?? [(obj as? [String: Any]) ?? [:]]
            for m in msgs {
                let method = m["method"] as? String ?? ""
                if method == "initialize" || method == "ping" || method == "tools/list" || method.hasPrefix("notifications/") {
                    handle(m)   // fast path, never blocked behind a long tool call
                } else {
                    worker.async { autoreleasepool { handle(m) } }
                }
            }
        }
        worker.sync {}
        exit(0)
    }
    RunLoop.main.run()
}

// MARK: - CLI

let argv = CommandLine.arguments
if argv.count >= 2 {
    switch argv[1] {
    case "--version", "-v": print("mac-pilot \(MP_VERSION)"); exit(0)
    case "tools":
        for t in activeTools { print("\(t.name): \(t.description)\n") }
        exit(0)
    case "call":
        guard argv.count >= 3 else { print("usage: mac-pilot call <tool> '<json args>'"); exit(2) }
        let name = argv[2]
        let json = argv.count >= 4 ? argv[3] : "{}"
        let args = (try? JSONSerialization.jsonObject(with: json.data(using: .utf8)!)) as? [String: Any] ?? [:]
        worker.async {
            let r = callTool(name, args)
            print(r.text)
            for (i, (data, mime)) in r.images.enumerated() {
                let p = tmpFile(mime.contains("png") ? "png" : "jpg")
                try? data.write(to: URL(fileURLWithPath: p))
                print("[image \(i)] \(p)")
            }
            exit(r.isError ? 1 : 0)
        }
        RunLoop.main.run()
    case "serve", "mcp", "--lite", "--full": runServer()
    default: print("usage: mac-pilot [serve] | call <tool> '<json>' | tools | --version"); exit(2)
    }
} else {
    runServer()
}
