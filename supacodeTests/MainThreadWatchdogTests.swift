import Foundation
import SupacodeRemoteKit
import Synchronization
import Testing

@testable import supacode

/// Fork (remote hardening): stall detection, stale-build detection and the
/// digest's Mac app health section (#99, #105).
struct MainThreadWatchdogTests {
  private let zero = SuspendingClock.now

  @Test func answeredPingsNeverStall() {
    var detector = StallDetector()
    #expect(detector.tick(now: zero) == [.sendPing])
    #expect(detector.tick(now: zero + .seconds(1)).isEmpty)
    #expect(detector.pong(sentAt: zero, now: zero + .milliseconds(1_200)).isEmpty)
    #expect(detector.lastLatency == .milliseconds(1_200))
    #expect(detector.tick(now: zero + .seconds(2)) == [.sendPing])
  }

  @Test func aPingUnansweredPastTheThresholdStallsOnceThenRecovers() {
    var detector = StallDetector()
    _ = detector.tick(now: zero)
    #expect(detector.tick(now: zero + .seconds(5)).isEmpty)
    #expect(detector.tick(now: zero + .seconds(6)) == [.stallStarted(waited: .seconds(6), capture: true)])
    // Still stuck: no second event.
    #expect(detector.tick(now: zero + .seconds(60)).isEmpty)
    #expect(detector.pong(sentAt: zero, now: zero + .seconds(150)) == [.recovered(duration: .seconds(150))])
    #expect(detector.stallStartedAt == nil)
  }

  @Test func capturesAreRateLimited() {
    var detector = StallDetector()
    _ = detector.tick(now: zero)
    #expect(detector.tick(now: zero + .seconds(6)) == [.stallStarted(waited: .seconds(6), capture: true)])
    _ = detector.pong(sentAt: zero, now: zero + .seconds(7))

    let second = zero + .seconds(60)
    _ = detector.tick(now: second)
    #expect(detector.tick(now: second + .seconds(6)) == [.stallStarted(waited: .seconds(6), capture: false)])
    _ = detector.pong(sentAt: second, now: second + .seconds(7))

    let third = zero + .seconds(11 * 60)
    _ = detector.tick(now: third)
    #expect(detector.tick(now: third + .seconds(6)) == [.stallStarted(waited: .seconds(6), capture: true)])
  }

  @Test func aLongStallInsideTheRateLimitIsSampledOnce() {
    var detector = StallDetector()
    _ = detector.tick(now: zero)
    _ = detector.tick(now: zero + .seconds(6))
    _ = detector.pong(sentAt: zero, now: zero + .seconds(7))

    // Under 10 s inside the window: no sample.
    let short = zero + .seconds(60)
    _ = detector.tick(now: short)
    #expect(detector.tick(now: short + .seconds(6)) == [.stallStarted(waited: .seconds(6), capture: false)])
    #expect(detector.tick(now: short + .seconds(10)).isEmpty)
    #expect(detector.pong(sentAt: short, now: short + .seconds(10)) == [.recovered(duration: .seconds(10))])

    // Over 10 s: exactly one, for each such stall.
    for start in [zero + .seconds(120), zero + .seconds(180)] {
      _ = detector.tick(now: start)
      #expect(detector.tick(now: start + .seconds(6)) == [.stallStarted(waited: .seconds(6), capture: false)])
      #expect(detector.tick(now: start + .seconds(11)) == [.longStallCapture(waited: .seconds(11))])
      #expect(detector.tick(now: start + .seconds(12)).isEmpty)
      #expect(detector.tick(now: start + .seconds(40)).isEmpty)
      _ = detector.pong(sentAt: start, now: start + .seconds(41))
    }

    // The regular limit is untouched: still one per 10 min from the first.
    let later = zero + .seconds(11 * 60)
    _ = detector.tick(now: later)
    #expect(detector.tick(now: later + .seconds(6)) == [.stallStarted(waited: .seconds(6), capture: true)])
  }

