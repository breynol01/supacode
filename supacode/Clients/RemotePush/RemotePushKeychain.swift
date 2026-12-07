import Foundation
import Security

/// Stores the APNs `.p8` auth key in the login Keychain as a generic password.
/// The key never touches `remote.json`, the repo, or logs.
nonisolated enum RemotePushKeychain {
  static let service = "app.supabit.supacode.remote.apns-key"
  /// One key at a time; the account is fixed so a Key ID change is a plain overwrite.
  static let account = "apns-auth-key"

  enum KeychainError: Error, Equatable {
    case status(OSStatus)
  }

  static func save(pem: String) throws {
    let data = Data(pem.utf8)
    let query = baseQuery()
    let attributes: [String: Any] = [kSecValueData as String: data]
    let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    if updateStatus == errSecItemNotFound {
      var insert = query
      insert[kSecValueData as String] = data
      insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
      let addStatus = SecItemAdd(insert as CFDictionary, nil)
      guard addStatus == errSecSuccess else { throw KeychainError.status(addStatus) }
    } else if updateStatus != errSecSuccess {
      throw KeychainError.status(updateStatus)
    }
  }

  static func load() -> String? {
    var query = baseQuery()
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
      let data = result as? Data
    else { return nil }
    return String(data: data, encoding: .utf8)
  }

  static func hasKey() -> Bool {
    var query = baseQuery()
    query[kSecReturnAttributes as String] = true
    return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
  }

  static func delete() {
    SecItemDelete(baseQuery() as CFDictionary)
  }

  private static func baseQuery() -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
  }
}
