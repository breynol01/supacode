import Foundation

private nonisolated let statusLineLogger = SupaLogger("Settings")

/// Owns the `statusLine` entry in Claude Code's `settings.json`. Claude feeds its
/// status line command a JSON payload that carries context window usage, which
/// no hook does; the Supacode command forwards that figure to the terminal as
/// OSC 3008 (`AgentPresenceOSC.emitContextShell`) for the sidebar's context dial.
///
/// Claude allows a single status line, so a user-authored one always wins: the
/// installer never replaces it, and reports `.installed` so the integration does
/// not read as perpetually outdated. Ownership is the marker in the command.
nonisolated struct ClaudeStatusLineInstaller {
  static let statusLineKey = "statusLine"

  let settingsURL: URL
  let fileManager: FileManager

  init(configDirectoryURL: URL, fileManager: FileManager = .default) {
    self.settingsURL = configDirectoryURL.appending(path: "settings.json", directoryHint: .notDirectory)
    self.fileManager = fileManager
  }

  static var command: String { AgentPresenceOSC.emitContextShell(agent: .claude) }

  static var canonicalEntry: JSONValue {
    .object(["type": .string("command"), "command": .string(command)])
  }

  /// The installed command when it is Supacode's, nil otherwise.
  private static func managedCommand(in entry: JSONValue?) -> String? {
    guard let command = entry?.objectValue?["command"]?.stringValue,
      command.contains(AgentPresenceOSC.statusLineOwnershipMarker)
    else { return nil }
    return command
  }

  func installState() throws -> ComponentInstallState {
    let entry = try file.load(at: settingsURL)[Self.statusLineKey]
    guard let entry, entry != .null else { return .notInstalled }
    guard let command = Self.managedCommand(in: entry) else {
      // The user's own status line: leave it, and don't nag for an upgrade.
      return .installed
    }
    return command == Self.command ? .installed : .outdated
  }

  func install() throws {
    var settings = try file.load(at: settingsURL)
    let existing = settings[Self.statusLineKey]
    if let existing, existing != .null, Self.managedCommand(in: existing) == nil {
      statusLineLogger.info("Kept the user's Claude status line; the context dial needs Supacode's.")
      return
    }
    guard existing != Self.canonicalEntry else { return }
    settings[Self.statusLineKey] = Self.canonicalEntry
    try file.write(settings, to: settingsURL)
  }

  func uninstall() throws {
    var settings = try file.load(at: settingsURL)
    guard Self.managedCommand(in: settings[Self.statusLineKey]) != nil else { return }
    settings.removeValue(forKey: Self.statusLineKey)
    try file.write(settings, to: settingsURL)
  }

  private var file: JSONHookSettingsFile {
    JSONHookSettingsFile(
      fileManager: fileManager,
      errors: .init(
        invalidEventHooks: { ClaudeSettingsInstallerError.invalidEventHooks($0) },
        invalidHooksObject: { ClaudeSettingsInstallerError.invalidHooksObject },
        invalidJSON: { ClaudeSettingsInstallerError.invalidJSON($0) },
        invalidRootObject: { ClaudeSettingsInstallerError.invalidRootObject }
      )
    )
  }
}
