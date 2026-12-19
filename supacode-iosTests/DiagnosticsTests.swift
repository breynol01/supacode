import ComposableArchitecture
import Foundation
import SupacodeRemoteKit
import Testing

@testable import SupacodeRemote

@MainActor
struct DiagnosticsTests {
  @Test func noMarkerIsACleanEnd() {
    #expect(DiagnosticsStore.previousSessionEnd(previousMarker: nil, currentFingerprint: "a") == .clean)
  }

  @Test func aMarkerFromThisInstallIsAnUncleanEnd() {
    let marker = DiagnosticsStore.SessionMarker(build: "1.0 (1) Debug", started: "t", fingerprint: "a")
    #expect(DiagnosticsStore.previousSessionEnd(previousMarker: marker, currentFingerprint: "a") == .unclean)
  }

  @Test func aMarkerFromAnotherInstallIsAReinstall() {
    let marker = DiagnosticsStore.SessionMarker(build: "1.0 (1) Debug", started: "t", fingerprint: "a")
    #expect(DiagnosticsStore.previousSessionEnd(previousMarker: marker, currentFingerprint: "b") == .reinstall)
  }

  @Test func aPlainTextMarkerFromAnOlderBuildIsAReinstall() throws {
    let legacy = DiagnosticsStore.SessionMarker.decode(Data("1.0 (1) Debug, started 2026-12-10T08:22:00Z".utf8))
    #expect(legacy.fingerprint == nil)
    #expect(DiagnosticsStore.previousSessionEnd(previousMarker: legacy, currentFingerprint: "a") == .reinstall)
    let marker = DiagnosticsStore.SessionMarker(build: "1.0 (1) Debug", started: "t", fingerprint: "a")
    #expect(DiagnosticsStore.SessionMarker.decode(try JSONEncoder().encode(marker)) == marker)
  }

  @Test func largeFilesSplitIntoAppendedChunksThatReassemble() throws {
    let data = Data((0..<100_000).map { UInt8($0 % 251) })
    let item = DiagnosticsShipper.Item(name: "crash-1.json", data: data, localURL: nil)
    let commands = DiagnosticsShipper.commands(
      for: item, device: "iPhone-ABC123", builder: RemoteCommandBuilder(cliPath: "supacode"))

    #expect(commands.count > 1)
    #expect(!commands[0].contains("'--append'"))
    #expect(commands.dropFirst().allSatisfy { $0.hasSuffix("'--append'") })
    let chunks = try commands.map { command in
      let afterData = try #require(command.range(of: "'--data' '")?.upperBound)
      let end = try #require(command[afterData...].firstIndex(of: "'"))
      return String(command[afterData..<end])
    }
    #expect(chunks.allSatisfy { $0.count <= DiagnosticsShipper.chunkSize })
    #expect(Data(base64Encoded: chunks.joined()) == data)
  }

  @Test func deliveredItemsAreReportedAndFailuresStayPending() async {
    let delivered = LockIsolated<[String]>([])
    let shipper = DiagnosticsShipper(
      items: {
        [
          .init(name: "crash-1.json", data: Data("a".utf8), localURL: nil),
          .init(name: "breadcrumbs.log", data: Data("b".utf8), localURL: nil),
        ]
      },
      delivered: { item in delivered.withValue { $0.append(item.name) } }
    )
    let count = await shipper.ship(device: "iPhone", commands: RemoteCommandBuilder(cliPath: "supacode")) { command in
      if command.contains("breadcrumbs.log") { throw RemoteConnectionError.commandFailed(exitCode: 1, message: "") }
    }
    #expect(count == 1)
    #expect(delivered.value == ["crash-1.json"])
  }

  @Test func diagnosticsShipOnceAfterTheFirstSuccessfulSnapshot() async {
    let uploads = LockIsolated<[String]>([])
    let store = TestStore(initialState: RemoteAppFeature.State()) {
      RemoteAppFeature()
    } withDependencies: {
      $0.remoteClient.snapshot = { _ in RemoteAppFeatureTests.snapshot() }
      $0.remoteClient.run = { command, _ in
        uploads.withValue { $0.append(command) }
        return ""
      }
      $0.diagnosticsShipper = DiagnosticsShipper(
        items: { [.init(name: "breadcrumbs.log", data: Data("log".utf8), localURL: nil)] },
        delivered: { _ in }
      )
    }
    store.state.$host.withLock { $0 = RemoteAppFeatureTests.host }
    store.exhaustivity = .off

    await store.send(.refresh)
    await store.receive(\.snapshotResponse.success)
    await store.receive(\.diagnosticsShipped)
    #expect(uploads.value.count == 1)
    #expect(uploads.value[0].contains("'remote' 'diagnostics' 'upload'"))

    await store.send(.refresh)
    await store.receive(\.snapshotResponse.success)
    #expect(uploads.value.count == 1)
  }

  @Test func aFailureStaysVisibleWhileRetrying() async {
    let store = TestStore(initialState: RemoteAppFeature.State()) {
      RemoteAppFeature()
    } withDependencies: {
      $0.remoteClient.snapshot = { _ in throw RemoteConnectionError.authenticationRejected }
    }
    store.state.$host.withLock { $0 = RemoteAppFeatureTests.host }
    store.exhaustivity = .off
    let message = RemoteConnectionError.authenticationRejected.localizedDescription

    await store.send(.refresh) { $0.connection = .connecting }
    await store.receive(\.snapshotResponse.failure) { $0.connection = .failed(message) }
    // The next poll keeps the reason on screen instead of a spinner.
    await store.send(.refresh)
    #expect(store.state.connection == .failed(message))
  }

  @Test func connectionCheckListsStepsInOrderAndBuildsAReport() async {
    let checks = [
      RemoteDoctorCheck(id: "settings", title: "Settings", status: .pass, detail: "dev@mac:22"),
      RemoteDoctorCheck(
        id: "ssh", title: "SSH login", status: .fail, detail: "The Mac refused this device's key.",
        hint: "Add the key."),
    ]
    let store = TestStore(initialState: RemoteSettingsFeature.State()) {
      RemoteSettingsFeature()
    } withDependencies: {
      $0.connectionDoctor = ConnectionDoctor { _ in
        AsyncStream { continuation in
          for check in checks { continuation.yield(check) }
          continuation.finish()
        }
      }
    }
    store.exhaustivity = .off

    await store.send(.runDoctorTapped) { $0.isDoctorRunning = true }
    await store.receive(\.doctorCheck)
    await store.receive(\.doctorCheck)
    await store.receive(\.doctorFinished) { $0.isDoctorRunning = false }
    #expect(store.state.doctorChecks == checks)
    #expect(store.state.doctorReport.contains("✗ SSH login: The Mac refused this device's key.\n    → Add the key."))
  }
}
