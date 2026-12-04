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
    #expect(!RemoteConnection.shouldTryNextHost(after: HostKeyMismatch(expectedFingerprint: "a", presentedFingerprint: "b")))
    #expect(!RemoteConnection.shouldTryNextHost(after: CancellationError()))
  }

  @Test func testConnectionNamesTheAddressThatAnswered() async {
    let store = TestStore(initialState: RemoteSettingsFeature.State()) {
      RemoteSettingsFeature()
    } withDependencies: {
      $0.remoteClient.snapshot = { _ in
        RemoteSnapshot(protocolVersion: RemoteProtocol.version, hostName: "Studio", generatedAt: Date(), repositories: [])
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
