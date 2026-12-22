import Foundation

/// Runs one operation at a time per key: callers that arrive while it runs
/// share its result instead of starting their own. `RemoteConnection` uses it
/// so the poll, push registration and diagnostics can't each dial the Mac at
/// once and drop each other's connection.
actor SingleFlight<Key: Equatable & Sendable, Value: Sendable> {
  private var inFlight: (key: Key, task: Task<Value, any Error>, started: ContinuousClock.Instant)?
  private let now: @Sendable () -> ContinuousClock.Instant

  init(now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
    self.now = now
  }

  /// An operation in flight for longer than `staleAfter` is cancelled and
  /// replaced instead of joined (#116): iOS suspended the app under it, so its
  /// own timeout never fired and it may sit there for as long again.
  func run(
    _ key: Key, staleAfter: Duration? = nil, _ operation: @escaping @Sendable () async throws -> Value
  ) async throws -> Value {
    if let inFlight, inFlight.key == key {
      let isStale = staleAfter.map { inFlight.started.duration(to: now()) > $0 } ?? false
      guard isStale else { return try await inFlight.task.value }
      inFlight.task.cancel()
    }
    let task = Task { try await operation() }
    inFlight = (key, task, now())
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
