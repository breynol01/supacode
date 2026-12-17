import ArgumentParser
import Darwin
import Foundation

/// Fork (remote companion): the native Claude view's back end.
///
/// Everything runs in this CLI process on the Mac, so the app's socket only
/// answers the small `remoteAttachInfo` query: transcripts never cross it, and
/// input goes through `zmx send`, which doesn't take the session's size
/// leadership (the Mac pane keeps its layout while the phone drives it).
extension RemoteCommand {
  struct Claude: ParsableCommand {
    static let configuration = CommandConfiguration(
      commandName: "claude",
      abstract: "Print the Claude Code session running in a tab, as JSON.",
      discussion: """
        Prints {sessionID, status, offset, lines, screen, plan, attachments}. `lines` are the \
        session transcript's renderable JSONL lines after --since (a byte offset \
        from the previous call); without it, the newest few hundred. `screen` \
        is the tab's visible screen text, for the live mode and choice prompts. \
        `plan` is the plan file's Markdown while a plan-approval prompt shows. \
        `attachments` are the files sent with `supacode remote send`.
        """
    )

    @Option(name: .long, help: "Surface (content) UUID of the tab.")
    var surface: String

    @Option(name: .long, help: "Byte offset returned by the previous call.")
    var since: Int?

    @OptionGroup var timeoutOption: TimeoutOption

    func validate() throws {
      guard UUID(uuidString: surface) != nil else { throw ValidationError("--surface must be a UUID.") }
      if let since, since < 0 { throw ValidationError("--since must not be negative.") }
    }

    func run() throws {
      var output: [String: Any] = [:]
      var transcript: URL?
      if let session = ClaudeSessionFinder.session(surfaceID: surface) {
        output["sessionID"] = session.sessionID
        output["status"] = session.status
        if let path = ClaudeSessionFinder.transcriptPath(sessionID: session.sessionID) {
          transcript = path
          let chunk = ClaudeTranscriptReader.read(path: path, since: since)
          output["offset"] = chunk.offset
          output["lines"] = chunk.lines
        }
      }
      if let attach = try? ZmxSession.fetch(surface: surface, timeout: timeoutOption.timeout) {
        let screen = attach.screen()
        output["screen"] = screen
        if let plan = ClaudePlanReader.plan(screen: screen, transcript: transcript) { output["plan"] = plan }
      }
      // Fork (remote send): files sent to this tab's chat, oldest first.
      if let surfaceID = UUID(uuidString: surface) {
        let attachments = RemoteOutbox().attachments(surfaceID: surfaceID)
        if !attachments.isEmpty { output["attachments"] = attachments }
      }
      let data = try JSONSerialization.data(withJSONObject: output, options: [.sortedKeys])
      FileHandle.standardOutput.write(data)
      FileHandle.standardOutput.write(Data("\n".utf8))
    }
  }

  struct Input: ParsableCommand {
    static let configuration = CommandConfiguration(
      commandName: "input",
      abstract: "Type a prompt or press a key in a tab, without resizing it.",
      discussion: """
        --text is pasted (bracketed) and submitted with Return. --key is one of: \
        \(ZmxSession.Key.allCases.map(\.rawValue).joined(separator: ", ")).
        """
    )

    @Option(name: .long, help: "Surface (content) UUID of the tab.")
    var surface: String

    @Option(name: .long, help: "Prompt text to submit.")
    var text: String?

    @Option(name: .long, help: "Named key to press.")
    var key: ZmxSession.Key?

    @OptionGroup var timeoutOption: TimeoutOption

    func validate() throws {
      guard UUID(uuidString: surface) != nil else { throw ValidationError("--surface must be a UUID.") }
      guard (text == nil) != (key == nil) else { throw ValidationError("Pass exactly one of --text or --key.") }
      if let text, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        throw ValidationError("--text must not be blank.")
      }
    }

