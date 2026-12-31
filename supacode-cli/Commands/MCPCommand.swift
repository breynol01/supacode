import ArgumentParser
import Foundation

/// Fork (agent browser access): a stdio MCP server over the same socket calls
/// as `supacode browser …`, so an agent started in a Supacode terminal gets the
/// worktree's browser panes as tools.
struct MCPCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "mcp",
    abstract: "Run a stdio MCP server exposing this worktree's browser panes as tools.",
    discussion: """
      Register it once, e.g. `claude mcp add supacode-browser -- supacode mcp`. \
      The server is scoped to the worktree of the terminal that launched it.
      """
  )

  @Option(name: [.short, .long], help: "Worktree ID. Defaults to this terminal's worktree.")
  var worktree: String?

  @OptionGroup var timeoutOption: TimeoutOption

  func run() throws {
    let server = MCPServer(worktree: worktree, timeoutSeconds: timeoutOption.timeout)
    while let line = readLine(strippingNewline: true) {
      guard let response = server.respond(to: line) else { continue }
      FileHandle.standardOutput.write(response)
      FileHandle.standardOutput.write(Data("\n".utf8))
    }
  }
}

/// Newline-delimited JSON-RPC 2.0: `initialize`, `ping`, `tools/list` and `tools/call`.
nonisolated struct MCPServer {
  static let fallbackProtocolVersion = "2025-06-18"

  let worktree: String?
  let timeoutSeconds: Int

  /// The reply for one input line; nil for notifications and blank lines.
  func respond(to line: String) -> Data? {
    guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
    guard let message = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
      return Self.encode(id: nil, error: (-32700, "Parse error"))
    }
    guard let id = message["id"], !(id is NSNull) else { return nil }
    let params = message["params"] as? [String: Any] ?? [:]
    let method = message["method"] as? String ?? ""
    switch method {
    case "initialize":
      return Self.encode(
        id: id,
        result: [
          "protocolVersion": params["protocolVersion"] as? String ?? Self.fallbackProtocolVersion,
          "capabilities": ["tools": [String: Any]()] as [String: Any],
          "serverInfo": ["name": "supacode-browser", "version": "1"] as [String: Any],
        ])
    case "ping":
      return Self.encode(id: id, result: [:])
    case "tools/list":
      return Self.encode(id: id, result: ["tools": Self.tools])
    case "tools/call":
      let name = params["name"] as? String ?? ""
      let arguments = params["arguments"] as? [String: Any] ?? [:]
      guard Self.tools.contains(where: { $0["name"] as? String == name }) else {
        return Self.encode(id: id, error: (-32602, "Unknown tool: \(name)"))
      }
      do {
        let content = try call(name, arguments: arguments)
        return Self.encode(id: id, result: ["content": content, "isError": false])
      } catch {
        let text = (error as? ValidationError)?.message ?? error.localizedDescription
        return Self.encode(id: id, result: ["content": [Self.text(text)], "isError": true])
      }
    default:
      return Self.encode(id: id, error: (-32601, "Method not found: \(method)"))
    }
  }

  private func call(_ name: String, arguments: [String: Any]) throws -> [[String: Any]] {
    let pane = arguments["pane"] as? String
    func request(_ query: String, extra: [String: String] = [:]) throws -> [String: String] {
      try BrowserClient.request(
        query, worktree: worktree, pane: pane, extra: extra, timeoutSeconds: timeoutSeconds)
    }
    switch name {
    case "browser_list":
      return [Self.text(try Self.json(BrowserClient.list(worktree: worktree, timeoutSeconds: timeoutSeconds)))]
    case "browser_info":
      return [Self.text(try Self.json(request(BrowserClient.Query.info)))]
    case "browser_read_text":
      let payload = try request(BrowserClient.Query.text)
      return [Self.text(Self.page(payload, body: payload["text"] ?? ""))]
    case "browser_snapshot":
      let payload = try request(BrowserClient.Query.snapshot)
      return [Self.text(Self.page(payload, body: payload["snapshot"] ?? ""))]
    case "browser_navigate":
      let url = arguments["url"] as? String ?? ""
      return [Self.text(try Self.json(request(BrowserClient.Query.navigate, extra: [BrowserClient.Param.url: url])))]
    case "browser_screenshot":
      let payload = try request(BrowserClient.Query.screenshot)
      guard let png = payload["png"] else {
        throw SocketClient.Error.responseError("Malformed screenshot from Supacode.")
      }
      return [["type": "image", "data": png, "mimeType": "image/png"]]
    default:
      let script = arguments["script"] as? String ?? ""
      let payload = try request(BrowserClient.Query.evaluate, extra: [BrowserClient.Param.script: script])
      return [Self.text(payload["result"] ?? "null")]
    }
  }

  // MARK: - Tool catalog.

  private static var paneProperty: [String: Any] {
    [
      "type": "string",
      "description": "Browser pane id from browser_list. Optional when the worktree has one browser pane.",
    ]
  }

  private static func tool(
    _ name: String, _ description: String, properties: [String: Any] = [:], required: [String] = []
  ) -> [String: Any] {
    var schema: [String: Any] = [
      "type": "object",
      "properties": properties.merging(["pane": paneProperty]) { own, _ in own },
    ]
    if !required.isEmpty { schema["required"] = required }
    return ["name": name, "description": description, "inputSchema": schema]
  }

  static var tools: [[String: Any]] {
    [
      [
        "name": "browser_list",
        "description": "List the browser panes open in this Supacode worktree: id, URL, title.",
        "inputSchema": ["type": "object", "properties": [String: Any]()] as [String: Any],
      ],
      tool("browser_info", "Get a browser pane's current URL, title and loading state."),
      tool("browser_read_text", "Read the visible text of the page in a browser pane."),
      tool(
        "browser_snapshot",
        "Outline the page in a browser pane: headings, links (with targets), buttons and form fields."),
      tool(
        "browser_navigate",
        "Load a URL in a browser pane and wait for the page. Returns where it landed.",
        properties: ["url": ["type": "string", "description": "The URL to load."]],
        required: ["url"]),
      tool("browser_screenshot", "Capture the visible page of a browser pane as a PNG image."),
      tool(
        "browser_evaluate",
        "Run JavaScript in the page (an async function body; `return` the result). Off unless the user enabled it.",
        properties: ["script": ["type": "string", "description": "JavaScript function body."]],
        required: ["script"]),
    ]
  }

  // MARK: - Encoding.

  private static func text(_ value: String) -> [String: Any] {
    ["type": "text", "text": value]
  }

  private static func page(_ payload: [String: String], body: String) -> String {
    "URL: \(payload["url"] ?? "")\nTitle: \(payload["title"] ?? "")\n\n\(body)"
  }

  private static func json(_ value: Any) throws -> String {
    let data = try JSONSerialization.data(
      withJSONObject: value, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes])
    return String(bytes: data, encoding: .utf8) ?? ""
  }

  private static func encode(id: Any?, result: [String: Any]) -> Data? {
    let body: [String: Any] = ["jsonrpc": "2.0", "id": id ?? NSNull(), "result": result]
    return try? JSONSerialization.data(withJSONObject: body)
  }

  private static func encode(id: Any?, error: (code: Int, message: String)) -> Data? {
    let detail: [String: Any] = ["code": error.code, "message": error.message]
    let body: [String: Any] = ["jsonrpc": "2.0", "id": id ?? NSNull(), "error": detail]
    return try? JSONSerialization.data(withJSONObject: body)
  }
}
