import SupacodeRemoteKit
import UIKit

/// Which APNs gateway the Mac must use for this build's device token.
enum PushEnvironment {
  static var current: RemotePushEnvironment {
    #if DEBUG
      .sandbox
    #else
      // TestFlight and App Store builds are signed for production APNs.
      .production
    #endif
  }

  /// `UIDevice.name` is generic without a special entitlement, so use the model.
  @MainActor static var deviceName: String {
    "\(UIDevice.current.model) · Supacode Remote"
  }
}