    func run() throws {
      let session = try ZmxSession.fetch(surface: surface, timeout: timeoutOption.timeout)
      if let text {
        // Bracketed paste keeps newlines inside the prompt; Return goes on its
        // own write, or the TUI can take it as part of the paste.
        try session.send(Array("\u{1B}[200~\(text)\u{1B}[201~".utf8))
        usleep(150_000)
        try session.send([0x0D])
      } else if let key {
        try session.send(key.bytes)
      }
    }
  }
}

extension RemoteCommand {
  /// Fork (remote send): the tab a Claude Code session runs in. A `/side`
  /// panel is its own split pane, so the phone asks which tab to type
  /// `/done` into from the session ID the panel carries.
  struct ClaudeSurface: ParsableCommand {
    static let configuration = CommandConfiguration(
      commandName: "claude-surface",
      abstract: "Print the surface UUID of the tab running a Claude Code session.")

    @Option(name: .long, help: "Claude Code session ID.")
    var session: String

    func run() throws {
      guard let surface = ClaudeSessionFinder.surface(sessionID: session) else {
        throw ValidationError("No running Claude Code session \(session) in a Supacode tab.")
      }
      print(surface)
    }
  }
}

// MARK: - zmx.

nonisolated struct ZmxSession {
  let zmxPath: String
  let zmxDir: String
  let sessionName: String

  enum Key: String, CaseIterable, ExpressibleByArgument {
    case esc
    case shiftTab = "shift-tab"
    case ctrlC = "ctrl-c"
    case enter
    /// → : moves a multi-select question on to Submit.
    case right
    case one = "1"
    case two = "2"
    case three = "3"
    case four = "4"
    case five = "5"
    case six = "6"
    case seven = "7"
    case eight = "8"
    case nine = "9"

    var bytes: [UInt8] {
      switch self {
      case .esc: [0x1B]
      case .shiftTab: [0x1B, 0x5B, 0x5A]
      case .ctrlC: [0x03]
      case .enter: [0x0D]
      case .right: [0x1B, 0x5B, 0x43]
      default: Array(rawValue.utf8)
      }
    }
  }

  static func fetch(surface: String, timeout: Int) throws -> ZmxSession {
    let data = try QueryDispatcher.rawQuery(
      resource: RemoteCommand.Query.attachInfo,
      params: [RemoteCommand.Param.surfaceID: surface],
      timeoutSeconds: timeout
    )
    guard let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let zmxPath = info["zmxPath"] as? String,
      let zmxDir = info["zmxDir"] as? String,
      let sessionName = info["sessionName"] as? String
    else {
      throw SocketClient.Error.responseError("Malformed attach info from Supacode.")
    }
    return ZmxSession(zmxPath: zmxPath, zmxDir: zmxDir, sessionName: sessionName)
  }

  /// The visible screen, trailing blank lines dropped.
  func screen() -> [String] {
    guard let data = try? run(["history", "--screen", sessionName], input: nil) else { return [] }
    var lines = (String(bytes: data, encoding: .utf8) ?? "").components(separatedBy: "\n")
    while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
    return Array(lines.suffix(60))
  }

  func send(_ bytes: [UInt8]) throws {
    _ = try run(["send", sessionName], input: Data(bytes))
  }

  private func run(_ arguments: [String], input: Data?) throws -> Data {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: zmxPath)
    process.arguments = arguments
    var environment = ProcessInfo.processInfo.environment
    environment["ZMX_DIR"] = zmxDir
    environment.removeValue(forKey: "SUPACODE_SOCKET_PATH")
    process.environment = environment
    let stdout = Pipe()
    process.standardOutput = stdout
    process.standardError = FileHandle.nullDevice
    let stdin = Pipe()
    process.standardInput = stdin
    try process.run()
    if let input { stdin.fileHandleForWriting.write(input) }
    try stdin.fileHandleForWriting.close()
    let data = stdout.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      throw SocketClient.Error.responseError("zmx \(arguments.first ?? "") failed (\(process.terminationStatus)).")
    }
    return data
  }
}

// MARK: - Claude sessions.

