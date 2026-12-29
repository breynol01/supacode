import Clocks
import ConcurrencyExtras
import Foundation
import SupacodeRemoteKit
import Testing

@testable import supacode

/// Fork (remote widget): the Mac's side of the Home Screen widget.
struct RemoteWidgetTests {
  nonisolated static let start = Date(timeIntervalSince1970: 1_000)

  // MARK: Times.

  @Test func clockStampsChangesButNotTheFirstState() {
    var clock = RemoteActivityClock()
    let surface = UUID()
    let first = clock.record(surfaceID: surface, activity: .busy, now: Self.start)
    #expect(first)
    #expect(clock.entries[surface] == .init(state: .working, since: nil))
    let compacting = clock.record(surfaceID: surface, activity: .compacting, now: Self.start + 1)
    #expect(!compacting)
    let waiting = clock.record(surfaceID: surface, activity: .awaitingInput, now: Self.start + 2)
    #expect(waiting)
    #expect(clock.entries[surface]?.since == Self.start + 2)
    let repeated = clock.record(surfaceID: surface, activity: .awaitingInput, now: Self.start + 9)
    #expect(!repeated)
    #expect(clock.entries[surface]?.since == Self.start + 2)
    let gone = clock.record(surfaceID: surface, activity: nil, now: Self.start + 10)
    #expect(gone)
    #expect(clock.entries.isEmpty)
    let stillGone = clock.record(surfaceID: surface, activity: nil, now: Self.start + 11)
    #expect(!stillGone)
  }

  @Test func clockKeepsTimesAcrossARelaunch() {
    let (same, changed, unseen, old) = (UUID(), UUID(), UUID(), UUID())
    var before = RemoteActivityClock()
    for surface in [same, changed, unseen, old] {
      _ = before.record(surfaceID: surface, activity: .busy, now: Self.start)
      _ = before.record(
        surfaceID: surface, activity: .idle, now: surface == old ? Self.start : Self.start + 3_000_000)
    }
    let relaunch = Self.start + 3_000_100
    var after = RemoteActivityClock(saved: before.saved, now: relaunch)
    #expect(after.entries.isEmpty)
    let restored = after.record(surfaceID: same, activity: .idle, now: relaunch)
    #expect(restored)
    #expect(after.entries[same]?.since == Self.start + 3_000_000)
    // It moved on while nobody watched, so when is unknown.
    _ = after.record(surfaceID: changed, activity: .busy, now: relaunch)
    #expect(after.entries[changed] == .init(state: .working, since: nil))
    _ = after.record(surfaceID: old, activity: .idle, now: relaunch)
    #expect(after.entries[old]?.since == nil)
    // A tab not seen yet survives a second quick relaunch.
    var again = RemoteActivityClock(saved: after.saved, now: relaunch)
    _ = again.record(surfaceID: unseen, activity: .idle, now: relaunch)
    #expect(again.entries[unseen]?.since == Self.start + 3_000_000)
  }

  // MARK: Nudges.

  @Test func nudgesCollapseBurstsAndSpaceOut() {
    var policy = WidgetNudgePolicy()
    let first = policy.changed(needsYou: false, now: Self.start)
    #expect(first == Self.start + 5)
    let inBurst = policy.changed(needsYou: true, now: Self.start + 2)
    #expect(inBurst == nil)
    policy.sent(now: Self.start + 5)
    let soon = policy.changed(needsYou: false, now: Self.start + 10)
    #expect(soon == Self.start + 65)
    let later = policy.changed(needsYou: false, now: Self.start + 20)
    #expect(later == nil)
    // Someone needs you: don't sit out the minute.
    let urgent = policy.changed(needsYou: true, now: Self.start + 30)
    #expect(urgent == Self.start + 35)
    policy.sent(now: Self.start + 35)
    let afterAWhile = policy.changed(needsYou: false, now: Self.start + 500)
    #expect(afterAWhile == Self.start + 505)
  }

  @Test func nudgerSendsOncePerBurstAndPullsForwardWhenNeeded() async {
    let clock = TestClock()
    let now = LockIsolated(Self.start)
    let sent = LockIsolated(0)
    let nudger = WidgetNudger(clock: clock, now: { now.value }, send: { sent.withValue { $0 += 1 } })
    func advance(_ seconds: Int) async {
      now.withValue { $0 += TimeInterval(seconds) }
      await clock.advance(by: .seconds(seconds))
      await Task.megaYield()
    }
    await nudger.changed(needsYou: false)
    await nudger.changed(needsYou: false)
    await Task.megaYield()
    await advance(5)
    #expect(sent.value == 1)
    await nudger.changed(needsYou: false)
    await Task.megaYield()
    await advance(10)
    #expect(sent.value == 1)
    await nudger.changed(needsYou: true)
    await Task.megaYield()
    await advance(5)
    #expect(sent.value == 2)
    // The push it replaced must not fire as well.
    await advance(120)
    #expect(sent.value == 2)
  }

  // MARK: Registration.

  @Test func widgetTokensNeverMixWithAlertDevices() throws {
    var settings = RemoteSettings()
    func device(_ token: String) -> RemoteDevice {
      RemoteDevice(token: token, environment: .sandbox, name: "iPhone", registeredAt: Self.start)
    }
    settings.register(device("aa"))
    settings.register(device("bb"), for: .widget)
    settings.register(device("bb"), for: .widget)
    #expect(settings.devices.map(\.token) == ["aa"])
    #expect(settings.widgetDevices.map(\.token) == ["bb"])
    settings.removeDevice(token: "bb")
    #expect(settings.widgetDevices.count == 1)
    let decoded = try JSONDecoder().decode(RemoteSettings.self, from: JSONEncoder().encode(settings))
    #expect(decoded == settings)
    settings.removeDevice(token: "bb", for: .widget)
    #expect(settings.widgetDevices.isEmpty)
    #expect(settings.devices.count == 1)
  }

  @Test func registerCommandNamesTheKindOnlyForWidgets() {
    let builder = RemoteCommandBuilder(cliPath: "supacode")
    let alert = builder.registerDevice(token: "aa", environment: .sandbox, name: "iPhone")
    let widget = builder.registerDevice(token: "aa", environment: .sandbox, name: "iPhone", target: .widget)
    #expect(!alert.contains("--kind"))
    #expect(widget.contains("'--kind' 'widget'"))
  }

  @Test func widgetPushUsesWidgetKitsTypeAndTopic() throws {
    let headers = APNsRequestBuilder.widgetHeaders(
      credentials: .init(teamID: "T", keyID: "K", topic: "app.example"), jwt: "J")
    #expect(headers["apns-push-type"] == "widgets")
    #expect(headers["apns-topic"] == "app.example.push-type.widgets")
    #expect(headers["authorization"] == "bearer J")
    let body = try JSONSerialization.jsonObject(with: APNsRequestBuilder.widgetBody) as? [String: [String: Bool]]
    #expect(body == ["aps": ["content-changed": true]])
  }
}
