import SupacodeRemoteKit
import SwiftUI

/// Fork (email drafts): where a draft row opens its draft. Each host supplies
/// one through the environment: the Mac opens Chrome in the profile signed in
/// to the draft's account, the phone opens the Gmail app or a browser. Without
/// one the row is a plain link.
public struct EmailDraftOpener: Sendable {
  /// One place a draft can open.
  public struct Target: Hashable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let systemImage: String

    public init(id: String, title: String, systemImage: String) {
      self.id = id
      self.title = title
      self.systemImage = systemImage
    }
  }

  /// Where a tap opens this draft; nil asks (the row shows the targets).
  public var resolved: @MainActor @Sendable (SidePanel.EmailDraft) -> Target?
  /// Every place it can open, for the row's "Open in" menu.
  public var targets: @MainActor @Sendable (SidePanel.EmailDraft) -> [Target]
  /// Opens it; `remember` makes the target this account's (or device's) choice.
  public var open: @MainActor @Sendable (SidePanel.EmailDraft, Target, _ remember: Bool) -> Void

  public init(
    resolved: @escaping @MainActor @Sendable (SidePanel.EmailDraft) -> Target?,
    targets: @escaping @MainActor @Sendable (SidePanel.EmailDraft) -> [Target],
    open: @escaping @MainActor @Sendable (SidePanel.EmailDraft, Target, _ remember: Bool) -> Void
  ) {
    self.resolved = resolved
    self.targets = targets
    self.open = open
  }
}

extension EnvironmentValues {
  @Entry public var emailDraftOpener: EmailDraftOpener?
}
