import Dependencies
import Foundation
import Testing

@testable import SupacodeRemote

/// Fork (harness fixes): an abandoned chat stream closes its channel, and a
/// refused channel open redials once (#177).
struct RemoteStreamTests {
  private struct Harness: Sendable {
    let dials = LockIsolated(0)
    let closes = LockIsolated(0)

    /// A connection whose every dial succeeds with a stub running `exec`, which also gets the dial's number.
    func connection(
      exec: @escaping @Sendable (Int, String, @Sendable (RemoteConnection.ExecEvent) -> Void) async throws -> Void
    ) -> RemoteConnection {
      RemoteConnection { [dials, closes] _, _ in
        let number = dials.withValue {
          $0 += 1
          return $0
        }
        let stub = RemoteConnection.Connected.Stub(
          close: { closes.withValue { $0 += 1 } },
          exec: { command, receive in try await exec(number, command, receive) }
        )
        return RemoteConnection.Connected(stub: stub, host: "mac.local")
      }
    }
  }

  private static let host = RemoteAppFeatureTests.host

  private static func collect(_ stream: AsyncThrowingStream<String, any Error>) async throws -> [String] {
    var lines: [String] = []
    for try await line in stream { lines.append(line) }
    return lines
  }

  @Test func cancellingTheConsumerClosesTheChannel() async {
    let (channelClosed, reportClosed) = AsyncStream.makeStream(of: Void.self)
    let (received, reportLine) = AsyncStream.makeStream(of: String.self)
    let connection = Harness().connection { _, _, receive in
      receive(.stdout(Data("first\n".utf8)))
      // The follower stays quiet; as with `withExec`, only cancellation ends the read.
      let (quiet, keepQuiet) = AsyncStream.makeStream(of: Void.self)
      for await _ in quiet {}
      keepQuiet.finish()
      receive(.inboundEnded)
      reportClosed.yield()
    }
    let consumer = Task {
      for try await line in connection.lines("follow", config: Self.host) { reportLine.yield(line) }
    }
    for await line in received {
      #expect(line == "first")
      break
    }
    consumer.cancel()
    var closed = false
    for await _ in channelClosed {
      closed = true
      break
    }
    #expect(closed)
  }

  @Test func stdoutIsSplitOnNewlinesAndStderrIsIgnored() async throws {
    let connection = Harness().connection { _, _, receive in
      receive(.stdout(Data("one\ntw".utf8)))
      receive(.stderr(Data("noise\n".utf8)))
      receive(.stdout(Data("o\nthree\npartial".utf8)))
      receive(.inboundEnded)
    }
    let lines = try await Self.collect(connection.lines("follow", config: Self.host))
    #expect(lines == ["one", "two", "three"])
  }

  @Test func aNonZeroExitThrows() async {
    let connection = Harness().connection { _, _, receive in
      receive(.stdout(Data("one\n".utf8)))
      receive(.stderr(Data("Error: unknown option --follow\n".utf8)))
      receive(.exit(64))
      receive(.inboundEnded)
    }
    await #expect(throws: RemoteConnectionError.commandFailed(exitCode: 64, message: "unknown option --follow")) {
      _ = try await Self.collect(connection.lines("follow", config: Self.host))
    }
  }

  @Test func aChannelSshdClosedFirstEndsTheStreamNormally() async throws {
    let connection = Harness().connection { _, _, receive in
      receive(.stdout(Data("one\n".utf8)))
      receive(.inboundEnded)
      throw RemoteConnection.channelAlreadyClosed
    }
    #expect(try await Self.collect(connection.lines("follow", config: Self.host)) == ["one"])
  }

  @Test func aChannelThatBrokeBeforeInboundEndedFailsTheStream() async {
    let connection = Harness().connection { _, _, _ in throw RemoteConnection.channelAlreadyClosed }
    await #expect(throws: (any Error).self) {
      _ = try await Self.collect(connection.lines("follow", config: Self.host))
    }
  }

  /// Several commands refused on the same connection drop it once; the next
  /// command dials, and nothing closes the connection it dialed.
  @Test func oneRejectedOpenCausesExactlyOneRedial() async throws {
    let harness = Harness()
    let (entered, reportEntered) = AsyncStream.makeStream(of: Void.self)
    let gates = LockIsolated<[AsyncStream<Void>.Continuation]>([])
    let connection = harness.connection { number, _, receive in
      guard number == 1 else {
        receive(.stdout(Data("ok".utf8)))
        receive(.inboundEnded)
        return
      }
      let (gate, open) = AsyncStream.makeStream(of: Void.self)
      gates.withValue { $0.append(open) }
      reportEntered.yield()
      // Ignores cancellation, so every command is refused on the first connection.
      await Task { for await _ in gate {} }.value
      throw RemoteConnectionError.channelOpenRejected(reason: "Reason: 2 open failed")
    }
    await withTaskGroup(of: Bool.self) { group in
      for _ in 0..<3 {
        group.addTask {
          do {
            _ = try await connection.run("true", config: Self.host)
            return false
          } catch {
            return error as? RemoteConnectionError == .channelOpenRejected(reason: "Reason: 2 open failed")
          }
        }
      }
      var waiting = 3
      for await _ in entered {
        waiting -= 1
        if waiting == 0 { break }
      }
      gates.withValue { $0.forEach { $0.finish() } }
      for await refused in group { #expect(refused) }
    }
    #expect(harness.dials.value == 1)
    #expect(harness.closes.value == 1)
    #expect(try await connection.run("true", config: Self.host) == Data("ok".utf8))
    #expect(harness.dials.value == 2)
    #expect(harness.closes.value == 1)
    #expect(RemoteFailure(RemoteConnectionError.channelOpenRejected(reason: "")) == .channelFailed)
  }

  @Test func aRejectedStreamOpenRedialsToo() async throws {
    let harness = Harness()
    let connection = harness.connection { number, _, receive in
      guard number == 1 else {
        receive(.stdout(Data("line\n".utf8)))
        receive(.inboundEnded)
        return
      }
      throw RemoteConnectionError.channelOpenRejected(reason: "Reason: 2 open failed")
    }
    await #expect(throws: RemoteConnectionError.self) {
      _ = try await Self.collect(connection.lines("follow", config: Self.host))
    }
    #expect(harness.closes.value == 1)
    #expect(try await Self.collect(connection.lines("follow", config: Self.host)) == ["line"])
    #expect(harness.dials.value == 2)
  }

  @Test func anyOtherChannelFailureKeepsTheConnection() async throws {
    let harness = Harness()
    let failing = LockIsolated(true)
    let connection = harness.connection { _, _, receive in
      if failing.value { throw RemoteConnection.channelAlreadyClosed }
      receive(.inboundEnded)
    }
    await #expect(throws: (any Error).self) {
      _ = try await connection.run("true", config: Self.host)
    }
    failing.setValue(false)
    _ = try await connection.run("true", config: Self.host)
    #expect(harness.dials.value == 1)
    #expect(harness.closes.value == 0)
  }
}
