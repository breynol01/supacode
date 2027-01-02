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

  @Test func aDialMayLastUntilEveryAddressTimedOut() {
    #expect(RemoteConnection.dialStaleAfter(Self.host("mac.example.ts.net")) == .seconds(22))
    #expect(RemoteConnection.dialStaleAfter(Self.host("mac.example.ts.net", fallback: "mac.local")) == .seconds(42))
  }

  @Test func connectTimesPastTheTimeoutAreTaggedAsSpanningTheBackground() {
    #expect(RemoteConnection.connectAttributes(host: "mac.local", elapsed: .milliseconds(241)) == ["host": "mac.local"])
    // TCP connect and login can each run to their own 10 s in the foreground.
    #expect(RemoteConnection.connectAttributes(host: "mac.local", elapsed: .seconds(19)) == ["host": "mac.local"])
    #expect(
      RemoteConnection.connectAttributes(host: "mac.local", elapsed: .seconds(44.5))
        == ["host": "mac.local", ActivityDigest.spannedBackgroundAttribute: "true"])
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

  nonisolated static let hosts = ["mac.example.ts.net", "mac.local"]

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
    lastConnected.clear()
    #expect(lastConnected.host(for: config) == nil)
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

  /// #116: a dial left over from before a suspension is replaced, not awaited.
  @Test func aDialPastItsTimeoutIsCancelledAndReplaced() async throws {
    let now = LockIsolated(ContinuousClock.now)
    let flight = SingleFlight<String, Int>(now: { now.value })
    let runs = LockIsolated(0)
    let started = AsyncStream<Void>.makeStream()
    let never = AsyncStream<Never>.makeStream()
    let hung = Task {
      try await flight.run("mac", staleAfter: .seconds(22)) {
        runs.withValue { $0 += 1 }
        started.continuation.yield()
        for await _ in never.stream {}
        try Task.checkCancellation()
        return 1
      }
    }
    for await _ in started.stream { break }
    now.withValue { $0 = $0.advanced(by: .seconds(3_374)) }
    let fresh = try await flight.run("mac", staleAfter: .seconds(22)) {
      runs.withValue { $0 += 1 }
      return 2
    }
    #expect(fresh == 2)
    #expect(runs.value == 2)
    await #expect(throws: CancellationError.self) { try await hung.value }
    never.continuation.finish()
  }
}

/// #116: the address loop with a fake dialer standing in for SSH.
@MainActor
struct AbandonedDialTests {
  struct SocketNotConnected: Error {}

  /// A dial that ignores cancellation until released, as one does while iOS
  /// holds the app suspended.
  nonisolated final class FakeDialer: Sendable {
    let now = LockIsolated(ContinuousClock.now)
    let dialed = LockIsolated<[String]>([])
    let closed = LockIsolated<[String]>([])
    let events = LockIsolated<[ActivityEvent]>([])
    let hangFirstDial: Bool
    let hungOutcome = LockIsolated<Result<String, any Error>>(.failure(SocketNotConnected()))
    let hung = AsyncStream<Void>.makeStream()
    let release = AsyncStream<Void>.makeStream()

    init(hangFirstDial: Bool = true) {
      self.hangFirstDial = hangFirstDial
    }

    var dialer: RemoteConnection.Dialer<String> {
      RemoteConnection.Dialer(
        dial: { host in
          let isFirst = self.dialed.withValue {
            $0.append(host)
            return $0.count == 1
          }
          guard self.hangFirstDial, isFirst else { return "fresh client on \(host)" }
          self.hung.continuation.yield()
          await Task { for await _ in self.release.stream { break } }.value
          return try self.hungOutcome.value.get()
        },
        close: { client in self.closed.withValue { $0.append(client) } },
        now: { self.now.value },
        record: ActivityRecorder { event in self.events.withValue { $0.append(event) } }
      )
    }

    func connect(on flight: SingleFlight<String, String>) async throws -> String {
      let dialer = self.dialer
      return try await flight.run("mac", staleAfter: .seconds(42)) {
        try await RemoteConnection.connect(hosts: ["mac.example.ts.net", "mac.local"], using: dialer).client
      }
    }

    /// Starts a dial, backgrounds the app under it (`disconnect()` cancels the
    /// flight), and comes back 56 minutes later to dial again.
    func dialAcrossASuspension() async throws -> (stale: Task<String, any Error>, fresh: String) {
      let flight = SingleFlight<String, String>(now: { self.now.value })
      let stale = Task { try await self.connect(on: flight) }
      for await _ in hung.stream { break }
      await flight.cancel()
      now.withValue { $0 = $0.advanced(by: .seconds(3_374)) }
      let fresh = try await connect(on: flight)
      return (stale, fresh)
    }
  }

