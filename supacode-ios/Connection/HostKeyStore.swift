import CryptoKit
import Foundation
@preconcurrency import NIOCore
@preconcurrency import NIOSSH
import SupacodeRemoteKit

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
    save(pins)
  }

  static func forget(_ pinKey: String) {
    var pins = pins()
    pins.removeValue(forKey: pinKey)
    save(pins)
  }

  /// `SHA256:<base64>` like `ssh-keygen -lf`, for display.
  static func fingerprint(of openSSHKey: String) -> String {
    let parts = openSSHKey.split(separator: " ")
    guard parts.count >= 2, let blob = Data(base64Encoded: String(parts[1])) else { return openSSHKey }
    let digest = Data(SHA256.hash(data: blob)).base64EncodedString().replacingOccurrences(of: "=", with: "")
    return "SHA256:\(digest)"
  }

  #if SUPACODE_WIDGET
    /// Fork (remote widget): the widget only trusts Macs the app has pinned.
    static let pinsNewHosts = false

    private static func pins() -> [String: String] {
      RemoteWidgetStore.appGroup()?.read([String: String].self, from: .pins) ?? [:]
    }

    private static func save(_ pins: [String: String]) {}
  #else
    static let pinsNewHosts = true

    private static func pins() -> [String: String] {
      UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String] ?? [:]
    }

    private static func save(_ pins: [String: String]) {
      UserDefaults.standard.set(pins, forKey: defaultsKey)
      shareWithWidget()
    }

    /// Fork (remote widget): forgetting a pin revokes the widget's too.
    static func shareWithWidget() {
      try? RemoteWidgetStore.appGroup()?.write(pins(), to: .pins)
    }
  #endif
}

/// Fork (remote widget): a Mac the app hasn't connected to yet.
struct HostKeyNotPinned: LocalizedError, Equatable {
  var errorDescription: String? { "Open Supacode Remote to connect to this Mac first." }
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
  private let pinsNewHosts: Bool

  init(pinKey: String, pinsNewHosts: Bool = HostKeyStore.pinsNewHosts) {
    self.pinKey = pinKey
    self.pinsNewHosts = pinsNewHosts
  }

  func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
    let presented = String(openSSHPublicKey: hostKey)
    let pinned = HostKeyStore.pinnedKey(for: pinKey)
    do {
      try Self.check(presented: presented, pinned: pinned, pinsNewHosts: pinsNewHosts)
      if pinned == nil { HostKeyStore.pin(presented, for: pinKey) }
      validationCompletePromise.succeed(())
    } catch {
      validationCompletePromise.fail(error)
    }
  }

  /// Throws unless `presented` is the pinned key, or there is no pin yet and
  /// this process may make one (the app may, its widget may not).
  static func check(presented: String, pinned: String?, pinsNewHosts: Bool) throws {
    guard let pinned else {
      if pinsNewHosts { return }
      throw HostKeyNotPinned()
    }
    guard pinned == presented else {
      throw HostKeyMismatch(
        expectedFingerprint: HostKeyStore.fingerprint(of: pinned),
        presentedFingerprint: HostKeyStore.fingerprint(of: presented)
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