/// Finds the Claude Code process running in a surface. Claude writes
/// `~/.claude/sessions/<pid>.json`; the process inherits the surface's
/// `SUPACODE_SURFACE_ID`, so its environment ties the two together.
nonisolated enum ClaudeSessionFinder {
  struct Session {
    var sessionID: String
    var status: String?
    var startedAt: Double
  }

  static var claudeDirectory: URL {
    if let configured = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], !configured.isEmpty {
      return URL(fileURLWithPath: configured)
    }
    return FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude")
  }

  static func session(surfaceID: String) -> Session? {
    let directory = claudeDirectory.appending(path: "sessions")
    guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    else { return nil }
    var best: Session?
    for file in files where file.pathExtension == "json" {
      guard let data = try? Data(contentsOf: file),
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let pid = (json["pid"] as? NSNumber)?.int32Value,
        let sessionID = json["sessionId"] as? String,
        kill(pid, 0) == 0,
        let surface = environment(pid: pid)["SUPACODE_SURFACE_ID"],
        surface.caseInsensitiveCompare(surfaceID) == .orderedSame
      else { continue }
      let started = (json["startedAt"] as? NSNumber)?.doubleValue ?? 0
      if best == nil || started > best!.startedAt {
        best = Session(sessionID: sessionID, status: json["status"] as? String, startedAt: started)
      }
    }
    return best
  }

  /// The `SUPACODE_SURFACE_ID` of the live process running `sessionID`.
  static func surface(sessionID: String) -> String? {
    let directory = claudeDirectory.appending(path: "sessions")
    guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    else { return nil }
    for file in files where file.pathExtension == "json" {
      guard let data = try? Data(contentsOf: file),
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        json["sessionId"] as? String == sessionID,
        let pid = (json["pid"] as? NSNumber)?.int32Value,
        kill(pid, 0) == 0,
        let surface = environment(pid: pid)["SUPACODE_SURFACE_ID"]
      else { continue }
      return surface
    }
    return nil
  }

  /// Claude encodes the project folder lossily, so find the file by session ID.
  static func transcriptPath(sessionID: String) -> URL? {
    let projects = claudeDirectory.appending(path: "projects")
    guard let folders = try? FileManager.default.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)
    else { return nil }
    for folder in folders {
      let candidate = folder.appending(path: "\(sessionID).jsonl")
      if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
    }
    return nil
  }

  /// A process's environment, from `KERN_PROCARGS2` (same user only).
  static func environment(pid: Int32) -> [String: String] {
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [:] }
    var buffer = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return [:] }
    let argc = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
    var index = MemoryLayout<Int32>.size
    // Executable path, then its NUL padding.
    while index < size, buffer[index] != 0 { index += 1 }
    while index < size, buffer[index] == 0 { index += 1 }
    var skipped: Int32 = 0
    while index < size, skipped < argc {
      while index < size, buffer[index] != 0 { index += 1 }
      index += 1
      skipped += 1
    }
    var environment: [String: String] = [:]
    while index < size {
      let start = index
      while index < size, buffer[index] != 0 { index += 1 }
      guard index > start else { break }
      let entry = String(bytes: buffer[start..<index], encoding: .utf8) ?? ""
      if let equals = entry.firstIndex(of: "=") {
        environment[String(entry[..<equals])] = String(entry[entry.index(after: equals)...])
      }
      index += 1
    }
    return environment
  }
}

// MARK: - Plan.

