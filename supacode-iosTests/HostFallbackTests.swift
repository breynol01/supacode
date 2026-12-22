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
      try await connection.value(for: "mac", isLive: { _ in true }) { _ in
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
    let stales = LockIsolated<[Int?]>([])
    let next = LockIsolated(0)
    let connect: @Sendable () async throws -> Int = {
      try await connection.value(for: "mac", isLive: { _ in alive.value }) { stale in
        stales.withValue { $0.append(stale) }
        return next.withValue {
          $0 += 1
          return $0
        }
      }
    }
    #expect(try await connect() == 1)
    alive.setValue(false)
    // The dead client is handed to the dial to close.
    #expect(try await connect() == 2)
    alive.setValue(true)
    #expect(await connection.drop() == 2)
    #expect(await connection.current == nil)
    #expect(try await connect() == 3)
    #expect(stales.value == [nil, 1, nil])
  }
}
