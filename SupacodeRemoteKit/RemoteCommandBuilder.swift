import Foundation

/// Builds the shell command lines the companion runs on the Mac over SSH.
///
/// Every value is single-quoted for POSIX `sh`, so worktree IDs (paths), branch
/// names, and free-text input can't break out of their argument. The CLI path
/// is configurable because the app may live outside `/Applications`.
public struct RemoteCommandBuilder: Equatable, Sendable {
  public static let defaultCLIPath = "/Applications/Supacode.app/Contents/Resources/bin/supacode"

  public var cliPath: String

  public init(cliPath: String = Self.defaultCLIPath) {
    self.cliPath = cliPath
  }

  /// Fork (remote hardening): seconds a phone-issued command waits on the Mac
  /// app before the CLI gives up (`--timeout`; the CLI adds a 5 s grace). The
  /// CLI's 180 s default outlived every phone retry, so an unresponsive app
  /// collected one hung `supacode` per poll (#102).
  public static let boundedTimeoutSeconds = 10

  // MARK: Reads.

  public func snapshot() -> String {
    line(["remote", "snapshot"] + Self.bounded)
  }

  /// Runs inside an SSH PTY channel; replaces the CLI process with `zmx attach`.
  public func attach(surfaceID: String) -> String {
    // `exec` so the PTY's foreground process is zmx itself and a hangup on the
    // channel detaches the client cleanly instead of orphaning a shell.
    "exec " + line(["remote", "attach", "--surface", surfaceID])
  }

  /// The Claude Code session in a tab (`ClaudeSessionResponse`), after `since`.
  public func claudeSession(surfaceID: String, since: Int?) -> String {
    var args = ["remote", "claude", "--surface", surfaceID]
    if let since { args += ["--since", String(since)] }
    return line(args + Self.bounded)
  }

  /// The same, kept open: one `ClaudeSessionResponse` per line, the first
  /// whole and each later one only what changed. Blank lines are heartbeats.
  public func claudeFollow(surfaceID: String, since: Int?) -> String {
    claudeSession(surfaceID: surfaceID, since: since) + " '--follow'"
  }

  /// Fork (remote pager): the source JSON of a tab's published view
  /// (`RemoteTab.view`), e.g. the `/side` panel's `SidePanel`.
  public func view(surfaceID: String) -> String {
    line(["remote", "view", "--surface", surfaceID])
  }

  /// Fork (shared Claude panel): the sidebar mod's snapshot for the Claude Code
  /// session running in a tab (`SidePanel`), or nothing when it has none.
  public func panel(surfaceID: String) -> String {
    line(["remote", "panel", "--surface", surfaceID])
  }

  /// Fork (remote send): `length` bytes of a sent file from `offset`, printed
  /// as base64 (`RemoteAttachment`). The reverse of `diagnosticsUpload`.
  public func outboxRead(
    surfaceID: String,
    id: String,
    variant: RemoteAttachment.Variant,
    offset: Int,
    length: Int
  ) -> String {
    line([
      "remote", "outbox", "read",
      "--surface", surfaceID,
      "--id", id,
      "--variant", variant.rawValue,
      "--offset", String(offset),
      "--length", String(length),
    ])
  }

  // MARK: Writes.

  /// Keys `supacode remote input --key` accepts.
  public enum Key: String, CaseIterable, Sendable {
    case esc
    case shiftTab = "shift-tab"
    case ctrlC = "ctrl-c"
    case enter
    /// → : moves a multi-select question on to Submit.
    case right
    /// ↑ : leaves a question's "Type something" field, where digits are typed as text.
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

    public static func digit(_ number: Int) -> Key? { Key(rawValue: String(number)) }
  }

  /// Submits a prompt to the tab without taking over its size (unlike attach).
  /// The surface UUID of the tab running Claude Code session `sessionID`.
  public func claudeSurface(sessionID: String) -> String {
    line(["remote", "claude-surface", "--session", sessionID])
  }

  public func claudeInput(surfaceID: String, text: String) -> String {
    line(["remote", "input", "--surface", surfaceID, "--text", text] + Self.bounded)
  }

  public func claudeKey(surfaceID: String, key: Key) -> String {
    line(["remote", "input", "--surface", surfaceID, "--key", key.rawValue] + Self.bounded)
  }

  /// Several keys in order, a beat apart so the TUI handles each on its own.
  public func claudeKeys(surfaceID: String, keys: [Key]) -> String {
    keys.map { claudeKey(surfaceID: surfaceID, key: $0) }.joined(separator: " && sleep 0.2 && ")
  }

  public struct NewWorktree: Equatable, Sendable {
    public var repositoryID: String
    public var branch: String?
    public var base: String?
    public var fetch: Bool
    public var pin: Bool
    /// Fork (quick worktree): a random name the Mac picks without its
    /// branch-name prompt (`--random`), for the one-tap "+". Ignored with a branch.
    public var random: Bool