  @Test func aDialPendingAcrossTheBackgroundIsReplacedAndItsLateErrorIsDropped() async throws {
    let fake = FakeDialer()
    let (stale, fresh) = try await fake.dialAcrossASuspension()
    #expect(fresh == "fresh client on mac.example.ts.net")

    fake.release.continuation.yield()
    await #expect(throws: CancellationError.self) { try await stale.value }
    // One replacement dial, and the stale dial's errno 57 didn't fall back.
    #expect(fake.dialed.value == ["mac.example.ts.net", "mac.example.ts.net"])
    #expect(fake.events.value.map(\.event) == ["connect"])
    #expect(fake.events.value.allSatisfy { $0.outcome == .ok && ($0.durationMs ?? 0) < 10_000 })
    #expect(fake.closed.value.isEmpty)
  }

  @Test func aClientThatArrivesAfterItsDialWasAbandonedIsClosed() async throws {
    let fake = FakeDialer()
    fake.hungOutcome.setValue(.success("stale client"))
    let (stale, fresh) = try await fake.dialAcrossASuspension()
    #expect(fresh == "fresh client on mac.example.ts.net")

    fake.release.continuation.yield()
    await #expect(throws: CancellationError.self) { try await stale.value }
    for _ in 0..<10_000 where fake.closed.value.isEmpty { await Task.yield() }
    #expect(fake.closed.value == ["stale client"])
    #expect(fake.events.value.count == 1)
    #expect(fake.events.value.allSatisfy { ($0.durationMs ?? 0) < 10_000 })
  }

  @Test func aDialStillInFlightPastEveryTimeoutIsReplacedWhenJoined() async throws {
    let fake = FakeDialer()
    let flight = SingleFlight<String, String>(now: { fake.now.value })
    let stale = Task { try await fake.connect(on: flight) }
    for await _ in fake.hung.stream { break }
    fake.now.withValue { $0 = $0.advanced(by: .seconds(5_543)) }
    #expect(try await fake.connect(on: flight) == "fresh client on mac.example.ts.net")

    fake.release.continuation.yield()
    await #expect(throws: CancellationError.self) { try await stale.value }
    #expect(fake.dialed.value == ["mac.example.ts.net", "mac.example.ts.net"])
    #expect(fake.events.value.count == 1)
    #expect(fake.events.value.allSatisfy { $0.attributes[ActivityDigest.spannedBackgroundAttribute] == nil })
  }

  @Test func aLiveDialThatFailsStillFallsBack() async throws {
    let fake = FakeDialer()
    let stale = Task {
      try await RemoteConnection.connect(
        hosts: ["mac.example.ts.net", "mac.local"], stagger: .seconds(60), using: fake.dialer)
    }
    for await _ in fake.hung.stream { break }
    fake.release.continuation.yield()
    #expect(try await stale.value.host == "mac.local")
    #expect(fake.events.value.map(\.outcome) == [.failed, .ok])
  }
}

/// #115: the exec channel sshd closed first, and the dials a launch makes.
struct RemoteConnectionTests {
  @Test func aChannelSshdClosedFirstIsCompleteOnceInboundEnded() {
    var output = RemoteConnection.ExecOutput()
    // The channel went before anything was read: a real failure.
    #expect(!RemoteConnection.execCompleted(output, despite: RemoteConnection.channelAlreadyClosed))
    // Inbound ended with no output at all (a fast command): complete.
    output.inboundEnded = true
    #expect(RemoteConnection.execCompleted(output, despite: RemoteConnection.channelAlreadyClosed))
    // A non-zero exit is kept, for `run` to report as the command's failure.
    output.exitCode = 1
    #expect(RemoteConnection.execCompleted(output, despite: RemoteConnection.channelAlreadyClosed))
    #expect(output.exitCode == 1)
    // Any other error is never swallowed.
    #expect(!RemoteConnection.execCompleted(output, despite: URLError(.networkConnectionLost)))
  }

  /// What launch does: the snapshot, diagnostics shipping and push
  /// registration all ask for the connection at once (#34), and one more
  /// arrives just as the dial finishes (#115).
  @Test func launchCallersShareOneDialAndTheFirstSnapshotGetsItsClient() async throws {
    let connection = SharedConnection<String, Int>()
    let dials = LockIsolated(0)
    let (dialGate, openDial) = AsyncStream.makeStream(of: Void.self)
    let (dialed, reportDialed) = AsyncStream.makeStream(of: Void.self)
    let connect: @Sendable () async throws -> Int = {
      try await connection.value(for: "mac", isLive: { _ in true }) {
        let client = dials.withValue {
          $0 += 1
          return $0
        }
        for await _ in dialGate { break }
        reportDialed.yield()
        return client
      }
    }
    async let snapshot = connect()
    async let diagnostics = connect()
    async let push = connect()
    // Whichever caller won the dial is now waiting on the gate; the other two
    // have joined it or will find its client.
    let late = Task {
      for await _ in dialed { break }
      // The dial is returning, but its callers have not resumed yet.
      return try await connect()
    }
    openDial.yield()
    openDial.finish()
    let clients = try await [snapshot, diagnostics, push]
    #expect(clients == [1, 1, 1])
    #expect(try await late.value == 1)
    #expect(try await connect() == 1)
    #expect(dials.value == 1)
  }

