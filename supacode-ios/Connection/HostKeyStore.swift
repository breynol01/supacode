import CryptoKit
import Foundation
@preconcurrency import NIOCore
@preconcurrency import NIOSSH

/// Trust-on-first-use host key pinning, one pin per `host:port`.
///
/// The first successful handshake stores the Mac's host key. A later mismatch
/// fails the connection with `HostKeyMismatch` until the user explicitly
/// forgets the pin in Settings (e.g. after reinstalling macOS).
enum HostKeyStore {
  private static let defaultsKey = "pinnedHostKeys"

  static func pinnedKey(for pinKey: String) -> String? {
    pins()[pinKey]
  }

  static func pin(_ openSSHKey: String, for pinKey: String) {
    var pins = pins()
    pins[pinKey] = openSSHKey
    UserDefaults.standard.set(pins, forKey: defaultsKey)
  }

  static func forget(_ pinKey: String) {
    var pins = pins()
    pins.removeValue(forKey: pinKey)
    UserDefaults.standard.set(pins, forKey: defaultsKey)
  }

  /// `SHA256:<base64>` like `ssh-keygen -lf`, for display.
  static func fingerprint(of openSSHKey: String) -> String {
    let parts = openSSHKey.split(separator: " ")
    guard parts.count >= 2, let blob = Data(base64Encoded: String(parts[1])) else { return openSSHKey }
    let digest = Data(SHA256.hash(data: blob)).base64EncodedString().replacingOccurrences(of: "=", with: "")
    return "SHA256:\(digest)"
  }

  private static func pins() -> [String: String] {
    UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String] ?? [:]
  }
}

struct HostKeyMismatch: LocalizedError, Equatable {
  let expectedFingerprint: String
  let presentedFingerprint: String

  var errorDescription: String? {
    """
    The Mac's SSH host key changed (expected \(expectedFingerprint), got \(presentedFingerprint)). \
    If you reinstalled macOS or changed hosts, forget the pinned key in Settings; otherwise don't connect.
    """
  }
}

/// NIOSSH host key delegate implementing the TOFU policy above.
final class PinningHostKeyValidator: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
  private let pinKey: String

  init(pinKey: String) {
    self.pinKey = pinKey
  }

  func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
    let presented = String(openSSHPublicKey: hostKey)
    guard let pinned = HostKeyStore.pinnedKey(for: pinKey) else {
      HostKeyStore.pin(presented, for: pinKey)
      validationCompletePromise.succeed(())
      return
    }
    if pinned == presented {
      validationCompletePromise.succeed(())
    } else {
      validationCompletePromise.fail(
        HostKeyMismatch(
          expectedFingerprint: HostKeyStore.fingerprint(of: pinned),
          presentedFingerprint: HostKeyStore.fingerprint(of: presented)
        )
      )
    }
  }
}

/// Offers the companion's key once; a server rejection ends authentication.
final class IdentityAuthenticationDelegate: NIOSSHClientUserAuthenticationDelegate, @unchecked Sendable {
  private let username: String
  private let privateKey: NIOSSHPrivateKey
  private var offered = false

  init(username: String, privateKey: NIOSSHPrivateKey) {
    self.username = username
    self.privateKey = privateKey
  }

  func nextAuthenticationType(
    availableMethods: NIOSSHAvailableUserAuthenticationMethods,
    nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
  ) {
    guard !offered, availableMethods.contains(.publicKey) else {
      nextChallengePromise.fail(RemoteConnectionError.authenticationRejected)
      return
    }
    offered = true
    nextChallengePromise.succeed(
      NIOSSHUserAuthenticationOffer(
        username: username,
        serviceName: "",
        offer: .privateKey(.init(privateKey: privateKey))
      )
    )
  }
}