  @Test func aStallSampledAtItsStartTakesNoSecondSample() {
    var detector = StallDetector()
    _ = detector.tick(now: zero)
    #expect(detector.tick(now: zero + .seconds(6)) == [.stallStarted(waited: .seconds(6), capture: true)])
    #expect(detector.tick(now: zero + .seconds(11)).isEmpty)
    #expect(detector.tick(now: zero + .seconds(60)).isEmpty)
  }

  @Test func digestAttachesALateSampleToItsStall() {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    func event(_ name: String, at offset: TimeInterval, _ properties: [String: Any]) -> ActivityEvent {
      ActivityEvent.fromProperties(name, properties: properties, source: "mac", timestamp: start + offset)
    }
    let events = [
      event("main_thread_stall", at: 100, ["started_at": (start + 94).ISO8601Format()]),
      event("main_thread_stall_sampled", at: 105, ["capture": "hangs/late"]),
      event("main_thread_stall_recovered", at: 113, ["duration_ms": 19_000]),
    ]
    let digest = ActivityDigest(events: events, reports: [], window: DateInterval(start: start, duration: 3600))
    #expect(digest.stalls == [.init(start: start + 94, durationMs: 19_000, capture: "hangs/late")])
  }

  @Test func aLatePongForAnOldPingIsIgnored() {
    var detector = StallDetector()
    _ = detector.tick(now: zero)
    #expect(detector.pong(sentAt: zero - .seconds(1), now: zero + .seconds(1)).isEmpty)
    #expect(detector.outstandingSince == zero)
  }

  @Test func staleBuildDetection() {
    let started = Date(timeIntervalSince1970: 1_000)
    let running = BuildStamp(version: "0.11.7", build: "120", executableModified: nil)
    let same = BuildStamp(version: "0.11.7", build: "120", executableModified: started.addingTimeInterval(-60))
    #expect(!BuildStamp.isStale(running: running, installed: same, processStarted: started))
    let rebuilt = BuildStamp(version: "0.11.7", build: "120", executableModified: started.addingTimeInterval(3_600))
    #expect(BuildStamp.isStale(running: running, installed: rebuilt, processStarted: started))
    let bumped = BuildStamp(version: "0.11.8", build: "121", executableModified: nil)
    #expect(BuildStamp.isStale(running: running, installed: bumped, processStarted: started))
  }

  @Test func digestListsStallsGapsAndStaleBuilds() {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let window = DateInterval(start: start, duration: 24 * 3600)
    func event(_ name: String, at offset: TimeInterval, _ properties: [String: Any] = [:]) -> ActivityEvent {
      ActivityEvent.fromProperties(name, properties: properties, source: "mac", timestamp: start + offset)
    }
    let events = [
      event("heartbeat", at: 60),
      event("heartbeat", at: 60 + 15 * 60),
      event("main_thread_stall", at: 2_000, ["capture": "hangs/one", "started_at": (start + 1_995).ISO8601Format()]),
      event("main_thread_stall_recovered", at: 2_150, ["duration_ms": 155_000]),
      // 17 hours of silence.
      event("heartbeat", at: 60 + 15 * 60 + 17 * 3600),
      event(
        "app_build_stale", at: 70_000,
        ["running_build": "0.11.7 (1)", "installed_build": "0.11.7 (2)", "level": "warning", "message": "x"]),
    ]
    let digest = ActivityDigest(events: events, reports: [], window: window)
    #expect(digest.stalls == [.init(start: start + 1_995, durationMs: 155_000, capture: "hangs/one")])
    #expect(digest.heartbeatGaps.count == 1)
    #expect(digest.staleBuilds.count == 1)
    #expect(!digest.isQuiet)
    // The stale build has its own line, not a Problems entry too.
    #expect(digest.problems.isEmpty)
    let markdown = digest.markdown(timeZone: .gmt)
    #expect(markdown.contains("## Mac app health"))
    #expect(markdown.contains("155 s; sample in hangs/one"))
    #expect(markdown.contains("(1020 min)"))
    #expect(markdown.contains("running 0.11.7 (1), installed 0.11.7 (2)"))
  }