  @Test func aDeadOrDroppedConnectionDialsAgain() async throws {
    let connection = SharedConnection<String, Int>()
    let alive = LockIsolated(true)
    let closed = LockIsolated<[Int]>([])
    let next = LockIsolated(0)
    let close: @Sendable (Int) async -> Void = { value in closed.withValue { $0.append(value) } }
    let connect: @Sendable () async throws -> Int = {
      try await connection.value(for: "mac", isLive: { _ in alive.value }, close: close) {
        next.withValue {
          $0 += 1
          return $0
        }
      }
    }
    #expect(try await connect() == 1)
    alive.setValue(false)
    // The dead client is closed before its replacement is dialed.
    #expect(try await connect() == 2)
    #expect(closed.value == [1])
    alive.setValue(true)
    await connection.drop(close: close)
    #expect(closed.value == [1, 2])
    #expect(await connection.current == nil)
    #expect(try await connect() == 3)
  }

  /// A disconnect iOS suspended half way, finishing after the app came back,
  /// closes only the connection it was asked to (#115).
  @Test func aDropThatFinishesLateLeavesTheNextConnectionAlone() async throws {
    let connection = SharedConnection<String, Int>()
    let next = LockIsolated(0)
    let closed = LockIsolated<[Int]>([])
    let (closeGate, finishClose) = AsyncStream.makeStream(of: Void.self)
    let (closing, reportClosing) = AsyncStream.makeStream(of: Void.self)
    let connect: @Sendable () async throws -> Int = {
      try await connection.value(for: "mac", isLive: { _ in true }) {
        next.withValue {
          $0 += 1
          return $0
        }
      }
    }
    #expect(try await connect() == 1)
    let drop = Task {
      await connection.drop { value in
        reportClosing.yield()
        for await _ in closeGate { break }
        closed.withValue { $0.append(value) }
      }
    }
    for await _ in closing { break }
    #expect(try await connect() == 2)
    finishClose.yield()
    await drop.value
    #expect(closed.value == [1])
    #expect(await connection.current == 2)
  }

  /// #177: commands that failed on one connection drop it once, and a late
  /// one never closes the connection dialed after it.
  @Test func anIdentityCheckedDropOnlyDropsTheConnectionTheCallerUsed() async throws {
    let connection = SharedConnection<String, Int>()
    let closed = LockIsolated<[Int]>([])
    let next = LockIsolated(0)
    let close: @Sendable (Int) async -> Void = { value in closed.withValue { $0.append(value) } }
    let connect: @Sendable () async throws -> Int = {
      try await connection.value(for: "mac", isLive: { _ in true }) {
        next.withValue {
          $0 += 1
          return $0
        }
      }
    }
    #expect(try await connect() == 1)
    #expect(await connection.dropIfCurrent({ $0 == 1 }, close: close))
    #expect(await !connection.dropIfCurrent({ $0 == 1 }, close: close))
    #expect(try await connect() == 2)
    #expect(await !connection.dropIfCurrent({ $0 == 1 }, close: close))
    #expect(closed.value == [1])
    #expect(await connection.current == 2)
  }

  @Test func aDialThatFinishesAfterTheDropIsClosedNotStored() async throws {
    let connection = SharedConnection<String, Int>()
    let closed = LockIsolated<[Int]>([])
    let (dialing, reportDialing) = AsyncStream.makeStream(of: Void.self)
    let (gate, release) = AsyncStream.makeStream(of: Void.self)
    let late = Task {
      try await connection.value(
        for: "mac", isLive: { _ in true }, close: { value in closed.withValue { $0.append(value) } }
      ) {
        reportDialing.yield()
        // Ignores cancellation, as a dial does while the app is suspended.
        await Task { for await _ in gate { break } }.value
        return 1
      }
    }
    for await _ in dialing { break }
    await connection.drop()
    release.yield()
    await #expect(throws: CancellationError.self) { try await late.value }
    #expect(closed.value == [1])
    #expect(await connection.current == nil)
  }
}
