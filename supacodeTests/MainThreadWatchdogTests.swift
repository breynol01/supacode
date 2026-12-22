import Foundation
import SupacodeRemoteKit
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
}