  /// #171: the recovery was logged 100 ms before its stall.
  @Test func digestJoinsARecoveryLoggedJustBeforeItsStall() throws {
    let second = try Date("2026-12-31T04:47:29Z", strategy: .iso8601)
    let recovered = second.addingTimeInterval(0.160)
    let stalled = second.addingTimeInterval(0.262)
    let events = [
      ActivityEvent.fromProperties(
        "main_thread_stall_recovered", properties: ["duration_ms": 9_981], source: "mac", timestamp: recovered),
      ActivityEvent.fromProperties(
        "main_thread_stall",
        properties: [
          "waited_ms": 8_374, "capture": "hangs/late",
          "started_at": stalled.addingTimeInterval(-8.374).ISO8601Format(),
        ],
        source: "mac", timestamp: stalled),
    ]
    let window = DateInterval(start: recovered.addingTimeInterval(-3600), duration: 2 * 3600)
    let digest = ActivityDigest(events: events, reports: [], window: window)
    #expect(
      digest.stalls == [.init(start: recovered.addingTimeInterval(-9.981), durationMs: 9_981, capture: "hangs/late")])
    let markdown = digest.markdown(timeZone: .gmt)
    #expect(markdown.contains("9 s; sample in hangs/late"))
    #expect(!markdown.contains("no recovery logged"))
  }

  @Test func digestKeepsALaterStallApartFromAnEarlierRecovery() {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    func event(_ name: String, at offset: TimeInterval, _ properties: [String: Any]) -> ActivityEvent {
      ActivityEvent.fromProperties(name, properties: properties, source: "mac", timestamp: start + offset)
    }
    let events = [
      event("main_thread_stall_recovered", at: 100, ["duration_ms": 9_000]),
      event("main_thread_stall", at: 108, ["started_at": (start + 102).ISO8601Format()]),
    ]
    let digest = ActivityDigest(events: events, reports: [], window: DateInterval(start: start, duration: 3600))
    #expect(
      digest.stalls == [
        .init(start: start + 91, durationMs: 9_000, capture: nil),
        .init(start: start + 102, durationMs: nil, capture: nil),
      ])
  }

  @Test func digestGivesOneEntryToARecoveryWhoseStallBeganBeforeTheWindow() {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let events = [
      ActivityEvent.fromProperties(
        "main_thread_stall", properties: ["started_at": (start - 20).ISO8601Format()], source: "mac",
        timestamp: start - 14),
      ActivityEvent.fromProperties(
        "main_thread_stall_recovered", properties: ["duration_ms": 30_000], source: "mac", timestamp: start + 10),
    ]
    let digest = ActivityDigest(events: events, reports: [], window: DateInterval(start: start, duration: 3600))
    #expect(digest.stalls == [.init(start: start - 20, durationMs: 30_000, capture: nil)])
  }

  /// #171: the sample is reported after the stall, and may land after a quick recovery.
  @Test func digestAttachesASampleLoggedAfterTheRecovery() {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    func event(_ name: String, at offset: TimeInterval, _ properties: [String: Any]) -> ActivityEvent {
      ActivityEvent.fromProperties(name, properties: properties, source: "mac", timestamp: start + offset)
    }
    let events = [
      event("main_thread_stall", at: 100, ["started_at": (start + 92).ISO8601Format()]),
      event("main_thread_stall_recovered", at: 100.5, ["duration_ms": 8_500]),
      event("main_thread_stall_sampled", at: 102, ["capture": "hangs/after"]),
      // A sample long after a recovery is not that stall's.
      event("main_thread_stall", at: 200, ["started_at": (start + 194).ISO8601Format()]),
      event("main_thread_stall_recovered", at: 201, ["duration_ms": 7_000]),
      event("main_thread_stall_sampled", at: 900, ["capture": "hangs/stray"]),
    ]
    let digest = ActivityDigest(events: events, reports: [], window: DateInterval(start: start, duration: 3600))
    #expect(
      digest.stalls == [
        .init(start: start + 92, durationMs: 8_500, capture: "hangs/after"),
        .init(start: start + 194, durationMs: 7_000, capture: nil),
      ])
  }

  @Test func digestSaysWhenAStaleBuildHasTheSameVersion() {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let stale = ActivityEvent.fromProperties(
      "app_build_stale",
      properties: [
        "running_build": "0.11.11 (160)", "installed_build": "0.11.11 (160)", "level": "warning", "message": "x",
        "installed_at": "2027-01-15T10:30:00Z",
      ],
      source: "mac", timestamp: start + 60)
    let digest = ActivityDigest(events: [stale], reports: [], window: DateInterval(start: start, duration: 3600))
    let markdown = digest.markdown(timeZone: .gmt)
    #expect(markdown.contains("same version, rebuilt at"))
    #expect(markdown.contains("10:30"))
    #expect(markdown.contains("0.11.11 (160)"))
    #expect(!markdown.contains("running 0.11.11 (160), installed 0.11.11 (160)"))
  }

  /// #171: the stall is written before `sample` launches, and a recovery
  /// detected while the launch is slow still lands after it.
  @Test func stallIsLoggedBeforeASlowSampleAndTheRecoveryAfterIt() {
    struct Entry: Equatable, Sendable {
      var event: String
      var timestamp: Date?
      var startedAt: String?
      var capture: String?
    }
    let entries = Recorded<Entry>()
    let sampleStarted = DispatchSemaphore(value: 0)
    let letSampleReturn = DispatchSemaphore(value: 0)
    let log = StallEventLog(
      record: { event, properties, timestamp in
        entries.append(
          Entry(
            event: event,
            timestamp: event == "main_thread_stall_sampled" ? nil : timestamp,
            startedAt: properties["started_at"] as? String,
            capture: properties["capture"] as? String))
      },
      sample: {
        entries.append(Entry(event: "sample"))
        sampleStarted.signal()
        letSampleReturn.wait()
        return URL(filePath: "/tmp/hangs/one")
      })
    let stalledAt = Date(timeIntervalSince1970: 1_800_000_000)
    let recoveredAt = stalledAt + 1.5

    log.enqueue([.stallStarted(waited: .seconds(8), capture: true)], detectedAt: stalledAt)
    log.enqueue([.sendPing, .recovered(duration: .seconds(10))], detectedAt: recoveredAt)
    sampleStarted.wait()
    let stall = Entry(
      event: "main_thread_stall", timestamp: stalledAt, startedAt: (stalledAt - 8).ISO8601Format())
    #expect(entries.all == [stall, Entry(event: "sample")])

    letSampleReturn.signal()
    log.flush()
    #expect(
      entries.all == [
        stall,
        Entry(event: "sample"),
        Entry(event: "main_thread_stall_sampled", capture: "/tmp/hangs/one"),
        Entry(event: "main_thread_stall_recovered", timestamp: recoveredAt),
      ])
  }

  @Test func anUnsampledStallLogsNoSampleUntilItRunsLong() {
    let events = Recorded<String>()
    let log = StallEventLog(
      record: { event, _, _ in events.append(event) },
      sample: { URL(filePath: "/tmp/hangs/two") })
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    log.enqueue([.stallStarted(waited: .seconds(6), capture: false)], detectedAt: now)
    log.flush()
    #expect(events.all == ["main_thread_stall"])
    log.enqueue([.longStallCapture(waited: .seconds(11))], detectedAt: now + 5)
    log.flush()
    #expect(events.all == ["main_thread_stall", "main_thread_stall_sampled"])
  }
}

private final class Recorded<Element: Sendable>: Sendable {
  private let elements = Mutex<[Element]>([])

  var all: [Element] { elements.withLock { $0 } }

  func append(_ element: Element) {
    elements.withLock { $0.append(element) }
  }
}
