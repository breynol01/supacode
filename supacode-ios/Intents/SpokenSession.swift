import Dependencies
import Foundation
import Sharing
import SupacodeRemoteKit

/// Fork (remote voice): the work behind the Siri action, apart from App Intents
/// so it can be tested.
struct SpokenSession: Sendable {
  enum Problem: LocalizedError, Equatable {
    case notSetUp
    case emptyPrompt
    /// The words are kept on the phone.
    case notStarted(String)
    /// The worktree exists, but Claude didn't get the prompt.
    case worktreeOnly(project: String, String)

    var errorDescription: String? {
      switch self {
      case .notSetUp: "Open Supacode Remote and connect it to your Mac first."
      case .emptyPrompt: "There was nothing to send."
      case .notStarted(let reason): "Your session didn't start. \(reason) What you said is saved on this device."
      case .worktreeOnly(let project, let reason):
        "The worktree in \(project) was made, but Claude didn't start. \(reason) What you said is saved on this device."
      }
    }
  }

  @Dependency(\.remoteClient) var remoteClient
  @Dependency(\.voiceSessionClient) var voiceSessionClient
  @Dependency(\.activityRecorder) var activityRecorder

  // MARK: Projects.

  /// The cached projects, or the Mac's when nothing is cached yet.
  func projects() async -> [RemoteProject] {
    let cached = await voiceSessionClient.projects()
    return cached.isEmpty ? await refreshedProjects() : cached
  }

  /// Empty when the Mac can't be reached.
  func refreshedProjects() async -> [RemoteProject] {
    @Shared(.hostConfig) var host
    guard host.isComplete, let snapshot = try? await remoteClient.snapshotInBackground(host) else { return [] }
    let projects = RemoteProject.projects(in: snapshot)
    await voiceSessionClient.saveProjects(projects)
    return projects
  }

  /// The projects a spoken name could mean, best first. Siri goes ahead with
  /// one and asks about several, so an uncertain guess never comes back alone.
  /// A whole name does: given "acme" and "acme-website" for "acme", Siri takes
  /// the exact one or asks, as it likes, so `StartSessionIntent` asks instead.
  func candidates(for spoken: String) async -> [RemoteProject] {
    var projects = await projects()
    if let named = RepositoryMatcher(projects: projects).wholeName(spoken) { return [named] }
    var match = RepositoryMatcher(projects: projects).match(spoken)
    if match == .none {
      let refreshed = await refreshedProjects()
      if !refreshed.isEmpty { projects = refreshed }
      match = RepositoryMatcher(projects: projects).match(spoken)
    }
    let suggestions = RepositoryMatcher(projects: projects).suggestions(for: spoken, limit: 4)
    switch match {
    case .confident(let project): return [project]
    case .ambiguous(let several) where several.count > 1: return several
    case .ambiguous(let one): return one + suggestions.filter { !one.contains($0) }.prefix(2)
    case .none: return suggestions
    }
  }

  // MARK: Starting.

  /// Starts the session, keeping the words on the phone until the Mac has them.
  /// Returns the new worktree's ID.
  @discardableResult
  func start(projectID: String, projectName: String, prompt: String) async throws -> String {
    let task = await voiceSessionClient.began()
    let result = await Result { try await launch(projectID: projectID, projectName: projectName, prompt: prompt) }
    if await voiceSessionClient.ended(task) { await remoteClient.disconnect() }
    return try result.get()
  }

  private func launch(projectID: String, projectName: String, prompt: String) async throws -> String {
    let prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !prompt.isEmpty else { throw Problem.emptyPrompt }
    var draft = VoiceDraft(text: prompt, projectID: projectID)
    await voiceSessionClient.saveDraft(draft)
    let started = ContinuousClock.now
    let worktreeID: String
    do {
      @Shared(.hostConfig) var host
      @Shared(.quickWorktreeStartCommand) var startCommand
      guard host.isComplete else { throw Problem.notSetUp }
      // Siri runs this with the app in the background, where dials are suspended (#150).
      worktreeID = try await SessionLauncher(run: remoteClient.runInBackground).launch(
        .init(repositoryID: projectID, startCommand: startCommand, prompt: prompt), on: host)
    } catch {
      let problem = Self.problem(error, projectName: projectName)
      draft.problem = problem.localizedDescription
      await voiceSessionClient.saveDraft(draft)
      activityRecorder(
        "voice_session", outcome: .failed, duration: started.duration(to: .now), message: error.localizedDescription)
      throw problem
    }
    await voiceSessionClient.saveDraft(nil)
    activityRecorder("voice_session", outcome: .ok, duration: started.duration(to: .now))
    return worktreeID
  }

  static func problem(_ error: any Error, projectName: String) -> Problem {
    if let problem = error as? Problem { return problem }
    if let failure = error as? SessionLauncher.Failure, case .start = failure.stage {
      return .worktreeOnly(project: projectName, failure.localizedDescription)
    }
    return .notStarted(error.localizedDescription)
  }
}
