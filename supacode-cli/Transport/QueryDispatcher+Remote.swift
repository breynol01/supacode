import Foundation

/// Fork (remote companion): query shapes the string-map `query` can't carry.
nonisolated extension QueryDispatcher {
  /// Returns the response's `data` value re-serialized as JSON, whatever its shape.
  static func rawQuery(
    resource: String,
    params: [String: String] = [:],
    timeoutSeconds: Int
  ) throws -> Data {
    let parsed = try send(resource: resource, params: params, timeoutSeconds: timeoutSeconds)
    guard let payload = parsed["data"] else {
      throw SocketClient.Error.responseError("Missing data in query response.")
    }
    return try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .fragmentsAllowed])
  }

  /// A query answered with a command-style `{ok, id?}` reply; returns `id`.
  @discardableResult
  static func commandQuery(
    resource: String,
    params: [String: String] = [:],
    timeoutSeconds: Int
  ) throws -> String? {
    let parsed = try send(resource: resource, params: params, timeoutSeconds: timeoutSeconds)
    return parsed["id"] as? String
  }

  private static func send(
    resource: String,
    params: [String: String],
    timeoutSeconds: Int
  ) throws -> [String: Any] {
    let socketPath = try Dispatcher.resolveSocket()
    var json: [String: Any] = ["query": resource]
    for (key, value) in params { json[key] = value }
    let data = try JSONSerialization.data(withJSONObject: json)
    let response = try SocketClient.sendAndReceiveData(
      to: socketPath,
      data: data,
      readTimeoutSeconds: CommandTimeout.readTimeoutSeconds(timeoutSeconds)
    )
    guard !response.isEmpty else {
      throw SocketClient.Error.responseError("Empty response from Supacode.")
    }
    guard let parsed = try JSONSerialization.jsonObject(with: response) as? [String: Any] else {
      throw SocketClient.Error.responseError("Malformed response from Supacode.")
    }
    guard let succeeded = parsed["ok"] as? Bool, succeeded else {
      throw SocketClient.Error.responseError(parsed["error"] as? String ?? "Query failed.")
    }
    return parsed
  }
}
