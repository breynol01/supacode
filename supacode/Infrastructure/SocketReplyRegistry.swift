import Foundation
import SupacodeSettingsShared
import Synchronization

/// Fork (remote hardening): what happens to each CLI connection between
/// `accept()` and the reply, so a busy main actor is visible and survivable.
///
/// - Timing (#100): each connection is registered at accept; the reply's
///   `shutdownAndClose` finishes it. Slow ones log `cli_query_slow`, ones whose
///   client already hung up log `cli_query_abandoned` (coalesced per resource).
/// - Fallback (#101): a resource with a registered fallback (the Remote
///   snapshot) is answered from it when the main actor hasn't picked the
///   connection up within `fallbackDelay`. Whoever claims the ticket first owns
///   the fd, so it is written and closed exactly once.
///
/// Tickets carry a serial: an fd closed by the fallback can be reused by the
/// next `accept()`, and the late main-actor dispatch must not answer that one.
nonisolated enum SocketReplyRegistry {
  struct Ticket: Equatable, Sendable {
    let clientFD: Int32
    let serial: UInt64
  }

  enum Owner: Sendable {
    case handler
    case fallback
  }

  /// One activity-log event, emitted outside the lock.
  struct Report: Equatable, Sendable {
    var event: String
    var properties: [String: String]
  }

  /// What a fallback answers with, plus the event to log once it is really sent.
  struct FallbackReply: Equatable, Sendable {
    var payload: Data
    var report: Report?
  }

  static let slowTotal: Duration = .seconds(2)
  static let slowQueueWait: Duration = .seconds(1)
  static let abandonWindow: Duration = .seconds(5)
  static let defaultFallbackDelay: Duration = .seconds(3)

  private struct Entry {
    let serial: UInt64
    let label: String
    let isQuery: Bool
    let acceptedAt: ContinuousClock.Instant
    var dispatchedAt: ContinuousClock.Instant?
    var owner: Owner?
  }

  private struct AbandonWindow {
    var openedAt: ContinuousClock.Instant
    var suppressed: Int
  }

  private struct State {
    var serial: UInt64 = 0
    var entries: [Int32: Entry] = [:]
    var abandons: [String: AbandonWindow] = [:]
    var fallbacks: [String: @Sendable () -> FallbackReply?] = [:]
    var fallbackDelay: Duration = SocketReplyRegistry.defaultFallbackDelay
    var reportSink: (@Sendable (Report) -> Void)?
  }

  private static let state = Mutex(State())

  // MARK: Fallbacks.

  /// `provider` returns the full `data` payload to answer with, or nil when it
  /// has nothing (the connection then waits for the main actor as before). It
  /// must be free of side effects: its reply is dropped when the handler wins.
  static func setFallback(for resource: String, _ provider: (@Sendable () -> FallbackReply?)?) {
    state.withLock { $0.fallbacks[resource] = provider }
  }

  /// Tests shorten this. The connection's own fallback reads it when scheduled.
  static func setFallbackDelay(_ delay: Duration) {
    state.withLock { $0.fallbackDelay = delay }
  }

  /// Tests only: receives every report in place of the activity log.
  static func setReportSink(_ sink: (@Sendable (Report) -> Void)?) {
    state.withLock { $0.reportSink = sink }
  }

  private static func emit(_ report: Report) {
    if let sink = state.withLock({ $0.reportSink }) {
      sink(report)
    } else {
      ActivityLog.capture(report.event, report.properties)
    }
  }

  // MARK: Lifecycle.

  /// Called on the accept thread for every parsed connection.
  static func register(
    clientFD: Int32, label: String, isQuery: Bool, now: ContinuousClock.Instant = .now
  ) -> Ticket {
    state.withLock { state in
      state.serial &+= 1
      state.entries[clientFD] = Entry(serial: state.serial, label: label, isQuery: isQuery, acceptedAt: now)
      return Ticket(clientFD: clientFD, serial: state.serial)
    }
  }

  /// Takes the connection for `owner`. False when the other side got it first
  /// (or the connection is already finished), in which case the caller must not
  /// touch the fd.
  static func claim(_ ticket: Ticket, as owner: Owner, now: ContinuousClock.Instant = .now) -> Bool {
    state.withLock { state in
      guard var entry = state.entries[ticket.clientFD], entry.serial == ticket.serial, entry.owner == nil else {
        return false
      }
      entry.owner = owner
      if owner == .handler { entry.dispatchedAt = now }
      state.entries[ticket.clientFD] = entry
      return true
    }
  }

  /// Schedules the fallback for a connection whose resource has one.
  static func scheduleFallbackIfNeeded(_ ticket: Ticket, resource: String) {
    let (provider, delay) = state.withLock { ($0.fallbacks[resource], $0.fallbackDelay) }
    guard let provider else { return }
    DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + delay.timeInterval) {
      guard let reply = claimFallback(ticket, provider: provider) else { return }
      if let report = reply.report { emit(report) }
      AgentHookSocketServer.sendJSONResponse(clientFD: ticket.clientFD, payload: reply.payload)
    }
  }

  /// The fallback's reply when it now owns the connection. An answered or
  /// finished connection never runs `provider` (#140), and a nil reply leaves
  /// the connection unclaimed for the main actor.
  static func claimFallback(_ ticket: Ticket, provider: () -> FallbackReply?) -> FallbackReply? {
    let isWaiting = state.withLock { state in
      state.entries[ticket.clientFD].map { $0.serial == ticket.serial && $0.owner == nil } ?? false
    }
    guard isWaiting, let reply = provider(), claim(ticket, as: .fallback) else { return nil }
    return reply
  }

  /// Called just before the fd closes. `abandoned` is true when the reply
  /// write found the client gone (EPIPE).
  static func finish(clientFD: Int32, abandoned: Bool, now: ContinuousClock.Instant = .now) {
    for report in finishReports(clientFD: clientFD, abandoned: abandoned, now: now) {
      emit(report)
    }
  }

  static func finishReports(clientFD: Int32, abandoned: Bool, now: ContinuousClock.Instant) -> [Report] {
    state.withLock { state in
      guard let entry = state.entries.removeValue(forKey: clientFD) else { return [] }
      var reports: [Report] = []
      let total = entry.acceptedAt.duration(to: now)
      let queueWait = entry.dispatchedAt.map { entry.acceptedAt.duration(to: $0) }
      var timing = [
        "resource": entry.label,
        "kind": entry.isQuery ? "query" : "command",
        "total_ms": String(total.milliseconds),
        "answered_by": entry.owner == .fallback ? "cache" : "app",
      ]
      if let queueWait { timing["queue_wait_ms"] = String(queueWait.milliseconds) }

      if abandoned {
        // A burst (30 in 40 ms once) becomes one event plus a count.
        if var window = state.abandons[entry.label], window.openedAt.duration(to: now) < abandonWindow {
          window.suppressed += 1
          state.abandons[entry.label] = window
        } else {
          let suppressed = state.abandons[entry.label]?.suppressed ?? 0
          state.abandons[entry.label] = AbandonWindow(openedAt: now, suppressed: 0)
          timing["suppressed_before"] = String(suppressed)
          reports.append(Report(event: "cli_query_abandoned", properties: timing))
        }
      }
      // Commands may hold the connection for the whole operation (completion
      // acks), so only their wait for the main actor counts; queries should be quick.
      let slowWait = (queueWait ?? (entry.owner == .fallback ? total : .zero)) > slowQueueWait
      if !abandoned, slowWait || (entry.isQuery && total > slowTotal) {
        reports.append(Report(event: "cli_query_slow", properties: timing))
      }
      return reports
    }
  }

}

nonisolated extension Duration {
  fileprivate var milliseconds: Int64 {
    let parts = components
    return parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000
  }

  fileprivate var timeInterval: TimeInterval {
    let parts = components
    return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
  }
}
