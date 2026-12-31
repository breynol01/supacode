import AppIntents
import SupacodeRemoteKit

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
    description: """
      The code project to work in, by the name the person said. If that is exactly one project's name, use that \
      project, even when other names contain it. Otherwise ask when more than one could be meant.
      """,
    requestValueDialog: "Which project?")
  var project: ProjectEntity

  /// Siri sometimes guesses at a vague name, so `chosenProject` checks its pick
  /// against what was said. Optional: Siri never asks for it.
  @Parameter(
    title: "Project as Said",
    description: """
      Only the words the person used for the project, exactly as they said them, even when incomplete or vague. Never \
      replace them with a project's full name.
      """)
  var spokenProject: String?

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
    let project = try await chosenProject()
    if !SiriRehearsal.isOn {
      try await performBackgroundTask {
        progress.totalUnitCount = 1
        progress.localizedDescription = "Starting a session in \(project.name)"
        defer { progress.completedUnitCount = 1 }
        do {
          try await SpokenSession().start(projectID: project.id, projectName: project.name, prompt: message)
        } catch {
          await SpokenSession().voiceSessionClient.notifyFailure(error.localizedDescription)
          throw error
        }
      }
    }
    return .result(dialog: "Started in \(project.name).")
  }

  /// The project to use, after asking when what was said fits several. Siri
  /// can't be relied on to ask: it may take one of them.
  private func chosenProject() async throws -> ProjectEntity {
    let question = ProjectQuestion()
    if question.isAnswered(by: project.id) { return project }
    let choices = await ProjectQuery().doubts(about: project, said: spokenProject)
    guard !choices.isEmpty else { return project }
    let names = choices.map(\.name).formatted(.list(type: .or))
    question.asked(choices.map(\.id))
    let chosen = try await $project.requestDisambiguation(among: choices, dialog: "Which project: \(names)?")
    question.forget()
    return chosen
  }
}

/// Siri reads this out when the action throws.
extension SpokenSession.Problem: CustomLocalizedStringResourceConvertible {
  var localizedStringResource: LocalizedStringResource { "\(errorDescription ?? "Your session didn't start.")" }
}
