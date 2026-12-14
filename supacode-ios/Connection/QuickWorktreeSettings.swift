import Foundation
import Sharing

/// Fork (quick worktree): what the repository "+" does. Phone preferences, not
/// part of `HostConfig`, so changing them never reconnects to the Mac.
enum QuickWorktreeSettings {
  /// Claude Code in plan mode: the first thing to do is type the prompt.
  static let defaultStartCommand = "claude --permission-mode plan"
}

extension SharedKey where Self == AppStorageKey<Bool>.Default {
  /// On: "+" creates a randomly named worktree and runs the start command in
  /// it. Off: "+" opens the New Worktree sheet.
  static var quickWorktreeEnabled: Self {
    Self[.appStorage("quickWorktreeEnabled"), default: true]
  }
}

extension SharedKey where Self == AppStorageKey<String>.Default {
  /// Typed into the new worktree's first tab, after its setup script. Blank
  /// opens a plain shell.
  static var quickWorktreeStartCommand: Self {
    Self[.appStorage("quickWorktreeStartCommand"), default: QuickWorktreeSettings.defaultStartCommand]
  }
}
