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
