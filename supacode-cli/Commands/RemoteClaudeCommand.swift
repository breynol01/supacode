import ArgumentParser
import Darwin
import Foundation
import SupacodeRemoteKit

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
        `attachments` are the files sent with `supacode remote send`. With \
        --follow the command keeps running and prints another JSON line each \
        time the transcript, screen, status or attachments change (`screen` \
        and `attachments` only when they did), and a blank line as a heartbeat.
        """
    )

    @Option(name: .long, help: "Surface (content) UUID of the tab.")
    var surface: String

    @Option(name: .long, help: "Byte offset returned by the previous call.")
    var since: Int?

    @Flag(name: .long, help: "Keep running and print a JSON line on every change.")
    var follow = false

    // Hidden: the follow tests shorten these; the phone never passes them.
    @Option(name: .long, help: .hidden)
    var heartbeat: Double = ClaudeFollower.heartbeatInterval

    @Option(name: .long, help: .hidden)
    var lifetime: Double = ClaudeFollower.maxLifetime

    @OptionGroup var timeoutOption: TimeoutOption

    func validate() throws {
      guard UUID(uuidString: surface) != nil else { throw ValidationError("--surface must be a UUID.") }
      if let since, since < 0 { throw ValidationError("--since must not be negative.") }
    }

    func run() throws {
      // A one-shot read gets one budget for the whole run (#113); the stream
      // only bounds each zmx call, so it can outlive `--timeout`.
      let timeout = timeoutOption.timeout
      let budget = CommandStepBudget(
        command: "remote claude",
        deadline: follow || timeout <= 0 ? nil : Date().addingTimeInterval(Double(timeout))
      )
      budget.startWatchdog()
      var follower = ClaudeFollower(
        surface: surface,
        timeout: timeout,
        offset: since,
        heartbeatInterval: heartbeat,
        maxLifetime: lifetime,
        budget: budget
      )
      follower.refresh()
      try budget.check()
      let first = follower.frame() ?? [:]
      try budget.check()
      budget.finish()
      try follower.write(first)
      guard follow else { return }
      try follower.run()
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
        try session.send(Array("\u{1B}[200~\(text)\u{1B}[201~".utf8), timeout: timeoutOption.timeout)
        usleep(150_000)
        try session.send([0x0D], timeout: timeoutOption.timeout)
      } else if let key {
        try session.send(key.bytes, timeout: timeoutOption.timeout)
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

// MARK: - Follow.

/// Builds `remote claude` frames: the first is the whole session, later ones
/// only what changed since the last frame written.
nonisolated struct ClaudeFollower {
  /// How often the transcript is checked (one `fstat`), and the screen too
  /// while either keeps changing.
  static let interval: TimeInterval = 0.25
  /// How often the screen is read (a `zmx` run) once nothing has changed for
  /// `idleAfter`. A new transcript line ends the idle spell at once.
  static let idleScreenInterval: TimeInterval = 1
  static let idleAfter: TimeInterval = 5
  /// How often the session, attachments and a lost zmx session are looked up.
  static let refreshInterval: TimeInterval = 1.5
  /// A blank line this often makes a closed channel surface as a failed write.
  static let heartbeatInterval: TimeInterval = 10
  /// A follower whose channel never closes must not outlive the phone for
  /// long: it exits cleanly and the phone starts a new one.
  static let maxLifetime: TimeInterval = 300

  let surface: String
  let timeout: Int
  var offset: Int?
  let heartbeatInterval: TimeInterval
  let maxLifetime: TimeInterval
  let budget: CommandStepBudget

  private var session: ClaudeSessionFinder.Session?
  private var lastSessionID: String?
  private var transcript: URL?
  private var zmx: ZmxSession?
  private var screen: [String]?
  private var attachments: [[String: Any]] = []
  private var written: Written?

  private struct Written {
    var sessionID: String?
    var status: String?
    var screen: [String]
    var attachmentCount: Int
  }

  init(
    surface: String, timeout: Int, offset: Int?, heartbeatInterval: TimeInterval, maxLifetime: TimeInterval,
    budget: CommandStepBudget
  ) {
    self.budget = budget
    self.surface = surface
    self.timeout = timeout
    self.offset = offset
    self.heartbeatInterval = heartbeatInterval
    self.maxLifetime = maxLifetime
  }

  /// Looks up what's too costly to check on every tick.
  mutating func refresh() {
    let surface = surface
    let timeout = timeout
    let found = budget.step("session lookup") { ClaudeSessionFinder.session(surfaceID: surface) }
    if let found {
      if found.sessionID != lastSessionID {
        // A new transcript (`/clear`, a restart): read it from its tail. The
        // caller's --since only applies to the session it started with.
        if lastSessionID != nil { offset = nil }
        lastSessionID = found.sessionID
        transcript = nil
      }
      if transcript == nil {
        transcript = budget.step("session lookup") { ClaudeSessionFinder.transcriptPath(sessionID: found.sessionID) }
      }
    } else {
      transcript = nil
    }
    session = found
    if zmx == nil {
      zmx = budget.step("app query") { try? ZmxSession.fetch(surface: surface, timeout: timeout) }
    }
    // Fork (remote send): files sent to this tab's chat, oldest first.
    if let surfaceID = UUID(uuidString: surface) {
      attachments = budget.step("attachments") { RemoteOutbox().attachments(surfaceID: surfaceID) }
    }
  }

  /// The next frame, or nil when nothing changed since the last one.
  mutating func frame(readingScreen: Bool = true) -> [String: Any]? {
    var output: [String: Any] = [:]
    var changed = written == nil
    if let session {
      output["sessionID"] = session.sessionID
      output["status"] = session.status
      if let transcript {
        let since = offset
        let chunk = budget.step("transcript read") { ClaudeTranscriptReader.read(path: transcript, since: since) }
        offset = chunk.offset
        output["offset"] = chunk.offset
        output["lines"] = chunk.lines
        if !chunk.lines.isEmpty { changed = true }
      }
    }
    if session?.sessionID != written?.sessionID || session?.status != written?.status { changed = true }
    if readingScreen || changed {
      if let zmx {
        let deadline = budget.deadline ?? ZmxSession.deadline(timeout: timeout)
        screen = budget.step("zmx screen") { zmx.screen(deadline: deadline) }
      } else {
        screen = nil
      }
      // An empty screen can be a closed tab or a zmx session that moved.
      if screen?.isEmpty == true { zmx = nil }
    }
    if written == nil ? screen != nil : (screen ?? []) != written?.screen {
      let lines = screen ?? []
      let transcript = transcript
      output["screen"] = lines
      if let plan = budget.step("plan read", { ClaudePlanReader.plan(screen: lines, transcript: transcript) }) {
        output["plan"] = plan
      }
      changed = true
    }
    if written == nil ? !attachments.isEmpty : attachments.count != written?.attachmentCount {
      output["attachments"] = attachments
      changed = true
    }
    guard changed else { return nil }
    written = Written(
      sessionID: session?.sessionID,
      status: session?.status,
      screen: screen ?? [],
      attachmentCount: attachments.count
    )
    return output
  }

  func write(_ frame: [String: Any]) throws {
    var data = try JSONSerialization.data(withJSONObject: frame, options: [.sortedKeys])
    data.append(0x0A)
    try Self.write(data)
  }

  /// Runs until the reader goes away or `maxLifetime` passes.
  mutating func run() throws {
    // A closed channel must end the loop as a failed write, not kill it mid-frame.
    signal(SIGPIPE, SIG_IGN)
    let started = Date()
    var lastChange = started
    var lastWrite = started
    var lastRefresh = started
    var lastScreen = started
    while Date().timeIntervalSince(started) < maxLifetime {
      usleep(useconds_t(Self.interval * 1_000_000))
      let now = Date()
      if now.timeIntervalSince(lastRefresh) >= Self.refreshInterval {
        refresh()
        lastRefresh = now
      }
      let readingScreen =
        now.timeIntervalSince(lastChange) < Self.idleAfter
        || now.timeIntervalSince(lastScreen) >= Self.idleScreenInterval
      if readingScreen { lastScreen = now }
      do {
        if let frame = frame(readingScreen: readingScreen) {
          try write(frame)
          lastChange = now
          lastWrite = now
        } else if now.timeIntervalSince(lastWrite) >= heartbeatInterval {
          try Self.write(Data([0x0A]))
          lastWrite = now
        }
      } catch is ReaderGone {
        return
      }
    }
  }

  private struct ReaderGone: Error {}

  private static func write(_ data: Data) throws {
    var remaining = data[...]
    while !remaining.isEmpty {
      let count = remaining.withUnsafeBytes { Darwin.write(STDOUT_FILENO, $0.baseAddress, $0.count) }
      if count < 0 {
        if errno == EINTR { continue }
        throw ReaderGone()
      }
      remaining = remaining.dropFirst(count)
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
    /// ↑ : leaves a question's "Type something" field.
    case up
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
      case .up: [0x1B, 0x5B, 0x41]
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
  func screen(deadline: Date?) -> [String] {
    guard let data = try? run(["history", "--screen", sessionName], input: nil, deadline: deadline) else { return [] }
    var lines = (String(bytes: data, encoding: .utf8) ?? "").components(separatedBy: "\n")
    while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
    return Array(lines.suffix(60))
  }

  func send(_ bytes: [UInt8], timeout: Int) throws {
    _ = try run(["send", sessionName], input: Data(bytes), deadline: Self.deadline(timeout: timeout))
  }

  /// `--timeout` from now; nil (no bound) for 0.
  static func deadline(timeout: Int) -> Date? {
    timeout > 0 ? Date().addingTimeInterval(Double(timeout)) : nil
  }

  /// How long a zmx child gets to exit after SIGTERM before SIGKILL.
  static let terminationGrace: TimeInterval = 0.5

  /// Runs zmx and returns its output. Past `deadline` the child is terminated
  /// and `CommandStepTimeout` thrown: a wedged session must not hold the CLI (#113).
  private func run(_ arguments: [String], input: Data?, deadline: Date?) throws -> Data {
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
    let exited = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in exited.signal() }
    try process.run()
    if let input { stdin.fileHandleForWriting.write(input) }
    try stdin.fileHandleForWriting.close()
    guard let deadline else {
      let data = stdout.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      return try Self.checked(process, arguments: arguments, data: data)
    }
    // Poll the pipe on this thread, so the read itself honors the deadline.
    let descriptor = stdout.fileHandleForReading.fileDescriptor
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 65_536)
    var reachedEnd = false
    while !reachedEnd {
      let remaining = deadline.timeIntervalSinceNow
      guard remaining > 0 else { break }
      var poller = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
      let ready = poll(&poller, 1, Int32(min(remaining * 1000, 60_000).rounded(.up)))
      if ready < 0, errno != EINTR { break }
      guard ready > 0 else { continue }
      let count = buffer.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
      if count > 0 {
        data.append(contentsOf: buffer.prefix(count))
      } else if count == 0 || errno != EINTR {
        reachedEnd = true
      }
    }
    if exited.wait(timeout: .now() + max(0, deadline.timeIntervalSinceNow)) == .timedOut {
      process.terminate()
      if exited.wait(timeout: .now() + Self.terminationGrace) == .timedOut {
        kill(process.processIdentifier, SIGKILL)
      }
      process.waitUntilExit()
      throw CommandStepTimeout(step: "zmx \(arguments.first ?? "")")
    }
    process.waitUntilExit()
    return try Self.checked(process, arguments: arguments, data: data)
  }

  private static func checked(_ process: Process, arguments: [String], data: Data) throws -> Data {
    guard process.terminationStatus == 0 else {
      throw SocketClient.Error.responseError("zmx \(arguments.first ?? "") failed (\(process.terminationStatus)).")
    }
    return data
  }
}

// MARK: - Step budget.

/// A CLI step that ran past the command's `--timeout`. Exits 75 like an app
/// that never answered, so the phone reports the Mac as not answering (#113).
nonisolated struct CommandStepTimeout: Error, LocalizedError {
  let step: String

  var errorDescription: String? { "Supacode CLI timed out in step: \(step)." }
}

/// Times a command's steps: one that takes over `slowSeconds` is logged to the
/// Mac's activity log as `cli_step_slow`, and with a `deadline` the whole run
/// is bounded. Steps that can't be interrupted (file and process walks) are
/// cut off by a watchdog that exits the process.
nonisolated final class CommandStepBudget: @unchecked Sendable {
  static let slowSeconds: TimeInterval = 5
  /// The watchdog waits this long past the deadline, so a step that honors
  /// the deadline itself (zmx, which must reap its child) reports first.
  static let watchdogGrace: TimeInterval = 1

  let command: String
  let deadline: Date?

  private let lock = NSLock()
  // Guarded by `lock`.
  private var current: (name: String, started: Date)?
  private var overrun: String?
  private var finished = false

  init(command: String, deadline: Date?) {
    self.command = command
    self.deadline = deadline
  }

  func step<T>(_ name: String, _ body: () -> T) -> T {
    let started = Date()
    lock.withLock { current = (name, started) }
    let value = body()
    let ended = Date()
    let timedOut = deadline.map { ended >= $0 } ?? false
    lock.withLock {
      current = nil
      if timedOut, overrun == nil { overrun = name }
    }
    if timedOut || ended.timeIntervalSince(started) >= Self.slowSeconds {
      Self.logSlow(command: command, step: name, started: started, timedOut: timedOut)
    }
    return value
  }

  /// Throws once a step has ended past the deadline.
  func check() throws {
    if let step = lock.withLock({ overrun }) { throw CommandStepTimeout(step: step) }
  }

  /// The steps are done: the watchdog stands down.
  func finish() {
    lock.withLock { finished = true }
  }

  func startWatchdog() {
    guard let deadline else { return }
    let wait = deadline.timeIntervalSinceNow + Self.watchdogGrace
    DispatchQueue.global().asyncAfter(deadline: .now() + wait) { [self] in
      let (done, stuck, late) = lock.withLock { (finished, current, overrun) }
      guard !done else { return }
      if let stuck { Self.logSlow(command: command, step: stuck.name, started: stuck.started, timedOut: true) }
      let error = CommandStepTimeout(step: stuck?.name ?? late ?? "output")
      FileHandle.standardError.write(Data("Error: \(error.localizedDescription)\n".utf8))
      _exit(SocketClient.Error.appNotAnsweringExitCode)
    }
  }

  /// Same rule as the app's `ActivityLog`: Release builds, or wherever
  /// `SUPACODE_ACTIVITY_LOG_DIR` points.
  private static let activityLog: ActivityLogWriter? = {
    let environment = ProcessInfo.processInfo.environment
    let directory = ActivitySources(environment: environment).macDirectory
    if let override = environment["SUPACODE_ACTIVITY_LOG_DIR"], !override.isEmpty {
      return ActivityLogWriter(directory: directory, source: "mac")
    }
    #if DEBUG
      return nil
    #else
      return ActivityLogWriter(directory: directory, source: "mac")
    #endif
  }()

  private static func logSlow(command: String, step: String, started: Date, timedOut: Bool) {
    guard let activityLog else { return }
    activityLog.record(
      ActivityEvent(
        source: activityLog.source,
        event: "cli_step_slow",
        level: .warning,
        outcome: timedOut ? .failed : nil,
        durationMs: Int(Date().timeIntervalSince(started) * 1000),
        attributes: ["command": command, "step": step]
      ))
    activityLog.flush()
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
    case "attachment":
      return queuedPrompt(line)
    case "user", "assistant":
      return chatLine(line, type: type)
    default:
      return nil
    }
  }

  /// A user or assistant line, without sidechain, meta and compact-summary turns.
  private static func chatLine(_ line: [String: Any], type: String) -> [String: Any]? {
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

  /// A prompt typed while Claude is mid-turn is recorded as a queued command,
  /// not a user line; surface it as one so the chat shows and echoes it.
  private static func queuedPrompt(_ line: [String: Any]) -> [String: Any]? {
    guard let attachment = line["attachment"] as? [String: Any],
      attachment["type"] as? String == "queued_command",
      attachment["commandMode"] as? String == "prompt",
      (attachment["origin"] as? [String: Any])?["kind"] as? String == "human",
      let prompt = attachment["prompt"] as? String
    else { return nil }
    var out: [String: Any] = ["type": "user", "message": ["role": "user", "content": prompt]]
    for key in ["uuid", "timestamp"] { if let value = line[key] { out[key] = value } }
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
