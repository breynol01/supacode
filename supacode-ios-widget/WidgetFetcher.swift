import Foundation
import NIOCore
import SupacodeRemoteKit
@preconcurrency import WidgetKit  // `WidgetCenter` predates Sendable.

/// Asks the Mac for its snapshot, over the same SSH path as the app.
enum WidgetFetcher {
  /// One network thread, not one per core: each costs memory, and iOS gives a
  /// widget little. Has to happen before anything touches NIO.
  private static let useOneNetworkThread: Void = {
    NIOSingletons.groupLoopCountSuggestion = 1
    NIOSingletons.blockingPoolThreadCountSuggestion = 1
  }()

  static func load() async -> WidgetContent {
    _ = useOneNetworkThread
    guard let store = RemoteWidgetStore.appGroup(), let host = store.read(HostConfig.self, from: .host) else {
      return WidgetContent(summary: nil, status: .needsSetup)
    }
    let now = Date()
    let token = await pushTokenToRegister(host: host, store: store, now: now)
    let cached = store.read(WidgetCache.self, from: .summary)
    let isTap = store.read(WidgetRefreshTaps.self, from: .taps)?.isWaiting(savedAt: cached?.savedAt, now: now) == true
    return await WidgetLoader.load(
      isConfigured: host.isComplete,
      cached: cached,
      now: now,
      // A token waiting to be registered needs a connection anyway, and
      // someone who taps ↻ wants to know what's true now.
      ignoringYoungCache: token != nil || isTap,
      fetch: { try await fetch(host: host, store: store, token: token, isTap: isTap) },
      save: { _ = try? store.write($0, to: .summary) }
    )
  }

  private static func fetch(
    host: HostConfig, store: RemoteWidgetStore, token: String?, isTap: Bool
  ) async throws -> WidgetSummary {
    let started = ContinuousClock.now
    var record = WidgetFetchRecord(startedAt: Date())
    record.isTap = isTap
    record.startMegabytes = WidgetFetchRecord.megabytes().now
    let result: Result<RemoteSnapshot, any Error>
    do {
      let data = try await RemoteConnection.shared.run(
        host.commands.snapshot(), config: host, deadline: WidgetLoader.timeout)
      record.fetchedMegabytes = WidgetFetchRecord.megabytes().peak
      let snapshot = try RemoteCoding.decoder().decode(RemoteSnapshot.self, from: data)
      guard snapshot.protocolVersion <= RemoteProtocol.version else {
        throw RemoteConnectionError.unsupportedMac(protocolVersion: snapshot.protocolVersion)
      }
      result = .success(snapshot)
      record.host = await RemoteConnection.shared.connectedHost
    } catch {
      result = .failure(error)
      record.error = String(reflecting: error)
    }
    let elapsed = started.duration(to: .now).components
    record.milliseconds = Int(elapsed.seconds) * 1_000 + Int(elapsed.attoseconds / 1_000_000_000_000_000)
    record.peakMegabytes = WidgetFetchRecord.megabytes().peak
    WidgetFetchRecord.append(record, to: store)
    if case .success(let snapshot) = result, let token { await register(token, with: snapshot, host: host, store: store) }
    // iOS suspends the process next; a socket left open would be dead on wake.
    await RemoteConnection.shared.disconnect()
    return WidgetSummary(snapshot: try result.get())
  }

  // MARK: Push.

  private static func pushTokenToRegister(host: HostConfig, store: RemoteWidgetStore, now: Date) async -> String? {
    guard let info = await WidgetCenter.shared.currentPushInfo else { return nil }
    let token = info.token.map { String(format: "%02x", $0) }.joined()
    let last = store.read(WidgetPushRegistration.self, from: .registration)
    return WidgetPushRegistration.isNeeded(token: token, host: host.pinKey, last: last, now: now) ? token : nil
  }

  /// Best effort: a failure tries again on the next load.
  private static func register(
    _ token: String, with snapshot: RemoteSnapshot, host: HostConfig, store: RemoteWidgetStore
  ) async {
    // An older Mac would take it for an alert token.
    guard (snapshot.protocolRevision ?? 1) >= RemoteProtocol.widgetPushRevision else { return }
    let command = host.commands.registerDevice(
      token: token, environment: PushEnvironment.current, name: await PushEnvironment.deviceName, target: .widget)
    guard (try? await RemoteConnection.shared.run(command, config: host, deadline: .seconds(5))) != nil else { return }
    _ = try? store.write(
      WidgetPushRegistration(token: token, host: host.pinKey, registeredAt: Date()), to: .registration)
  }
}
