import AppIntents
import SupacodeRemoteKit
import UIKit

/// Fork (remote voice): "in Supacode, start a session in Billing, let's fix the
/// retry". Makes a worktree and gives Claude the words as its first message, in
/// plan mode, without opening the app.
@available(iOS 27.3, *)
@AppIntent(.tool)
struct StartSessionIntent: LongRunningIntent {
  static let title: LocalizedStringResource = "Start Claude Code Session"
  static let description = IntentDescription(
    """
    Starts a new Claude Code session on the person's Mac, in a new worktree of one of their code projects, and \
    sends what they said as the first message. Use it when they ask to start, open or begin a session, or to start \
    working on something, in one of their projects.
    """)
  static let supportedModes: IntentModes = .background
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

  @Parameter(
    title: "Project",
    description: "The code project to work in, by the name the person said. Ask when more than one could be meant.",
    requestValueDialog: "Which project?")
  var project: ProjectEntity

  @Parameter(
    title: "Message",
    description: """
      Everything the person said about the work, word for word. Copy their exact words in full. Never summarize, \
      shorten, rephrase or correct them. Leave out only the request to start a session and the project name.
      """,
    requestValueDialog: "What should Claude work on?")
  var message: String

  static var parameterSummary: some ParameterSummary {
    Summary("Start a session in \(\.$project) about \(\.$message)")
  }

  func perform() async throws -> some IntentResult & ProvidesDialog {
    if !SiriRehearsal.isOn {
      try await performBackgroundTask {
        progress.totalUnitCount = 1
        progress.localizedDescription = "Starting a session in \(project.name)"
        defer { progress.completedUnitCount = 1 }
        do {
          try await SpokenSession().start(projectID: project.id, projectName: project.name, prompt: message)
        } catch {
          await Self.disconnectIfInBackground()
          throw error
        }
        await Self.disconnectIfInBackground()
      }
    }
    return .result(dialog: "Started in \(project.name).")
  }

  /// iOS suspends the app soon after this; an open connection would only fail
  /// later. While the app is on screen, its polling keeps the connection.
  private static func disconnectIfInBackground() async {
    guard await UIApplication.shared.applicationState == .background else { return }
    await SpokenSession().remoteClient.disconnect()
  }
}

/// Siri reads this out when the action throws.
extension SpokenSession.Problem: CustomLocalizedStringResourceConvertible {
  var localizedStringResource: LocalizedStringResource { "\(errorDescription ?? "Your session didn't start.")" }
}
