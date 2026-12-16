import Foundation

/// Model Context Protocol server over stdio: one JSON-RPC message per line on stdin, replies on stdout.
/// Lets AI tools (Claude, Codex, Cursor…) list, search and read meetings, including the one being
/// recorded right now. Start it with `MeetingTranscriber.app/Contents/MacOS/MeetingTranscriber --mcp`.
/// Nothing else may write to stdout in this mode.
@MainActor
enum MCPServer {
    private static let supportedVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]

    static func run() {
        while let line = readLine() {
            let text = line.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            guard let message = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else {
                send(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
                continue
            }
            handle(message)
        }
    }

    private static func handle(_ message: [String: Any]) {
        // No method = a response to us; no id = a notification. Neither needs an answer.
        guard let method = message["method"] as? String, let id = message["id"] else { return }
        let params = message["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String ?? ""
            reply(id, [
                "protocolVersion": supportedVersions.contains(requested) ? requested : supportedVersions[0],
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": "meeting-transcriber", "version": Bundle.main.shortVersion],
                "instructions": MeetingTools.instructions,
            ])
        case "ping":
            reply(id, [String: Any]())
        case "tools/list":
            reply(id, ["tools": MeetingTools.definitions])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            guard MeetingTools.names.contains(name) else {
                fail(id, code: -32602, "Unknown tool: \(name)")
                return
            }
            do {
                let text = try MeetingTools.call(name, arguments)
                reply(id, ["content": [["type": "text", "text": text]]])
            } catch {
                reply(id, ["content": [["type": "text", "text": error.localizedDescription]], "isError": true])
            }
        default:
            fail(id, code: -32601, "Method not found: \(method)")
        }
    }

    private static func reply(_ id: Any, _ result: [String: Any]) {
        send(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private static func fail(_ id: Any, code: Int, _ message: String) {
        send(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
    }

    private static func send(_ object: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else { return }
        data.append(0x0A)
        FileHandle.standardOutput.write(data)
    }
}

private extension Bundle {
    var shortVersion: String { infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0" }
}
