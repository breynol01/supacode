import ComposableArchitecture
import Foundation
import SupacodeRemoteKit
import Testing

@testable import SupacodeRemote

/// Fork (remote companion): the home Wi-Fi fallback address.
@MainActor
struct HostFallbackTests {
  static func host(_ primary: String, fallback: String = "") -> HostConfig {
    var host = HostConfig()
    host.hostname = primary
    host.fallbackHostname = fallback
    host.username = "me"
    return host
  }

  @Test func candidatesArePrimaryThenADistinctFallback() {
    #expect(Self.host("mac.example.ts.net").candidateHosts == ["mac.example.ts.net"])
    #expect(
      Self.host(" mac.example.ts.net ", fallback: " mac.local ").candidateHosts == ["mac.example.ts.net", "mac.local"])
    #expect(Self.host("Mac.local", fallback: "mac.local").candidateHosts == ["Mac.local"])
    #expect(Self.host("mac.example.ts.net", fallback: "   ").candidateHosts == ["mac.example.ts.net"])
  }

  @Test func eachAddressPinsSeparately() {
    let host = Self.host("Mac.example.ts.net", fallback: "mac.local")
    #expect(host.pinKey == "mac.example.ts.net:22")
    #expect(host.pinKey(for: "mac.local") == "mac.local:22")
  }

  @Test func oldHostFilesDecodeWithoutAFallback() throws {
    let json = #"{"hostname":"mac.local","port":22,"username":"me","cliPath":"/bin/supacode"}"#
    let host = try JSONDecoder().decode(HostConfig.self, from: Data(json.utf8))
    #expect(host.fallbackHostname.isEmpty)
    #expect(host.candidateHosts == ["mac.local"])
  }

  @Test func onlyUnreachableAddressesFallBack() {
    struct Unreachable: Error {}
    #expect(RemoteConnection.shouldTryNextHost(after: Unreachable()))
    #expect(RemoteConnection.shouldTryNextHost(after: URLError(.cannotFindHost)))
    #expect(!RemoteConnection.shouldTryNextHost(after: RemoteConnectionError.authenticationRejected))
    #expect(
      !RemoteConnection.shouldTryNextHost(after: HostKeyMismatch(expectedFingerprint: "a", presentedFingerprint: "b")))
    #expect(!RemoteConnection.shouldTryNextHost(after: CancellationError()))
  }

  @Test func theLastAddressThatConnectedIsDialedFirst() {
    let host = Self.host("mac.example.ts.net", fallback: "mac.local")
    #expect(host.candidateHosts(preferring: "mac.local") == ["mac.local", "mac.example.ts.net"])
    #expect(host.candidateHosts(preferring: "mac.example.ts.net") == ["mac.example.ts.net", "mac.local"])
    #expect(host.candidateHosts(preferring: "old.local") == ["mac.example.ts.net", "mac.local"])
    #expect(host.candidateHosts(preferring: nil) == ["mac.example.ts.net", "mac.local"])
  }

  @Test func testConnectionNamesTheAddressThatAnswered() async {
    let store = TestStore(initialState: RemoteSettingsFeature.State()) {
      RemoteSettingsFeature()
    } withDependencies: {
      $0.remoteClient.snapshot = { _ in
        RemoteSnapshot(
          protocolVersion: RemoteProtocol.version, hostName: "Studio", generatedAt: Date(), repositories: [])
      }
      $0.remoteClient.connectedHost = { "mac.local" }
    }
    store.exhaustivity = .off
    await store.send(.binding(.set(\.draft, Self.host("mac.example.ts.net", fallback: "mac.local"))))
    await store.send(.testConnectionTapped)
    await store.receive(\.connectionTested) {
      $0.isWorking = false
      $0.status = .success("Connected to Studio via mac.local: 0 repositories, 0 worktrees.")
    }
  }
}

/// #141: the fallback address is raced after a short stagger instead of
/// waiting out the primary's 10 s connect timeout.
struct StaggeredDialTests {
  struct Unreachable: Error, Equatable {
    let host: String
  }

  static let hosts = ["mac.example.ts.net", "mac.local"]

  /// Runs the race with a scripted dialer and records what it dialed and closed.
  final class Harness: Sendable {
    let clock = TestClock()
    let dialed = LockIsolated<[String]>([])
    let closed = LockIsolated<[String]>([])

    func race(
      hosts: [String] = StaggeredDialTests.hosts,
      errorOrder: [String] = StaggeredDialTests.hosts,
      dial: @escaping @Sendable (String, TestClock<Duration>) async throws -> String
    ) -> Task<String, any Error> {
      Task {
        try await RemoteConnection.raceDials(
          hosts: hosts,
          errorOrder: errorOrder,
          clock: self.clock,
          dial: { host in
            self.dialed.withValue { $0.append(host) }
            return try await dial(host, self.clock)
          },
          close: { connection in self.closed.withValue { $0.append(connection) } }
        ).host
      }
    }

    func waitForClose() async {
      for _ in 0..<10_000 where closed.value.isEmpty { await Task.yield() }
    }
  }

  /// A dial that times out after 10 s, like an address that never answers.
  static func timeOut(_ host: String, _ clock: TestClock<Duration>) async throws -> String {
    try await clock.sleep(for: .seconds(10))
    throw Unreachable(host: host)
  }

  @Test func unreachablePrimaryConnectsThroughTheFallbackAfterTheStagger() async throws {
    let harness = Harness()
    let task = harness.race { host, clock in
      if host == "mac.local" { return host }
      return try await Self.timeOut(host, clock)
    }
    await harness.clock.advance(by: .milliseconds(900))
    #expect(harness.dialed.value == ["mac.example.ts.net"])
    await harness.clock.advance(by: .milliseconds(100))
    #expect(try await task.value == "mac.local")
    #expect(harness.dialed.value == Self.hosts)
  }

