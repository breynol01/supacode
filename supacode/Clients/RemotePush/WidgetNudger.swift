import Foundation

/// Fork (remote widget): when to tell the widget its data is old. iOS budgets
/// widget pushes, so bursts collapse into one and the rest are spaced out.
nonisolated struct WidgetNudgePolicy: Equatable, Sendable {
  /// Changes this close together share one push.
  static let burst: TimeInterval = 5
  /// Least time between pushes, unless a tab starts to need you.
  static let spacing: TimeInterval = 60

  private(set) var lastSentAt: Date?
  private(set) var dueAt: Date?

  /// The new time to send at; nil when a push already due covers the change.
  mutating func changed(needsYou: Bool, now: Date) -> Date? {
    var due = now.addingTimeInterval(Self.burst)
    if !needsYou, let lastSentAt {
      due = max(due, lastSentAt.addingTimeInterval(Self.spacing))
    }
    if let dueAt, dueAt <= due { return nil }
    dueAt = due
    return due
  }

  mutating func sent(now: Date) {
    dueAt = nil
    lastSentAt = now
  }
}

/// Runs the policy: waits out the delay, then sends.
actor WidgetNudger {
  private var policy = WidgetNudgePolicy()
  private var pending: Task<Void, Never>?
  private let clock: any Clock<Duration>
  private let now: @Sendable () -> Date
  private let send: @Sendable () async -> Void

  init(
    clock: any Clock<Duration> = ContinuousClock(),
    now: @escaping @Sendable () -> Date = { Date() },
    send: @escaping @Sendable () async -> Void
  ) {
    self.clock = clock
    self.now = now
    self.send = send
  }

  func changed(needsYou: Bool) {
    let date = now()
    guard let due = policy.changed(needsYou: needsYou, now: date) else { return }
    pending?.cancel()
    let clock = clock
    pending = Task {
      try? await clock.sleep(for: .seconds(due.timeIntervalSince(date)))
      guard !Task.isCancelled else { return }
      await fire()
    }
  }

  private func fire() async {
    policy.sent(now: now())
    pending = nil
    await send()
  }
}
