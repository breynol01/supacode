import Dependencies
import Foundation
import SupacodeFeatures
import Testing

@testable import SupacodeRemote

/// Fork (remote hardening): between leaving the foreground and coming back,
/// nothing redials the Mac except a notification-button answer (#150).
struct BackgroundDialGateTests {
  private struct DialReached: Error {}

  /// A connection whose dialer records the attempt and throws `DialReached`, so nothing touches the network.
  private static func connection(counting dials: LockIsolated<Int>) -> RemoteConnection {
    RemoteConnection { _, _ in
      dials.withValue { $0 += 1 }
      throw DialReached()
    }
  }

  @Test func aSuspendedConnectionRefusesToDial() async {
    let dials = LockIsolated(0)
    let connection = Self.connection(counting: dials)
    connection.setDialsSuspended(true)
    await #expect(throws: RemoteConnectionError.dialsSuspended) {
      _ = try await connection.run("true", config: RemoteAppFeatureTests.host)
    }
    #expect(dials.value == 0)
    #expect(RemoteFailure(RemoteConnectionError.dialsSuspended) == .channelFailed)
  }

  @Test func anExemptCallDialsWhileSuspended() async {
    let dials = LockIsolated(0)
    let connection = Self.connection(counting: dials)
    connection.setDialsSuspended(true)
    await #expect(throws: DialReached.self) {
      _ = try await connection.run("true", config: RemoteAppFeatureTests.host, dialsWhileSuspended: true)
    }
    await #expect(throws: DialReached.self) {
      _ = try await connection.client(for: RemoteAppFeatureTests.host, dialsWhileSuspended: true)
    }
    #expect(dials.value == 2)
  }

  @Test func aResumedConnectionDialsAgain() async {
    let dials = LockIsolated(0)
    let connection = Self.connection(counting: dials)
    connection.setDialsSuspended(true)
    connection.setDialsSuspended(false)
    await #expect(throws: DialReached.self) {
      _ = try await connection.run("true", config: RemoteAppFeatureTests.host)
    }
    #expect(dials.value == 1)
  }

  @Test func aNotificationButtonAnswerUsesTheRunThatMayDialInTheBackground() async throws {
    let commands = LockIsolated<[String]>([])
    let output = try await withDependencies {
      $0.remoteClient.run = { _, _ in throw RemoteConnectionError.dialsSuspended }
      $0.remoteClient.runInBackground = { command, _ in
        commands.withValue { $0.append(command) }
        return "ok"
      }
    } operation: {
      try await PromptActionClient.liveValue.run("answer")
    }
    #expect(output == "ok")
    #expect(commands.value == ["answer"])
  }
}
