import ArgumentParser
import Foundation

/// Fork (agent browser access): the socket calls behind `supacode browser …`
/// and `supacode mcp`. The names mirror the app's `BrowserAutomation.Query` /
/// `.Param` by hand, since the CLI links no shared module.
nonisolated enum BrowserClient {
  enum Query {
    static let panes = "browserPanes"
    static let info = "browserInfo"
    static let text = "browserText"
    static let snapshot = "browserSnapshot"
    static let navigate = "browserNavigate"
    static let screenshot = "browserScreenshot"
    static let evaluate = "browserEvaluate"
  }

  enum Param {
    static let worktreeID = "worktreeID"
    static let surfaceID = "surfaceID"
    static let pane = "pane"
    static let url = "url"
    static let script = "script"
  }

  /// The request's scope: an explicit worktree, else the terminal this process
  /// runs in. The app resolves the surface to its worktree and reaches no other.
  static func scope(worktree: String?) throws -> [String: String] {
    if let worktree, !worktree.isEmpty { return [Param.worktreeID: worktree] }
    guard let surface = EnvironmentDefaults.surfaceID, !surface.isEmpty else {
      throw ValidationError(
        "Missing worktree scope. Pass -w <id> or run inside a Supacode terminal ($SUPACODE_SURFACE_ID).")
    }
    return [Param.surfaceID: surface]
  }

  static func list(worktree: String?, timeoutSeconds: Int) throws -> [[String: String]] {
    try QueryDispatcher.query(
      resource: Query.panes, params: scope(worktree: worktree), timeoutSeconds: timeoutSeconds)
  }

  /// One browser request against `pane`, or the worktree's only browser pane.
  static func request(
    _ query: String,
    worktree: String?,
    pane: String?,
    extra: [String: String] = [:],
    timeoutSeconds: Int
  ) throws -> [String: String] {
    var params = try scope(worktree: worktree).merging(extra) { _, new in new }
    if let pane, !pane.isEmpty { params[Param.pane] = pane }
    let data = try QueryDispatcher.rawQuery(resource: query, params: params, timeoutSeconds: timeoutSeconds)
    guard let payload = try JSONSerialization.jsonObject(with: data) as? [String: String] else {
      throw SocketClient.Error.responseError("Malformed browser response from Supacode.")
    }
    return payload
  }

  /// Decodes a screenshot reply and writes the PNG to `path`.
  static func writeScreenshot(_ payload: [String: String], to path: String) throws {
    guard let png = payload["png"].flatMap({ Data(base64Encoded: $0) }) else {
      throw SocketClient.Error.responseError("Malformed screenshot from Supacode.")
    }
    try png.write(to: URL(fileURLWithPath: path))
  }
}
