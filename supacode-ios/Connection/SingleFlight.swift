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

/// The one live connection, dialed through a `SingleFlight`. The dialed value
/// is stored inside the flight, before it counts as finished: storing it after
/// left a gap in which a caller that arrived just as the flight ended found
/// neither a connection nor a dial to join, and dialed a second time (#115).
actor SharedConnection<Key: Equatable & Sendable, Value: Sendable> {
  private var live: (key: Key, value: Value)?
  /// Replaced by `drop()`, so a dropped dial can't store its late value and a
  /// caller arriving during the drop starts a dial the drop doesn't cancel.
  private var dials = SingleFlight<Key, Value>()

  var current: Value? { live?.value }

  func liveValue(for key: Key, isLive: @Sendable (Value) -> Bool) -> Value? {
    guard let live, live.key == key, isLive(live.value) else { return nil }
    return live.value
  }

  /// Returns the live value for `key`, or dials one after closing the value it
  /// replaces (dead, or for another key). A dial older than `staleAfter` is
  /// replaced instead of joined (#116). `close` also gets a value whose dial
  /// was abandoned before it finished.
  func value(
    for key: Key,
    staleAfter: Duration? = nil,
    isLive: @Sendable (Value) -> Bool,
    close: @escaping @Sendable (Value) async -> Void = { _ in },
    dial: @escaping @Sendable () async throws -> Value
  ) async throws -> Value {
    if let value = liveValue(for: key, isLive: isLive) { return value }
    let stale = live?.value
    live = nil
    let flight = dials
    return try await flight.run(key, staleAfter: staleAfter) {
      if let stale { await close(stale) }
      let value = try await dial()
      guard await self.store(value, for: key, from: flight) else {
        await close(value)
        throw CancellationError()
      }
      return value
    }
  }

  /// False when the dial was cancelled (dropped or replaced) meanwhile.
  private func store(_ value: Value, for key: Key, from flight: SingleFlight<Key, Value>) -> Bool {
    guard !Task.isCancelled, flight === dials else { return false }
    live = (key, value)
    return true
  }

  /// Forgets and closes the connection, and any dial under way. What to close
  /// is taken before the first suspension: iOS can suspend the app right here,
  /// and finishing after resume used to close the next connection (#115).
  func drop(close: @Sendable (Value) async -> Void = { _ in }) async {
    let dropped = live?.value
    let abandoned = dials
    live = nil
    dials = SingleFlight()
    await abandoned.cancel()
    if let dropped { await close(dropped) }
  }

  /// Drops the connection only if it is still the one the caller used, so
  /// several commands failing on it drop it once and never close the one
  /// dialed after it (#177). No dial is under way while a value is live.
  func dropIfCurrent(
    _ isCurrent: @Sendable (Value) -> Bool, close: @Sendable (Value) async -> Void = { _ in }
  ) async -> Bool {
    guard let dropped = live?.value, isCurrent(dropped) else { return false }
    live = nil
    await close(dropped)
    return true
  }
}
