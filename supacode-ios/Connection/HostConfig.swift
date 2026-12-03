import Foundation
import Sharing
import SupacodeRemoteKit

/// The one Mac this companion drives. Persisted in the app's documents.
struct HostConfig: Codable, Equatable, Sendable {
  /// Tailscale MagicDNS name, LAN name, or IP.
  var hostname = ""
  var port = 22
  var username = ""
  /// Where the Mac app's bundled CLI lives (Settings → Remote Access shows it).
  var cliPath = RemoteCommandBuilder.defaultCLIPath

  var isComplete: Bool {
    !hostname.trimmingCharacters(in: .whitespaces).isEmpty
      && !username.trimmingCharacters(in: .whitespaces).isEmpty
      && (1...65_535).contains(port)
  }

  var commands: RemoteCommandBuilder { RemoteCommandBuilder(cliPath: cliPath) }

  /// Key for the pinned host key; a new address or port re-pins.
  var pinKey: String { "\(hostname.lowercased()):\(port)" }

  init() {}

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    hostname = try container.decodeIfPresent(String.self, forKey: .hostname) ?? ""
    port = try container.decodeIfPresent(Int.self, forKey: .port) ?? 22
    username = try container.decodeIfPresent(String.self, forKey: .username) ?? ""
    cliPath = try container.decodeIfPresent(String.self, forKey: .cliPath) ?? RemoteCommandBuilder.defaultCLIPath
  }
}

extension SharedKey where Self == FileStorageKey<HostConfig>.Default {
  static var hostConfig: Self {
    Self[
      .fileStorage(.documentsDirectory.appending(path: "host.json", directoryHint: .notDirectory)),
      default: HostConfig()
    ]
  }
}