/// The plan behind a plan-approval prompt. `ExitPlanMode` reads the plan from
/// its file, so the transcript's tool call has no text: read the file.
nonisolated enum ClaudePlanReader {
  static let maxPlanBytes = 256 * 1024
  /// How far back to look for the session's plan path in the transcript.
  static let transcriptScanBytes = 8 * 1024 * 1024

  static func plan(screen: [String], transcript: URL?) -> String? {
    guard let footer = screen.suffix(8).last(where: Self.isPlanFooter) else { return nil }
    let candidates = [pathFromFooter(footer), transcript.flatMap(pathFromTranscript)].compactMap { $0 }
    for path in candidates {
      guard let handle = FileHandle(forReadingAtPath: path) else { continue }
      defer { try? handle.close() }
      guard let data = try? handle.read(upToCount: maxPlanBytes), let text = String(bytes: data, encoding: .utf8) else {
        continue
      }
      return text
    }
    return nil
  }

  /// `ctrl+g to edit in Nvim · ~/.claude/plans/name.md`
  static func isPlanFooter(_ line: String) -> Bool {
    let lower = line.lowercased()
    return lower.contains("ctrl+g to edit") || lower.contains("ctrl-g to edit")
  }

  static func pathFromFooter(_ line: String) -> String? {
    guard let separator = line.range(of: "·", options: .backwards) else { return nil }
    let path = line[separator.upperBound...].trimmingCharacters(in: .whitespaces)
    // A narrow terminal truncates the path; only a whole one is usable.
    guard path.hasSuffix(".md"), !path.contains("…") else { return nil }
    return (path as NSString).expandingTildeInPath
  }

  /// The newest `"planFilePath":"…"` in the transcript's tail.
  static func pathFromTranscript(_ url: URL) -> String? {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    guard let length = try? handle.seekToEnd() else { return nil }
    let start = length > UInt64(transcriptScanBytes) ? length - UInt64(transcriptScanBytes) : 0
    try? handle.seek(toOffset: start)
    guard var data = try? handle.readToEnd() else { return nil }
    // A tail read can start mid-character: begin at the first whole line.
    if start > 0, let newline = data.firstIndex(of: 0x0A) { data = data[data.index(after: newline)...] }
    guard let text = String(bytes: data, encoding: .utf8) else { return nil }
    let key = "\"planFilePath\":\""
    guard let keyRange = text.range(of: key, options: .backwards),
      let close = text[keyRange.upperBound...].firstIndex(of: "\"")
    else { return nil }
    let path = String(text[keyRange.upperBound..<close]).replacingOccurrences(of: "\\/", with: "/")
    return path.isEmpty ? nil : path
  }
}

// MARK: - Transcript.

