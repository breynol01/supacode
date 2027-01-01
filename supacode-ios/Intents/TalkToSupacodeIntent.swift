import AppIntents

/// Fork (remote voice): how intents reach the app's store.
struct VoiceScreen: Sendable {
  var open: @MainActor @Sendable () -> Void
}

/// Fork (remote voice): opens the app already listening, for long messages. A
/// Siri tool from iOS 27.3: once an app has one, Siri ignores App Shortcut
/// phrases, which then only serve Spotlight and the Action button.
struct TalkToSupacodeIntent: AppIntent {
  static let title: LocalizedStringResource = "Talk to Supacode"
  static let description = IntentDescription(
    """
    Opens the app and listens, so the person can dictate a long message for a new Claude Code session. Use it when \
    they want to talk or dictate and haven't said yet what to work on.
    """)
  static let supportedModes: IntentModes = .foreground(.immediate)

  @Dependency private var screen: VoiceScreen

  func perform() async throws -> some IntentResult {
    await screen.open()
    return .result()
  }
}

/// What `@AppIntent(.tool)` expands to. The macro itself needs an iOS 27.3-only
/// type, and the shortcut below has to work before that.
@available(iOS 27.3, *)
extension TalkToSupacodeIntent: ToolIntent {}

struct RemoteAppShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: TalkToSupacodeIntent(),
      phrases: ["Talk to \(.applicationName)", "Start a session in \(.applicationName)"],
      shortTitle: "Talk to Claude", systemImageName: "mic.fill")
  }
}
