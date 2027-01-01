import ConcurrencyExtras
import Darwin
import Foundation
import Testing

@testable import supacode

/// Fork (remote hardening): connection timing, abandon coalescing and the
/// busy-main-actor snapshot fallback (#100, #101).
@MainActor
@Suite(.serialized)
struct SocketReplyRegistryTests {
  private let start = ContinuousClock.now

  @Test func firstClaimWinsAndAReusedFDNeverMatchesAnOldTicket() {
    let ticket = SocketReplyRegistry.register(clientFD: 901, label: "remoteSnapshot", isQuery: true, now: start)
    #expect(SocketReplyRegistry.claim(ticket, as: .fallback, now: start))
    #expect(!SocketReplyRegistry.claim(ticket, as: .handler, now: start))
    _ = SocketReplyRegistry.finishReports(clientFD: 901, abandoned: false, now: start)

    // The fd comes back from the next accept: the late handler's old ticket loses.
    let next = SocketReplyRegistry.register(clientFD: 901, label: "remoteSnapshot", isQuery: true, now: start)
    #expect(!SocketReplyRegistry.claim(ticket, as: .handler, now: start))
    #expect(SocketReplyRegistry.claim(next, as: .handler, now: start))
    _ = SocketReplyRegistry.finishReports(clientFD: 901, abandoned: false, now: start)
  }

  @Test func quickQueriesReportNothingSlowOnesReportTheirWait() {
    let quick = SocketReplyRegistry.register(clientFD: 902, label: "remoteSnapshot", isQuery: true, now: start)
    _ = SocketReplyRegistry.claim(quick, as: .handler, now: start + .milliseconds(5))
    #expect(SocketReplyRegistry.finishReports(clientFD: 902, abandoned: false, now: start + .milliseconds(40)).isEmpty)

    let slow = SocketReplyRegistry.register(clientFD: 903, label: "remoteSnapshot", isQuery: true, now: start)
    _ = SocketReplyRegistry.claim(slow, as: .handler, now: start + .milliseconds(2_500))
    let reports = SocketReplyRegistry.finishReports(clientFD: 903, abandoned: false, now: start + .milliseconds(2_600))
    #expect(reports.map(\.event) == ["cli_query_slow"])
    #expect(reports.first?.properties["queue_wait_ms"] == "2500")
    #expect(reports.first?.properties["total_ms"] == "2600")
    #expect(reports.first?.properties["answered_by"] == "app")
  }

  @Test func longCommandsAreOnlySlowWhenTheyWaitedForTheMainActor() {
    let held = SocketReplyRegistry.register(clientFD: 904, label: "worktree", isQuery: false, now: start)
    _ = SocketReplyRegistry.claim(held, as: .handler, now: start + .milliseconds(10))
    // A completion ack held for 30 s is the command working, not the app stuck.
    #expect(SocketReplyRegistry.finishReports(clientFD: 904, abandoned: false, now: start + .seconds(30)).isEmpty)
  }

  @Test func abandonedRepliesCoalescePerResource() {
    var events: [SocketReplyRegistry.Report] = []
    for offset in 0..<30 {
      let clientFD = Int32(910 + offset)
      let ticket = SocketReplyRegistry.register(
        clientFD: clientFD, label: "testAbandonResource", isQuery: true, now: start)
      _ = SocketReplyRegistry.claim(ticket, as: .handler, now: start)
      events += SocketReplyRegistry.finishReports(
        clientFD: clientFD, abandoned: true, now: start + .milliseconds(offset))
    }
    #expect(events.map(\.event) == ["cli_query_abandoned"])

    let later = SocketReplyRegistry.register(clientFD: 950, label: "testAbandonResource", isQuery: true, now: start)
    _ = SocketReplyRegistry.claim(later, as: .handler, now: start)
    let after = SocketReplyRegistry.finishReports(
      clientFD: 950, abandoned: true, now: start + SocketReplyRegistry.abandonWindow + .seconds(1))
    #expect(after.first?.properties["suppressed_before"] == "29")
  }

  @Test func busyMainActorGetsTheFallbackAndTheLateHandlerIsSkipped() async throws {
    defer {
      SocketReplyRegistry.setFallback(for: "testBusyResource", nil)
      SocketReplyRegistry.setFallbackDelay(SocketReplyRegistry.defaultFallbackDelay)
    }
    SocketReplyRegistry.setFallbackDelay(.milliseconds(50))
    // A resource of its own, so suites running alongside never see the fallback.
    SocketReplyRegistry.setFallback(for: "testBusyResource") { Data(#"{"cached":true}"#.utf8) }
    let path = "/tmp/supacode-tests/\(UUID().uuidString)"
    let server = AgentHookSocketServer(socketPathOverride: path)
    defer { server.shutdown() }
    let handled = LockIsolated(0)
    server.onQuery = { _, _, clientFD in
      handled.withValue { $0 += 1 }
      AgentHookSocketServer.sendJSONResponse(clientFD: clientFD, payload: Data(#"{"fresh":true}"#.utf8))
    }

    let reply = LockIsolated<String?>(nil)
    let arrived = DispatchSemaphore(value: 0)
    // A plain queue, not a Task: with the main thread held and the whole suite
    // running, the cooperative pool can be too busy to start the client.
    DispatchQueue.global().async {
      reply.setValue(SocketTestClient.roundTrip(path: path, payload: #"{"query":"testBusyResource"}"#))
      arrived.signal()
    }
    // Stall the main actor until the reply lands: only the fallback can send it.
    #expect(Self.blockMainThread(until: arrived))
    #expect(reply.value?.contains(#""cached":true"#) == true)

    // The main actor runs the queued dispatch before this next query's, and
    // that dispatch must find its connection already answered.
    let second = await SocketTestClient.sendAndReceive(path: path, payload: #"{"query":"testBusyResource"}"#)
    #expect(second?.contains(#""fresh":true"#) == true)
    #expect(handled.value == 1)
  }

  private static func blockMainThread(until semaphore: DispatchSemaphore) -> Bool {
    semaphore.wait(timeout: .now() + 15) == .success
  }
}

/// A blocking CLI-style client, off the main actor.
nonisolated enum SocketTestClient {
  static func sendAndReceive(path: String, payload: String) async -> String? {
    await withCheckedContinuation { continuation in
      DispatchQueue.global().async {
        continuation.resume(returning: roundTrip(path: path, payload: payload))
      }
    }
  }

  static func roundTrip(path: String, payload: String) -> String? {
    let clientFD = socket(AF_UNIX, SOCK_STREAM, 0)
    guard clientFD >= 0 else { return nil }
    defer { close(clientFD) }
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = path.utf8CString
    guard pathBytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
    _ = withUnsafeMutablePointer(to: &addr.sun_path) { sunPath in
      pathBytes.withUnsafeBufferPointer { memcpy(sunPath, $0.baseAddress!, $0.count) }
    }
    let addrLen = socklen_t(MemoryLayout<sa_family_t>.size + pathBytes.count)
    let connected = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(clientFD, $0, addrLen) }
    }
    guard connected == 0 else { return nil }
    let bytes = Array(payload.utf8)
    _ = bytes.withUnsafeBufferPointer { write(clientFD, $0.baseAddress, $0.count) }
    Darwin.shutdown(clientFD, SHUT_WR)
    var data = Data()
    var chunk = [UInt8](repeating: 0, count: 4096)
    while true {
      let count = chunk.withUnsafeMutableBufferPointer { read(clientFD, $0.baseAddress, $0.count) }
      guard count > 0 else { break }
      data.append(contentsOf: chunk.prefix(count))
    }
    return String(data: data, encoding: .utf8)
  }
}
