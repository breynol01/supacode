import Foundation

/// Runs one operation at a time per key: callers that arrive while it runs
/// share its result instead of starting their own. `RemoteConnection` uses it
/// so the poll, push registration and diagnostics can't each dial the Mac at
/// once and drop each other's connection.
actor SingleFlight<Key: Equatable & Sendable, Value: Sendable> {
  private var inFlight: (key: Key, task: Task<Value, any Error>)?

  func run(_ key: Key, _ operation: @escaping @Sendable () async throws -> Value) async throws -> Value {
    if let inFlight, inFlight.key == key {
      return try await inFlight.task.value
    }
    let task = Task { try await operation() }
    inFlight = (key, task)
    defer {
      if inFlight?.task == task { inFlight = nil }
    }
    return try await task.value
  }

  /// Stops waiting for the current operation; the next call starts a new one.
  func cancel() {
    inFlight?.task.cancel()
    inFlight = nil
  }
}

/// The one live connection, dialed through a `SingleFlight`. The dialed value
/// is stored inside the flight, before it counts as finished: storing it after
/// left a gap in which a caller that arrived just as the flight ended found
/// neither a connection nor a dial to join, and dialed a second time (#115).
actor SharedConnection<Key: Equatable & Sendable, Value: Sendable> {
  private var live: (key: Key, value: Value)?
  private let dials = SingleFlight<Key, Value>()

  var current: Value? { live?.value }

  /// Returns the live value for `key`, or dials one. `dial` receives the value
  /// it replaces (dead, or for another key) to close.
  func value(
    for key: Key,
    isLive: @Sendable (Value) -> Bool,
    dial: @escaping @Sendable (_ stale: Value?) async throws -> Value
  ) async throws -> Value {
    if let live, live.key == key, isLive(live.value) {
      return live.value
    }
    let stale = live?.value
    live = nil
    return try await dials.run(key) {
      let value = try await dial(stale)
      await self.store(value, for: key)
      return value
    }
  }

  private func store(_ value: Value, for key: Key) {
    live = (key, value)
  }

  /// Forgets the connection and any dial under way; returns what was live.
  func drop() async -> Value? {
    await dials.cancel()
    defer { live = nil }
    return live?.value
  }
}
