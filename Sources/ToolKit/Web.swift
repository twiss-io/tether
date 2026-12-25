import Foundation
import MacTools
import RemoteCore

let web = Web()

/// The page in use, through Tether for Chrome. One per request.
actor Web {
    private var tab: Int?
    private struct Reply: Decodable { var tab: Int?, text: String?, error: String?, thing: WebThing? }

    private func call(_ command: [String: Any]) async throws -> Reply {
        var c = command
        if let tab { c["tab"] = tab }
        guard let request, let socket = env["TETHER_SOCKET"], let d = try? JSONSerialization.data(withJSONObject: c) else { throw ToolError("Tether isn't connected.") }
        let q = HookQuestion(requestId: request, toolName: "tether.chrome", summary: "", detail: "", input: String(decoding: d, as: UTF8.self))
        let a = await withCheckedContinuation { k in DispatchQueue.global().async { k.resume(returning: HookClient.ask(q, socketPath: socket, timeout: HookClient.defaultTimeout)) } }
        guard let a, a.allow, let r = a.reason, let reply = try? JSONDecoder().decode(Reply.self, from: Data(r.utf8)) else {
            throw ToolError(a?.reason ?? "Chrome didn't answer. It may be closed, or Tether for Chrome isn't set up. Use read_screen and click instead.")
        }
        if let e = reply.error { throw ToolError(e) }
        if let t = reply.tab { tab = t }
        return reply
    }

    func open(_ url: String) async throws -> String { _ = try await call(["do": "open", "url": url]); return try await read() }
    func read() async throws -> String { try await call(["do": "read"]).text ?? "(Nothing to read.)" }
    func describe(_ n: Int) async throws -> WebThing {
        guard let t = try await call(["do": "describe", "ref": n]).thing else { throw ToolError("There's no [\(n)] any more. Read the page again.") }
        return t
    }
    /// The name goes along, and the extension refuses if it has changed since it was checked.
    func click(_ n: Int, _ t: WebThing) async throws -> String { _ = try await call(["do": "click", "ref": n, "was": t.mark]); return try await read() }
    func type(_ n: Int, _ t: WebThing, _ text: String, enter: Bool) async throws -> String { _ = try await call(["do": "type", "ref": n, "was": t.mark, "text": text, "enter": enter]); return try await read() }
    func scroll(down: Bool) async throws -> String { _ = try await call(["do": "scroll", "down": down]); return try await read() }
    func back() async throws -> String { _ = try await call(["do": "back"]); return try await read() }
    func close() async throws -> String { _ = try await call(["do": "close"]); tab = nil; return "Closed." }
}
