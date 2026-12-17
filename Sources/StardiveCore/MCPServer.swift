import Foundation

/// Minimal MCP server over newline-delimited JSON-RPC on stdio. Requests run one at a time, in order.
public struct MCPServer: Sendable {
    let tools: StardiveTools

    public init(tools: StardiveTools) {
        self.tools = tools
    }

    /// Handles one JSON-RPC message; returns the response line, or nil for notifications.
    public func handle(_ line: some StringProtocol) async -> Data? {
        guard let data = line.data(using: .utf8),
              let msg = try? JSONDecoder().decode(JSONValue.self, from: data),
              let method = msg["method"]?.string
        else { return nil }
        guard let id = msg["id"] else { return nil }

        switch method {
        case "initialize":
            let version = msg["params"]?["protocolVersion"]?.string ?? "2025-06-18"
            return reply(id, .object([
                "protocolVersion": .string(version),
                "capabilities": .object(["tools": .object([:])]),
                "serverInfo": .object(["name": "stardive", "version": "0.1"]),
            ]))
        case "ping":
            return reply(id, .object([:]))
        case "tools/list":
            return reply(id, .object(["tools": .array(tools.offered)]))
        case "tools/call":
            let name = msg["params"]?["name"]?.string ?? ""
            let args = msg["params"]?["arguments"]?.object ?? [:]
            return reply(id, await tools.call(name, args).json)
        default:
            return JSONValue.object([
                "jsonrpc": "2.0", "id": id,
                "error": .object(["code": -32601, "message": .string("method not found: \(method)")]),
            ]).lineData
        }
    }

    public func run(input: FileHandle = .standardInput, output: FileHandle = .standardOutput) async {
        do {
            for try await line in input.bytes.lines {
                if let response = await handle(line) {
                    try output.write(contentsOf: response)
                }
            }
        } catch {}
    }

    private func reply(_ id: JSONValue, _ result: JSONValue) -> Data {
        JSONValue.object(["jsonrpc": "2.0", "id": id, "result": result]).lineData
    }
}
