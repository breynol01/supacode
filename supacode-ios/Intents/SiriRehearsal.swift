import Foundation
import SupacodeRemoteKit

/// Fork (remote voice): lets the Siri tests run on a real phone without
/// starting sessions. While it is on, Siri sees made-up projects and the action
/// only says it started. Debug builds only; it turns itself off after a while,
/// so an interrupted test can't leave the phone rehearsing.
enum SiriRehearsal {
  static let onArgument = "-supacode-siri-rehearsal-on"
  static let offArgument = "-supacode-siri-rehearsal-off"
  private static let key = "siriRehearsalEnds"
  private static let length: TimeInterval = 30 * 60

  static let projects = [
    "orchard", "orion", "orion-agent", "acme-website", "acme-ledger", "synth-mods", "synth-MCP", "lighthouse",
  ].map { RemoteProject(id: "rehearsal-\($0)", name: $0, path: "/rehearsal/\($0)") }

  static var isOn: Bool {
    #if DEBUG
      (UserDefaults.standard.object(forKey: key) as? Date).map { $0 > Date() } ?? false
    #else
      false
    #endif
  }

  static func applyLaunchArguments() {
    #if DEBUG
      let arguments = ProcessInfo.processInfo.arguments
      if arguments.contains(onArgument) {
        UserDefaults.standard.set(Date().addingTimeInterval(length), forKey: key)
      } else if arguments.contains(offArgument) {
        UserDefaults.standard.removeObject(forKey: key)
      }
    #endif
  }
}
