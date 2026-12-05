import Foundation
import Testing

@testable import SupacodeSettingsShared

struct ClaudeStatusLineInstallerTests {
  private func makeConfigDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appending(path: "ClaudeStatusLineInstallerTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private func settings(at directory: URL) throws -> [String: JSONValue] {
    let data = try Data(contentsOf: directory.appending(path: "settings.json"))
    return try JSONDecoder().decode(JSONValue.self, from: data).objectValue ?? [:]
  }

  private func writeSettings(_ object: [String: JSONValue], to directory: URL) throws {
    let data = try JSONEncoder().encode(JSONValue.object(object))
    try data.write(to: directory.appending(path: "settings.json"))
  }

  @Test func installsWhenAbsentAndKeepsOtherSettings() throws {
    let directory = try makeConfigDirectory()
    try writeSettings(["model": "opus"], to: directory)
    let installer = ClaudeStatusLineInstaller(configDirectoryURL: directory)
    #expect(try installer.installState() == .notInstalled)

    try installer.install()

    let written = try settings(at: directory)
    #expect(written["model"] == "opus")
    #expect(written["statusLine"] == ClaudeStatusLineInstaller.canonicalEntry)
    #expect(try installer.installState() == .installed)
  }

  @Test func leavesTheUsersOwnStatusLineAlone() throws {
    let directory = try makeConfigDirectory()
    let mine: JSONValue = ["type": "command", "command": "~/bin/my-status"]
    try writeSettings(["statusLine": mine], to: directory)
    let installer = ClaudeStatusLineInstaller(configDirectoryURL: directory)

    #expect(try installer.installState() == .installed)
    try installer.install()
    try installer.uninstall()

    #expect(try settings(at: directory)["statusLine"] == mine)
  }

  @Test func anOlderSupacodeCommandReadsOutdatedAndUpgrades() throws {
    let directory = try makeConfigDirectory()
    let stale: JSONValue = [
      "type": "command", "command": .string("echo old \(AgentPresenceOSC.statusLineOwnershipMarker)"),
    ]
    try writeSettings(["statusLine": stale], to: directory)
    let installer = ClaudeStatusLineInstaller(configDirectoryURL: directory)

    #expect(try installer.installState() == .outdated)
    try installer.install()
    #expect(try settings(at: directory)["statusLine"] == ClaudeStatusLineInstaller.canonicalEntry)
  }

  @Test func anEntryWithoutTheRefreshTimerReadsOutdated() throws {
    // The first shipped entry had no timer, so idle sessions never reported.
    let directory = try makeConfigDirectory()
    let untimed: JSONValue = ["type": "command", "command": .string(ClaudeStatusLineInstaller.command)]
    try writeSettings(["statusLine": untimed], to: directory)
    let installer = ClaudeStatusLineInstaller(configDirectoryURL: directory)

    #expect(try installer.installState() == .outdated)
    try installer.install()
    let entry = try settings(at: directory)["statusLine"]
    #expect(entry?.objectValue?["refreshInterval"] == .int(ClaudeStatusLineInstaller.refreshIntervalSeconds))
  }

  @Test func uninstallRemovesOnlySupacodesEntry() throws {
    let directory = try makeConfigDirectory()
    try writeSettings(["model": "opus"], to: directory)
    let installer = ClaudeStatusLineInstaller(configDirectoryURL: directory)
    try installer.install()

    try installer.uninstall()

    let written = try settings(at: directory)
    #expect(written["statusLine"] == nil)
    #expect(written["model"] == "opus")
    #expect(try installer.installState() == .notInstalled)
  }
}
