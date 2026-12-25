import Foundation
import RemoteCore
import ToolKit

// One everyday request, thought through by any AI with an OpenAI-style address, using Tether's tools.
// Prints the same lines as `claude -p --output-format stream-json`, so the app reads both the same way.

setvbuf(stdout, nil, _IOLBF, 0)
func say(_ o: [String: Any]) {
    guard var d = try? JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes]) else { return }
    d.append(10)
    FileHandle.standardOutput.write(d)
}
func end(_ text: String, ok: Bool) -> Never {
    say(["type": "result", "subtype": ok ? "success" : "error", "is_error": !ok, "result": text])
    exit(0)
}

/// Never follows a redirect: the key must not go anywhere else.
final class Straight: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest) async -> URLRequest? { nil }
}

guard let job = try? JSONDecoder().decode(BrainJob.self, from: FileHandle.standardInput.readDataToEndOfFile()), let url = job.ai.endpoint else { end("Set up the AI in Tether's menu on your Mac first.", ok: false) }
let id = job.session?.deletingPathExtension().lastPathComponent ?? UUID().uuidString
say(["type": "system", "subtype": "init", "session_id": id])

var history: [[String: Any]] = job.session.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] } ?? []
var messages: [[String: Any]] = [["role": "system", "content": job.system]] + history.suffix(12) + [["role": "user", "content": job.prompt]]
let offered = tools.map { ["type": "function", "function": ["name": $0.name, "description": $0.about, "parameters": $0.schema]] }

@MainActor func think() async throws -> [String: Any] {
    var r = URLRequest(url: url, timeoutInterval: 180)
    r.httpMethod = "POST"
    r.setValue("application/json", forHTTPHeaderField: "Content-Type")
    if let k = job.key, !k.isEmpty { r.setValue("Bearer \(k)", forHTTPHeaderField: "Authorization") }
    r.httpBody = try JSONSerialization.data(withJSONObject: ["model": job.ai.model, "messages": messages, "tools": offered])
    let (data, response) = try await URLSession(configuration: .ephemeral, delegate: Straight(), delegateQueue: nil).data(for: r)
    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
    let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    guard code == 200, let m = ((j?["choices"] as? [[String: Any]])?.first?["message"]) as? [String: Any] else {
        let why = (j?["error"] as? [String: Any])?["message"] as? String ?? (j?["error"] as? String) ?? ""
        end(code == 401 || code == 403 ? "The AI didn't accept your key. Check it in Tether's menu on your Mac." : code == 429 ? "The AI says you've used up your limit for now." : "The AI didn't answer (\(code)). \(why.prefix(200))", ok: false)
    }
    return m
}

do {
    for _ in 0..<40 {
        let m = try await think()
        let calls = m["tool_calls"] as? [[String: Any]] ?? []
        let words = m["content"] as? String ?? ""
        if calls.isEmpty {
            if let f = job.session {            // words only: pictures and pages aren't kept
                history += [["role": "user", "content": job.prompt], ["role": "assistant", "content": words]]
                try? FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                if let d = try? JSONSerialization.data(withJSONObject: history.suffix(20)) { try? d.write(to: f, options: .atomic); try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: f.path) }
            }
            end(words.isEmpty ? "Done." : words, ok: true)
        }
        messages.append(["role": "assistant", "content": words, "tool_calls": calls])
        var pictures: [[String: Any]] = []
        for c in calls {
            let f = c["function"] as? [String: Any] ?? [:], name = f["name"] as? String ?? ""
            let input = (f["arguments"] as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? f["arguments"] as? [String: Any] ?? [:]
            let callId = c["id"] as? String ?? UUID().uuidString
            say(["type": "assistant", "message": ["content": [["type": "tool_use", "id": callId, "name": "mcp__mac__" + name, "input": input]]]])
            var result: String
            do {
                guard let t = tools.first(where: { $0.name == name }) else { throw CocoaError(.featureUnsupported) }
                let r = try await t.run(input)
                let seen = r as? Seen
                if let jpeg = seen?.picture ?? r as? Data { pictures.append(["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + jpeg.base64EncodedString()]]); result = (seen.map { $0.text + " " } ?? "") + "The picture follows." } else { result = String((seen?.text ?? "\(r)").prefix(16_000)) }
            } catch is CocoaError { result = "There's no tool called \(name)." } catch { result = "\(error)" }
            messages.append(["role": "tool", "tool_call_id": callId, "content": result])
        }
        if !pictures.isEmpty {
            for i in messages.indices where messages[i]["content"] is [[String: Any]] { messages[i]["content"] = "(An earlier picture.)" }       // one at a time
            messages.append(["role": "user", "content": [["type": "text", "text": "The picture you asked for:"]] + pictures])
        }
    }
    end("That took too many steps, so I stopped. Try asking for a smaller part.", ok: false)
} catch let e as URLError {
    end(e.code == .cannotConnectToHost && job.ai.isOnThisMac ? "The AI on your Mac isn't running. Open Ollama there and try again." : "Couldn't reach the AI: \(e.localizedDescription)", ok: false)
} catch { end("Something went wrong: \(error.localizedDescription)", ok: false) }
