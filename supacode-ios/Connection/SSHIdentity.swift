import CryptoKit
import Foundation
@preconcurrency import NIOSSH
import Security
import SupacodeRemoteKit

/// The companion's SSH identity: a P-256 key that never leaves the device.
///
/// On hardware with a Secure Enclave the private key is generated inside it and
/// only an encrypted, device-bound handle (`dataRepresentation`) is kept in the
/// Keychain. The Simulator has no enclave, so it falls back to a software key
/// stored in the Keychain. Either way the user adds `openSSHPublicKey` to the
/// Mac's `~/.ssh/authorized_keys`.
// Immutable after creation; NIOSSHPrivateKey predates Sendable.
struct SSHIdentity: @unchecked Sendable {
  enum Kind: String, Sendable {
    case secureEnclave
    case software
  }

  let kind: Kind
  let privateKey: NIOSSHPrivateKey
  /// `ecdsa-sha2-nistp256 AAAA… supacode-remote`
  let openSSHPublicKey: String

  static let comment = "supacode-remote"
  private static let service = "app.supabit.supacode.remote.ssh-identity"

  /// Loads the identity, creating it on first use.
  static func loadOrCreate() throws -> SSHIdentity {
    if let existing = try load() { return existing }
    #if SUPACODE_WIDGET
      // Fork (remote widget): only the app makes keys; one made here would
      // never be in the Mac's authorized_keys.
      throw RemoteConnectionError.notConfigured
    #else
      let created = try create()
      shareWithWidget()
      return created
    #endif
  }

  /// Fork (remote widget): copies the key's Keychain item into the App Group,
  /// so the widget can connect with the same identity. An enclave key's item is
  /// only a handle; the private key stays in this device's Secure Enclave.
  static func shareWithWidget(accessGroup: String? = RemoteWidgetStore.appGroupID()) {
    guard let accessGroup else { return }
    for kind in [Kind.secureEnclave, .software] {
      guard let data = readKeychain(kind) else { continue }
      var item = query(kind)
      item[kSecAttrAccessGroup as String] = accessGroup
      SecItemDelete(item as CFDictionary)
      item[kSecValueData as String] = data
      item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
      let status = SecItemAdd(item as CFDictionary, nil)
      if status != errSecSuccess {
        DiagnosticsStore.log("widget", "sharing the SSH key failed (\(status))", level: .warning)
      }
    }
  }

  /// Discards the key; the next `loadOrCreate` makes a new one that must be
  /// re-added to `authorized_keys`.
  static func reset() {
    for kind in [Kind.secureEnclave, .software] {
      SecItemDelete(query(kind) as CFDictionary)
    }
  }

  // MARK: Private.

  private static func load() throws -> SSHIdentity? {
    if let data = readKeychain(.secureEnclave) {
      let key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: data)
      return make(.secureEnclave, NIOSSHPrivateKey(secureEnclaveP256Key: key))
    }
    if let data = readKeychain(.software) {
      let key = try P256.Signing.PrivateKey(rawRepresentation: data)
      return make(.software, NIOSSHPrivateKey(p256Key: key))
    }
    return nil
  }

  private static func create() throws -> SSHIdentity {
    if SecureEnclave.isAvailable {
      let key = try SecureEnclave.P256.Signing.PrivateKey()
      try writeKeychain(.secureEnclave, data: key.dataRepresentation)
      return make(.secureEnclave, NIOSSHPrivateKey(secureEnclaveP256Key: key))
    }
    let key = P256.Signing.PrivateKey()
    try writeKeychain(.software, data: key.rawRepresentation)
    return make(.software, NIOSSHPrivateKey(p256Key: key))
  }

  private static func make(_ kind: Kind, _ privateKey: NIOSSHPrivateKey) -> SSHIdentity {
    SSHIdentity(
      kind: kind,
      privateKey: privateKey,
      openSSHPublicKey: String(openSSHPublicKey: privateKey.publicKey) + " " + comment
    )
  }

  private static func query(_ kind: Kind) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: kind.rawValue,
    ]
  }

  private static func readKeychain(_ kind: Kind) -> Data? {
    var query = query(kind)
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
    return result as? Data
  }

  private static func writeKeychain(_ kind: Kind, data: Data) throws {
    var item = query(kind)
    SecItemDelete(item as CFDictionary)
    item[kSecValueData as String] = data
    // Device-only and available after first unlock, so pushes tapped from the
    // lock screen can reconnect without the key syncing to other devices.
    item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    let status = SecItemAdd(item as CFDictionary, nil)
    guard status == errSecSuccess else {
      throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
    }
  }
}
