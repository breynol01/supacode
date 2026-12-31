@preconcurrency import Citadel
import Foundation
@preconcurrency import NIOCore
@preconcurrency import NIOSSH
import Observation
import SupacodeRemoteKit
import SwiftTerm

/// Bridges one SSH PTY channel to a SwiftTerm view, attached to the same zmx
/// session the Mac pane shows (`supacode remote attach --surface <id>`).
///
/// Citadel's PTY channel always starts a login shell, so the attach command is
/// typed into it. The shell's prompt and the echoed command line are hidden by
/// discarding output until a private OSC marker printed right before `exec`.
@MainActor
@Observable
final class TerminalSession {
  enum Phase: Equatable {
    case idle
    case connecting
    case attached
    case ended(String?)
  }

  private(set) var phase: Phase = .idle
  private(set) var title: String

  @ObservationIgnored weak var terminalView: TerminalView?
  @ObservationIgnored private var task: Task<Void, Never>?
  @ObservationIgnored private let pipe = TerminalPipe()
  @ObservationIgnored private var size = (cols: 80, rows: 24)

  let surfaceID: String
  let config: HostConfig

  init(config: HostConfig, surfaceID: String, title: String) {
    self.config = config
    self.surfaceID = surfaceID
    self.title = title
  }

  nonisolated deinit {}

  /// Private OSC (`ESC ] 9999;supacode-remote-attach BEL` is ignored by
  /// terminals) printed by the shell right before `exec`. Not typed literally
  /// in the command line, so its echo can't match.
  nonisolated static let marker: [UInt8] = Array("\u{1B}]9999;supacode-remote-attach\u{07}".utf8)

  nonisolated static func attachLine(_ config: HostConfig, surfaceID: String) -> String {
    // printf assembles the marker from octal escapes, so the echoed command
    // text never contains the raw marker bytes.
    "stty -echo; printf '\\033]9999;supacode-remote-attach\\007'; "
      + config.commands.attach(surfaceID: surfaceID) + "\n"
  }

  func start() {
    guard task == nil else { return }
    phase = .connecting
    let config = config
    let surfaceID = surfaceID
    let pipe = pipe
    let size = size
    task = Task.detached { [weak self] in
      var endMessage: String?
      do {
        // Started only by the page appearing, the scene turning active or the
        // Reconnect button, and that scene-phase callback can run before the
        // root's clears the suspension (#150).
        let client = try await RemoteConnection.shared.client(for: config, dialsWhileSuspended: true)
        let request = SSHChannelRequestEvent.PseudoTerminalRequest(
          wantReply: true,
          term: "xterm-256color",
          terminalCharacterWidth: size.cols,
          terminalRowHeight: size.rows,
          terminalPixelWidth: 0,
          terminalPixelHeight: 0,
          terminalModes: .init([:])
        )
        try await client.withPTY(request) { inbound, outbound in
          await pipe.attach(UncheckedWriter(writer: outbound))
          try await outbound.write(ByteBuffer(string: TerminalSession.attachLine(config, surfaceID: surfaceID)))
          var filter = MarkerFilter(marker: TerminalSession.marker)
          for try await chunk in inbound {
            let buffer: ByteBuffer
            switch chunk {
            case .stdout(let value), .stderr(let value): buffer = value
            }
            let passed = filter.pass(Array(buffer.readableBytesView))
            guard !passed.isEmpty else { continue }
            await self?.receive(passed[...])
          }
        }
      } catch is CancellationError {
        endMessage = nil
      } catch {
        endMessage = error.localizedDescription
      }
      await pipe.detach()
      await self?.finish(endMessage)
    }
  }

  func stop() {
    task?.cancel()
    task = nil
    let pipe = pipe
    Task { await pipe.close() }
  }

  func send(_ bytes: ArraySlice<UInt8>) {
    let pipe = pipe
    let data = Array(bytes)
    Task { await pipe.write(data) }
  }

  func resize(cols: Int, rows: Int) {
    guard cols > 0, rows > 0, (cols, rows) != size else { return }
    size = (cols, rows)
    let pipe = pipe
    Task { await pipe.resize(cols: cols, rows: rows) }
  }

  func updateTitle(_ title: String) {
    guard !title.isEmpty else { return }
    self.title = title
  }

  private func receive(_ bytes: ArraySlice<UInt8>) {
    if phase != .attached { phase = .attached }
    terminalView?.feed(byteArray: bytes)
  }

  private func finish(_ message: String?) {
    task = nil
    phase = .ended(message)
  }
}

/// `TTYStdinWriter` predates Sendable; it wraps a NIO `Channel`, which is.
struct UncheckedWriter: @unchecked Sendable {
  let writer: TTYStdinWriter
}

/// Serializes writes and resizes onto the PTY channel.
actor TerminalPipe {
  private var writer: UncheckedWriter?

  func attach(_ writer: UncheckedWriter) { self.writer = writer }
  func detach() { writer = nil }

  func write(_ bytes: [UInt8]) async {
    try? await writer?.writer.write(ByteBuffer(bytes: bytes))
  }

  func resize(cols: Int, rows: Int) async {
    try? await writer?.writer.changeSize(cols: cols, rows: rows, pixelWidth: 0, pixelHeight: 0)
  }

  /// Ctrl-D-free detach: closing the channel hangs up zmx's client, which
  /// leaves the session (and the Mac pane) running.
  func close() async {
    writer = nil
  }
}

/// Drops bytes until `marker` has been seen, then passes everything through.
/// Gives up after `limit` bytes so a missing marker can't blank the terminal.
struct MarkerFilter: Equatable, Sendable {
  let marker: [UInt8]
  var limit = 64 * 1024
  private(set) var isOpen = false
  private var buffer: [UInt8] = []

  init(marker: [UInt8]) {
    self.marker = marker
  }

  mutating func pass(_ bytes: [UInt8]) -> [UInt8] {
    if isOpen { return bytes }
    buffer += bytes
    if let range = Self.firstRange(of: marker, in: buffer) {
      isOpen = true
      let rest = Array(buffer[range.upperBound...])
      buffer = []
      return rest
    }
    if buffer.count > limit {
      isOpen = true
      defer { buffer = [] }
      return buffer
    }
    return []
  }

  static func firstRange(of needle: [UInt8], in haystack: [UInt8]) -> Range<Int>? {
    guard !needle.isEmpty, haystack.count >= needle.count else { return nil }
    for start in 0...(haystack.count - needle.count) where haystack[start] == needle[0] {
      if Array(haystack[start..<(start + needle.count)]) == needle {
        return start..<(start + needle.count)
      }
    }
    return nil
  }
}