    public init(repositoryID: String, branch: String?, base: String?, fetch: Bool, pin: Bool, random: Bool = false) {
      self.repositoryID = repositoryID
      self.branch = branch
      self.base = base
      self.fetch = fetch
      self.pin = pin
      self.random = random
    }
  }

  /// Prints the new worktree ID on success. A nil/blank branch lets the app pick
  /// its random name, matching the Mac's "New Worktree" default.
  public func newWorktree(_ request: NewWorktree) -> String {
    var args = ["repo", "worktree-new", "-r", request.repositoryID]
    if let branch = Self.nonBlank(request.branch) {
      args += ["--branch", branch]
    } else if request.random {
      args.append("--random")
    }
    if let base = Self.nonBlank(request.base) { args += ["--base", base] }
    if request.fetch { args.append("--fetch") }
    if request.pin { args.append("--pin") }
    args.append("--background")
    return line(args)
  }

  /// Prints the new tab ID. `input` is typed into the new tab (e.g. `claude`).
  public func newTab(worktreeID: String, input: String?, tabID: String) -> String {
    var args = ["tab", "new", "-w", worktreeID, "--id", tabID]
    if let input = Self.nonBlank(input) { args += ["-i", input] }
    args.append("--background")
    return line(args)
  }

  public func sendText(worktreeID: String, tabID: String, text: String) -> String {
    line(["tab", "send", "-w", worktreeID, "-t", tabID, "-i", text, "--background"])
  }

  /// Fork (quick worktree): types `text` into the worktree's focused tab, which
  /// for a worktree just created is its first tab (after its setup script).
  public func sendToFocusedTab(worktreeID: String, text: String) -> String {
    line(["tab", "send", "-w", worktreeID, "-i", text, "--background"])
  }

  public func closeTab(worktreeID: String, tabID: String) -> String {
    line(["tab", "close", "-w", worktreeID, "-t", tabID, "--background"])
  }

  public func archiveWorktree(worktreeID: String) -> String {
    line(["worktree", "archive", "-w", worktreeID, "--background"])
  }

  public func unarchiveWorktree(worktreeID: String) -> String {
    line(["worktree", "unarchive", "-w", worktreeID, "--background"])
  }

  public func focusWorktree(worktreeID: String) -> String {
    line(["worktree", "focus", "-w", worktreeID])
  }

  public func registerDevice(
    token: String, environment: RemotePushEnvironment, name: String, target: RemotePushTarget = .alert
  ) -> String {
    line(
      [
        "remote", "register-device",
        "--token", token,
        "--environment", environment.rawValue,
        "--name", name,
      ]
        // Only when needed: a Mac before revision 5 doesn't know the option.
        + (target == .alert ? [] : ["--kind", target.rawValue])
        + Self.bounded)
  }

  public func pushTest() -> String {
    line(["remote", "push-test"])
  }

  /// Stores one chunk of a phone diagnostics file under
  /// `~/Library/Logs/SupacodeRemote/<device>/<name>` on the Mac. The first chunk
  /// replaces the file; later ones pass `append`.
  public func diagnosticsUpload(device: String, name: String, base64: String, append: Bool) -> String {
    line(
      ["remote", "diagnostics", "upload", "--device", device, "--name", name, "--data", base64]
        + (append ? ["--append"] : []))
  }

  /// Fork (remote upload): one base64 chunk of a file for the tab's inbox
  /// (`RemoteUpload`). Prints the file's path on the Mac once `total` bytes
  /// have arrived, nothing before that.
  public func upload(surfaceID: String, name: String, offset: Int, total: Int, base64: String) -> String {
    line([
      "remote", "upload",
      "--surface", surfaceID,
      "--name", name,
      "--offset", String(offset),
      "--total", String(total),
      "--data", base64,
    ])
  }

  /// Drops a half-sent file from the tab's inbox.
  public func uploadAbort(surfaceID: String, name: String) -> String {
    line(["remote", "upload", "--surface", surfaceID, "--name", name, "--abort"])
  }

  /// The Mac-side checks, as a `RemoteDoctorReport` JSON document.
  public func doctor() -> String {
    line(["remote", "doctor", "--json"])
  }

  // MARK: Quoting.

  /// `--timeout` for commands that only wait on the app, never on the user.
  private static let bounded = ["--timeout", String(boundedTimeoutSeconds)]

  private func line(_ args: [String]) -> String {
    ([cliPath] + args).map(Self.quote).joined(separator: " ")
  }

  /// POSIX single-quote escaping: `it's` becomes `'it'\''s'`.
  public static func quote(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }

  private static func nonBlank(_ value: String?) -> String? {
    guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
      return nil
    }
    return trimmed
  }
}
