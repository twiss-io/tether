import Foundation
import ToolKit

// Tether's tools over MCP: one JSON message per line on stdin and stdout.
setvbuf(stdout, nil, _IOLBF, 0)

func send(_ o: [String: Any]) {
    guard var d = try? JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes]) else { return }
    d.append(10)
    FileHandle.standardOutput.write(d)
}

for try await line in FileHandle.standardInput.bytes.lines {
    guard let m = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], let method = m["method"] as? String else { continue }
    guard let id = m["id"] else { continue }         // a notification
    let params = m["params"] as? [String: Any] ?? [:]
    func reply(_ r: [String: Any]) { send(["jsonrpc": "2.0", "id": id, "result": r]) }
    switch method {
    case "initialize":
        reply(["protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18", "capabilities": ["tools": [String: Any]()], "serverInfo": ["name": "mac", "version": "1.0"]])
    case "ping": reply([:])
    case "tools/list":
        reply(["tools": tools.map { ["name": $0.name, "description": $0.about, "inputSchema": $0.schema] }])
    case "tools/call":
        guard let t = tools.first(where: { $0.name == params["name"] as? String }) else { reply(["content": [["type": "text", "text": "No such tool."]], "isError": true]); continue }
        do {
            let r = try await t.run(params["arguments"] as? [String: Any] ?? [:])
            if let s = r as? Seen {
                reply(["content": [["type": "text", "text": s.text]] + (s.picture.map { [["type": "image", "data": $0.base64EncodedString(), "mimeType": "image/jpeg"]] } ?? [])])
            } else if let picture = r as? Data { reply(["content": [["type": "image", "data": picture.base64EncodedString(), "mimeType": "image/jpeg"]]]) }
            else { reply(["content": [["type": "text", "text": "\(r)"]]]) }
        } catch { reply(["content": [["type": "text", "text": "\(error)"]], "isError": true]) }
    default: send(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Unknown method"]])
    }
}