/// Reads a session transcript from a byte offset and keeps what the phone renders.
nonisolated enum ClaudeTranscriptReader {
  /// Transcripts are mostly API request records, so the first read scans a
  /// generous tail and keeps only the newest renderable lines.
  static let initialTail = 32 * 1024 * 1024
  static let initialLineLimit = 300
  static let maxChunk = 32 * 1024 * 1024
  static let maxToolResult = 2000
  static let maxDiffLines = 400
  static let maxDiffLineLength = 500

  struct Chunk {
    var offset: Int
    var lines: [[String: Any]]
  }

  static func read(path: URL, since: Int?) -> Chunk {
    guard let handle = try? FileHandle(forReadingFrom: path) else { return Chunk(offset: since ?? 0, lines: []) }
    defer { try? handle.close() }
    let size = Int((try? handle.seekToEnd()) ?? 0)
    var start = since ?? max(0, size - initialTail)
    // Transcripts only grow, and a new session is a new file (the phone resets
    // on a session ID change), so an offset past the end just means "nothing new".
    if start > size { start = size }
    let length = min(size - start, maxChunk)
    guard length > 0 else { return Chunk(offset: start, lines: []) }
    try? handle.seek(toOffset: UInt64(start))
    let data = (try? handle.read(upToCount: length)) ?? Data()
    var bytes = [UInt8](data)
    var offset = start
    // A tail read starts mid-line: skip to the first full line.
    if since == nil, start > 0, let newline = bytes.firstIndex(of: 0x0A) {
      bytes.removeSubrange(...newline)
      offset += newline + 1
    }
    // Stop at the last complete line; a partial one is read next time.
    guard let lastNewline = bytes.lastIndex(of: 0x0A) else { return Chunk(offset: offset, lines: []) }
    let complete = bytes[...lastNewline]
    var lines: [[String: Any]] = []
    for raw in complete.split(separator: 0x0A) {
      guard let object = try? JSONSerialization.jsonObject(with: Data(raw)) as? [String: Any],
        let kept = filter(object)
      else { continue }
      lines.append(kept)
    }
    if since == nil, lines.count > initialLineLimit { lines = Array(lines.suffix(initialLineLimit)) }
    return Chunk(offset: offset + complete.count, lines: lines)
  }

  /// The renderable subset of one line, or nil to drop it.
  static func filter(_ line: [String: Any]) -> [String: Any]? {
    guard let type = line["type"] as? String else { return nil }
    switch type {
    case "permission-mode":
      return ["type": type, "permissionMode": line["permissionMode"] ?? NSNull()]
    case "ai-title":
      return ["type": type, "aiTitle": line["aiTitle"] ?? NSNull()]
    case "system":
      guard line["subtype"] as? String == "compact_boundary" else { return nil }
      return ["type": type, "subtype": "compact_boundary", "uuid": line["uuid"] ?? NSNull()]
    case "user", "assistant":
      if line["isSidechain"] as? Bool == true || line["isMeta"] as? Bool == true { return nil }
      if line["isCompactSummary"] as? Bool == true { return nil }
      guard var message = line["message"] as? [String: Any] else { return nil }
      if let blocks = message["content"] as? [[String: Any]] {
        let kept = blocks.compactMap(filterBlock)
        guard !kept.isEmpty else { return nil }
        message["content"] = kept
      }
      var out: [String: Any] = ["type": type, "message": slim(message)]
      for key in ["uuid", "timestamp"] { if let value = line[key] { out[key] = value } }
      if let result = compactResult(line["toolUseResult"]) { out["toolUseResult"] = result }
      return out
    default:
      return nil
    }
  }

  /// An Edit/Write result's patch, capped: the rest of `toolUseResult` (whole
  /// file contents, stdout the `tool_result` block already has) stays behind.
  static func compactResult(_ value: Any?) -> [String: Any]? {
    guard let result = value as? [String: Any], let patch = result["structuredPatch"] as? [[String: Any]],
      !patch.isEmpty
    else { return nil }
    var hunks: [[String: Any]] = []
    var budget = maxDiffLines
    for hunk in patch {
      guard budget > 0, let lines = hunk["lines"] as? [String] else { continue }
      var out: [String: Any] = [
        "lines": lines.prefix(budget).map { line in
          line.count > maxDiffLineLength ? String(line.prefix(maxDiffLineLength)) + "…" : line
        }
      ]
      for key in ["oldStart", "newStart"] { if let number = hunk[key] as? NSNumber { out[key] = number } }
      budget -= min(budget, lines.count)
      hunks.append(out)
    }
    guard !hunks.isEmpty else { return nil }
    var out: [String: Any] = ["structuredPatch": hunks]
    let total = patch.reduce(0) { $0 + (($1["lines"] as? [String])?.count ?? 0) }
    if total > maxDiffLines { out["truncated"] = true }
    return out
  }

  private static func slim(_ message: [String: Any]) -> [String: Any] {
    var out: [String: Any] = [:]
    for key in ["id", "role", "model", "content"] { if let value = message[key] { out[key] = value } }
    return out
  }

  private static func filterBlock(_ block: [String: Any]) -> [String: Any]? {
    switch block["type"] as? String {
    case "text":
      return ["type": "text", "text": block["text"] ?? ""]
    case "tool_use":
      return ["type": "tool_use", "id": block["id"] ?? "", "name": block["name"] ?? "", "input": block["input"] ?? [:]]
    case "tool_result":
      var out: [String: Any] = ["type": "tool_result", "tool_use_id": block["tool_use_id"] ?? ""]
      if block["is_error"] as? Bool == true { out["is_error"] = true }
      out["content"] = truncate(resultText(block["content"]))
      return out
    default:
      // Thinking, images and anything new: the phone doesn't show them.
      return nil
    }
  }

  private static func resultText(_ content: Any?) -> String {
    if let text = content as? String { return text }
    if let blocks = content as? [[String: Any]] {
      return blocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
    }
    return ""
  }

  private static func truncate(_ text: String) -> String {
    text.count > maxToolResult ? String(text.prefix(maxToolResult)) + "…" : text
  }
}
