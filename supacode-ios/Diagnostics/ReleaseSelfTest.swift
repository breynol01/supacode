@preconcurrency import Citadel
import CryptoKit
import Foundation
@preconcurrency import NIOCore
@preconcurrency import NIOSSH

/// `-supacode-self-test`: run the SSH connect path against a closed local port,
/// print the outcome and exit. `scripts/remote-testflight.sh` runs it on a Release
/// simulator build before uploading, to catch a Release build that dies on its
/// first connection. The simulator links differently from a device, so the
/// dropped swift-atomics conformances behind the first TestFlight crash only
/// show in the device archive; the script checks those with `nm`.
nonisolated enum ReleaseSelfTest {
  static let argument = "-supacode-self-test"

  static var isRequested: Bool { ProcessInfo.processInfo.arguments.contains(argument) }

  /// Never returns: exits 0 when the socket setup survived (a refused
  /// connection is the expected result), and crashes otherwise.
  static func run() -> Never {
    let done = DispatchSemaphore(value: 0)
    Task.detached {
      do {
        _ = try await SSHClient.connect(
          host: "127.0.0.1",
          port: 1,
          authenticationMethod: .custom(
            IdentityAuthenticationDelegate(
              username: "self-test", privateKey: NIOSSHPrivateKey(p256Key: P256.Signing.PrivateKey()))),
          hostKeyValidator: .acceptAnything(),
          reconnect: .never,
          connectTimeout: .seconds(3)
        )
        print("SUPACODE-SELF-TEST OK: unexpectedly connected")
      } catch {
        print("SUPACODE-SELF-TEST OK: \(error)")
      }
      done.signal()
    }
    done.wait()
    fflush(stdout)
    exit(0)
  }
}