  @Test func reachablePrimaryNeverDialsTheFallback() async throws {
    let harness = Harness()
    let task = harness.race { host, _ in host }
    #expect(try await task.value == "mac.example.ts.net")
    await harness.clock.advance(by: .seconds(10))
    #expect(harness.dialed.value == ["mac.example.ts.net"])
    #expect(harness.closed.value.isEmpty)
  }

  @Test func primaryThatFailsFastStartsTheFallbackAtOnce() async throws {
    let harness = Harness()
    let task = harness.race { host, _ in
      if host == "mac.local" { return host }
      throw Unreachable(host: host)
    }
    #expect(try await task.value == "mac.local")
    #expect(harness.dialed.value == Self.hosts)
  }

  @Test func keyMismatchOnThePrimaryFailsWithoutDialingTheFallback() async {
    let harness = Harness()
    let task = harness.race { host, _ in
      if host == "mac.local" { return host }
      throw HostKeyMismatch(expectedFingerprint: "a", presentedFingerprint: "b")
    }
    await #expect(throws: HostKeyMismatch.self) { try await task.value }
    #expect(harness.dialed.value == ["mac.example.ts.net"])
  }

  @Test func keyMismatchOnTheFallbackFailsWhileThePrimaryIsStillDialing() async {
    let harness = Harness()
    let task = harness.race { host, clock in
      if host == "mac.local" { throw HostKeyMismatch(expectedFingerprint: "a", presentedFingerprint: "b") }
      return try await Self.timeOut(host, clock)
    }
    await harness.clock.advance(by: .seconds(1))
    await #expect(throws: HostKeyMismatch.self) { try await task.value }
  }

  @Test func rejectedKeyOnEitherAddressFails() async {
    for rejecting in Self.hosts {
      let harness = Harness()
      let task = harness.race { host, clock in
        if host == rejecting { throw RemoteConnectionError.authenticationRejected }
        return try await Self.timeOut(host, clock)
      }
      await harness.clock.advance(by: .seconds(1))
      await #expect(throws: RemoteConnectionError.authenticationRejected) { try await task.value }
    }
  }

  @Test func whenEveryAddressFailsThePrimaryErrorIsReported() async {
    let harness = Harness()
    // The fallback connected last time, so it is dialed first.
    let task = harness.race(hosts: Self.hosts.reversed()) { host, _ in throw Unreachable(host: host) }
    await #expect(throws: Unreachable(host: "mac.example.ts.net")) { try await task.value }
    #expect(harness.dialed.value == ["mac.local", "mac.example.ts.net"])
  }

  @Test func theLosingDialIsCancelledAndClosed() async throws {
    let harness = Harness()
    let primaryCancelled = LockIsolated(false)
    let task = harness.race { host, clock in
      if host == "mac.local" { return host }
      // Connects anyway once cancelled, like a handshake that was already done.
      do { try await clock.sleep(for: .seconds(5)) } catch { primaryCancelled.setValue(true) }
      return host
    }
    await harness.clock.advance(by: .seconds(1))
    #expect(try await task.value == "mac.local")
    await harness.waitForClose()
    #expect(primaryCancelled.value)
    #expect(harness.closed.value == ["mac.example.ts.net"])
  }

  /// What `disconnect()` does to a connect in progress.
  @Test func cancellingTheRaceCancelsEveryDialAndClosesLateConnections() async {
    let harness = Harness()
    let cancelled = LockIsolated<Set<String>>([])
    let task = harness.race { host, clock in
      do {
        return try await Self.timeOut(host, clock)
      } catch is CancellationError {
        cancelled.withValue { _ = $0.insert(host) }
        // The primary connects anyway, like a handshake that was already done.
        if host == "mac.local" { throw CancellationError() }
        return host
      }
    }
    await harness.clock.advance(by: .seconds(1))
    #expect(harness.dialed.value == Self.hosts)
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    await harness.waitForClose()
    for _ in 0..<10_000 where cancelled.value.count < Self.hosts.count { await Task.yield() }
    #expect(cancelled.value == Set(Self.hosts))
    #expect(harness.closed.value == ["mac.example.ts.net"])
  }

  @MainActor @Test func theLastConnectedAddressIsRememberedForItsOwnConfigOnly() {
    let config = HostFallbackTests.host("mac.example.ts.net", fallback: "mac.local")
    var lastConnected = RemoteConnection.LastConnected()
    #expect(lastConnected.host(for: config) == nil)
    lastConnected.record("mac.local", for: config)
    #expect(lastConnected.host(for: config) == "mac.local")
    #expect(lastConnected.host(for: HostFallbackTests.host("other.example.ts.net", fallback: "mac.local")) == nil)
    var otherUser = config
    otherUser.username = "someone"
    #expect(lastConnected.host(for: otherUser) == nil)
  }
}

/// #34: concurrent connects share one dial.
struct SingleFlightTests {
  @Test func concurrentCallersShareOneRun() async throws {
    let flight = SingleFlight<String, Int>()
    let runs = LockIsolated(0)
    async let first = flight.run("mac") {
      runs.withValue { $0 += 1 }
      try await Task.sleep(for: .milliseconds(200))
      return 1
    }
    try await Task.sleep(for: .milliseconds(20))
    async let second = flight.run("mac") {
      runs.withValue { $0 += 1 }
      return 2
    }
    let results = try await [first, second]
    #expect(results == [1, 1])
    #expect(runs.value == 1)
    // Once it finishes, the next call runs again.
    #expect(try await flight.run("mac") { 3 } == 3)
  }
}
