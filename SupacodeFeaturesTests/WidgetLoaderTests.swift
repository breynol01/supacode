import Clocks
import ConcurrencyExtras
import Foundation
import SupacodeRemoteKit
import Testing

/// Fork (remote widget): when the widget trusts its cache, asks the Mac, or
/// shows old rows.
struct WidgetLoaderTests {
  nonisolated static let now = Date(timeIntervalSince1970: 10_000)
  nonisolated static let old = WidgetSummary(hostName: "Mac", updatedAt: now - 60, rows: [])
  nonisolated static let fresh = WidgetSummary(
    hostName: "Mac", updatedAt: now, rows: [.init(worktreeID: "a", surfaceID: "1", title: "a", state: .working)])

  struct Unreachable: Error {}

  @Test func notSetUpNeverConnects() async {
    let content = await WidgetLoader.load(
      isConfigured: false, cached: .init(summary: Self.old, savedAt: Self.now), now: Self.now,
      fetch: {
        Issue.record("fetched")
        return Self.fresh
      }, save: { _ in })
    #expect(content == WidgetContent(summary: nil, status: .needsSetup))
  }

  @Test func youngCacheSkipsTheMac() async {
    let content = await WidgetLoader.load(
      isConfigured: true, cached: .init(summary: Self.old, savedAt: Self.now - 9), now: Self.now,
      fetch: {
        Issue.record("fetched")
        return Self.fresh
      }, save: { _ in })
    #expect(content == WidgetContent(summary: Self.old, status: .live))
  }

  @Test func aTapWaitsUntilNewerDataIsSaved() {
    var taps = WidgetRefreshTaps()
    #expect(!taps.isWaiting(savedAt: nil, now: Self.now))
    taps.tap(at: Self.now + 0.8)
    #expect(taps.count == 1)
    #expect(taps.isWaiting(savedAt: nil, now: Self.now + 1))
    #expect(taps.isWaiting(savedAt: Self.now - 3, now: Self.now + 1))
    #expect(taps.isWaiting(savedAt: Self.now, now: Self.now + 1))
    #expect(!taps.isWaiting(savedAt: Self.now + 1, now: Self.now + 2))
    // The Mac never answered: the next scheduled load isn't this tap's.
    #expect(!taps.isWaiting(savedAt: Self.now - 3, now: Self.now + 900))
  }

  /// Ten seconds old, or saved by a clock since set back.
  @Test(arguments: [-10.0, 60])
  func otherwiseItFetchesAndSaves(_ age: TimeInterval) async {
    var saved: WidgetCache?
    let content = await WidgetLoader.load(
      isConfigured: true, cached: .init(summary: Self.old, savedAt: Self.now + age), now: Self.now,
      fetch: { Self.fresh }, save: { saved = $0 })
    #expect(content == WidgetContent(summary: Self.fresh, status: .live))
    #expect(saved == WidgetCache(summary: Self.fresh, savedAt: Self.now))
  }

  @Test func failureKeepsTheOldRows() async {
    let content = await WidgetLoader.load(
      isConfigured: true, cached: .init(summary: Self.old, savedAt: Self.now - 600), now: Self.now,
      fetch: { throw Unreachable() }, save: { _ in Issue.record("saved") })
    #expect(content == WidgetContent(summary: Self.old, status: .unreachable))
  }

  @Test func givesUpOnADialThatIgnoresCancellation() async {
    let clock = TestClock()
    let load = Task {
      await WidgetLoader.load(
        isConfigured: true, cached: nil, now: Self.now, clock: clock,
        fetch: {
          await withUnsafeContinuation { (_: UnsafeContinuation<Void, Never>) in }
          return Self.fresh
        }, save: { _ in })
    }
    await Task.megaYield()
    await clock.advance(by: WidgetLoader.timeout)
    #expect(await load.value == WidgetContent(summary: nil, status: .unreachable))
  }

  @Test func quietWidgetsRefreshLessOften() {
    let quiet = WidgetContent(summary: Self.old, status: .live)
    #expect(quiet.nextRefresh(after: Self.now) == Self.now + 3600)
    #expect(WidgetContent(summary: Self.fresh, status: .live).nextRefresh(after: Self.now) == Self.now + 900)
    #expect(WidgetContent(summary: Self.old, status: .unreachable).nextRefresh(after: Self.now) == Self.now + 900)
  }

  @Test(arguments: [
    (-30.0, "now"), (59, "now"), (60, "1m"), (3_599, "59m"), (3_600, "1h"), (86_399, "23h"), (200_000, "2d"),
  ])
  func agesAreCompact(_ seconds: TimeInterval, _ text: String) {
    #expect(WidgetAge.text(since: Self.now - seconds, now: Self.now) == text)
  }

  @Test func fetchLogKeepsTheNewestAndReturnsOnlyNewOnes() {
    let store = RemoteWidgetStore(
      root: FileManager.default.temporaryDirectory.appending(path: "widget-log-\(UUID().uuidString)"))
    defer { try? FileManager.default.removeItem(at: store.root) }
    for index in 0..<45 {
      WidgetFetchRecord.append(WidgetFetchRecord(startedAt: Self.now + TimeInterval(index)), to: store)
    }
    #expect(WidgetFetchRecord.recorded(after: nil, in: store).map(\.startedAt).first == Self.now + 5)
    #expect(WidgetFetchRecord.recorded(after: Self.now + 43, in: store).map(\.startedAt) == [Self.now + 44])
  }

  @Test func redrawsEachMinuteOnlyWhileSomethingIsCounting() {
    #expect(WidgetContent(summary: Self.fresh, status: .live).redrawTimes(from: Self.now) == [Self.now])
    var counting = Self.fresh
    counting.rows[0].since = Self.now - 60
    let times = WidgetContent(summary: counting, status: .live).redrawTimes(from: Self.now)
    #expect(times.prefix(3) == [Self.now, Self.now + 60, Self.now + 120])
    #expect(times == times.sorted())
    // Each costs a tap on ↻ about a tenth of a second.
    #expect(times.count <= 15)
    #expect(times.last == Self.now + 7_200)
  }

  @Test func registersOncePerTokenMacAndDay() {
    func needed(_ token: String, _ host: String, after seconds: TimeInterval) -> Bool {
      WidgetPushRegistration.isNeeded(
        token: token, host: host, last: .init(token: "aa", host: "mac:22", registeredAt: Self.now),
        now: Self.now + seconds)
    }
    #expect(WidgetPushRegistration.isNeeded(token: "aa", host: "mac:22", last: nil, now: Self.now))
    #expect(!needed("aa", "mac:22", after: 60))
    #expect(needed("bb", "mac:22", after: 60))
    #expect(needed("aa", "other:22", after: 60))
    #expect(needed("aa", "mac:22", after: 90_000))
  }
}
