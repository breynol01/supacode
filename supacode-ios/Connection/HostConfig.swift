import Foundation
import Sharing
import SupacodeRemoteKit

/// The one Mac this companion drives. Persisted in the app's documents.
struct HostConfig: Codable, Equatable, Sendable {
  /// Tailscale MagicDNS name, LAN name, or IP.
  var hostname = ""
  /// Optional second address, tried when `hostname` can't be reached: usually
  /// the Mac's `.local` name, so home Wi-Fi works with the VPN off.
  var fallbackHostname = ""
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
  var pinKey: String { pinKey(for: hostname) }

  /// Each address has its own pin (trust on first use, per address).
  func pinKey(for host: String) -> String {
    "\(host.trimmingCharacters(in: .whitespaces).lowercased()):\(port)"
  }

  /// Addresses to dial, in order: the primary, then the fallback if it's set
  /// and different.
  var candidateHosts: [String] {
    let primary = hostname.trimmingCharacters(in: .whitespaces)
    let fallback = fallbackHostname.trimmingCharacters(in: .whitespaces)
    var hosts = primary.isEmpty ? [] : [primary]
    if !fallback.isEmpty, fallback.lowercased() != primary.lowercased() { hosts.append(fallback) }
    return hosts
  }

  /// Fork (remote hardening): `candidateHosts` with the address that connected
  /// last time moved to the front, so it gets the head start (#141).
  func candidateHosts(preferring lastConnected: String?) -> [String] {
    let hosts = candidateHosts
    guard let lastConnected, let index = hosts.firstIndex(of: lastConnected) else { return hosts }
    return [lastConnected] + hosts[..<index] + hosts[(index + 1)...]
  }

  init() {}

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    hostname = try container.decodeIfPresent(String.self, forKey: .hostname) ?? ""
    fallbackHostname = try container.decodeIfPresent(String.self, forKey: .fallbackHostname) ?? ""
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
