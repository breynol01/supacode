import Foundation

/// Fork (remote widget): the last summary, and when this device saved it.
public struct WidgetCache: Codable, Equatable, Sendable {
  public var summary: WidgetSummary
  public var savedAt: Date

  public init(summary: WidgetSummary, savedAt: Date) {
    self.summary = summary
    self.savedAt = savedAt
  }
}

/// What the widget has to draw.
public struct WidgetContent: Equatable, Sendable {
  public enum Status: Equatable, Sendable {
    case live
    /// The Mac didn't answer: `summary` is the last one, if any.
    case unreachable
    /// No Mac set up in the app yet.
    case needsSetup
  }

  public var summary: WidgetSummary?
  public var status: Status

  public init(summary: WidgetSummary?, status: Status) {
    self.summary = summary
    self.status = status
  }

  /// When to look again if nothing nudges the widget first.
  public func nextRefresh(after now: Date) -> Date {
    let isQuiet = status == .live && summary?.rows.allSatisfy { $0.state == .idle } == true
    return now.addingTimeInterval(isQuiet ? 60 * 60 : 15 * 60)
  }
}

extension WidgetContent {
  /// When to redraw the same rows, so "4m" becomes "5m" without a refresh.
  /// Few, and further apart as they go: WidgetKit draws them all before it
  /// shows the first, so each one makes a tap on ↻ wait longer.
  public func redrawTimes(from now: Date) -> [Date] {
    guard summary?.rows.contains(where: { $0.since != nil }) == true else { return [now] }
    let minutes = [0, 1, 2, 3, 4, 5, 7, 10, 15, 20, 30, 45, 60, 90, 120]
    return minutes.map { now.addingTimeInterval(TimeInterval($0) * 60) }
  }
}

/// "4m", "3h", "2d": how long a tab has been in its state.
public enum WidgetAge {
  public static func text(since: Date, now: Date) -> String {
    let minutes = max(0, Int(now.timeIntervalSince(since) / 60))
    switch minutes {
    case ..<1: return "now"
    case ..<60: return "\(minutes)m"
    case ..<(24 * 60): return "\(minutes / 60)h"
    default: return "\(minutes / (24 * 60))d"
    }
  }
}

/// Taps on ↻. The count makes the arrow spin once per tap: the rows and the
/// time often look the same after a refresh, so the tap would seem ignored.
public struct WidgetRefreshTaps: Codable, Equatable, Sendable {
  public private(set) var count = 0
  public private(set) var lastAt: Date?

  public init() {}

  public mutating func tap(at now: Date) {
    count += 1
    lastAt = now
  }

  /// Whether a tap still waits for its data; one the Mac never answered stops
  /// waiting. Saved dates are whole seconds, so the same second counts.
  public func isWaiting(savedAt: Date?, now: Date) -> Bool {
    guard let lastAt, now.timeIntervalSince(lastAt) < 30 else { return false }
    guard let savedAt else { return true }
    return lastAt.timeIntervalSince1970.rounded(.down) >= savedAt.timeIntervalSince1970.rounded(.down)
  }
}

/// Picks between the cache and the Mac.
public enum WidgetLoader {
  /// The widget's `kind`, for reloads from the app.
  public static let kind = "app.supabit.supacode.remote.sessions"
  /// The app polls every 3 s and reloads the widget with what it just saved;
  /// data this young isn't worth a second connection.
  public static let cacheLifetime: TimeInterval = 10
  /// iOS gives a widget only so long; stale rows beat a killed process.
  public static let timeout: Duration = .seconds(12)

  struct TimedOut: Error {}

  public static func load(
    isConfigured: Bool,
    cached: WidgetCache?,
    now: Date,
    ignoringYoungCache: Bool = false,
    clock: any Clock<Duration> = ContinuousClock(),
    fetch: @escaping @Sendable () async throws -> WidgetSummary,
    save: (WidgetCache) -> Void
  ) async -> WidgetContent {
    guard isConfigured else { return WidgetContent(summary: nil, status: .needsSetup) }
    if !ignoringYoungCache, let cached, (0..<cacheLifetime).contains(now.timeIntervalSince(cached.savedAt)) {
      return WidgetContent(summary: cached.summary, status: .live)
    }
    guard let summary = try? await limited(clock: clock, fetch) else {
      return WidgetContent(summary: cached?.summary, status: .unreachable)
    }
    save(WidgetCache(summary: summary, savedAt: now))
    return WidgetContent(summary: summary, status: .live)
  }

  /// Returns at the timeout even if `work` ignores cancellation, as a stuck
  /// dial does.
  private static func limited<Value: Sendable>(
    clock: any Clock<Duration>, _ work: @escaping @Sendable () async throws -> Value
  ) async throws -> Value {
    let (results, continuation) = AsyncStream<Result<Value, any Error>>.makeStream()
    let worker = Task {
      do {
        continuation.yield(.success(try await work()))
      } catch {
        continuation.yield(.failure(error))
      }
    }
    let timer = Task {
      try await clock.sleep(for: timeout)
      continuation.yield(.failure(TimedOut()))
    }
    defer {
      worker.cancel()
      timer.cancel()
    }
    for await result in results { return try result.get() }
    throw CancellationError()
  }
}

/// Which token the Mac last took, so the widget registers once per token and
/// Mac, and again daily in case the Mac dropped it.
public struct WidgetPushRegistration: Codable, Equatable, Sendable {
  public static let lifetime: TimeInterval = 24 * 60 * 60

  public var token: String
  public var host: String
  public var registeredAt: Date

  public init(token: String, host: String, registeredAt: Date) {
    self.token = token
    self.host = host
    self.registeredAt = registeredAt
  }

  public static func isNeeded(token: String, host: String, last: WidgetPushRegistration?, now: Date) -> Bool {
    guard let last, last.token == token, last.host == host else { return true }
    return now.timeIntervalSince(last.registeredAt) > lifetime
  }
}
