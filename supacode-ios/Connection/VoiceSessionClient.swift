import Dependencies
import Foundation
import SupacodeRemoteKit

/// Fork (remote voice): a spoken prompt kept on the phone until its session starts.
struct VoiceDraft: Codable, Equatable, Sendable {
  var text: String
  var projectID: String?
  /// Why the last attempt didn't start.
  var problem: String?
}

/// Fork (remote voice): what Siri and the voice screen keep on this phone.
struct VoiceSessionClient: Sendable {
  /// The projects of the last snapshot, so a name resolves without the Mac.
  var projects: @Sendable () async -> [RemoteProject]
  var saveProjects: @Sendable (_ projects: [RemoteProject]) async -> Void
  var draft: @Sendable () async -> VoiceDraft?
  /// Nil removes the draft.
  var saveDraft: @Sendable (_ draft: VoiceDraft?) async -> Void
}

extension VoiceSessionClient: DependencyKey {
  static let liveValue = VoiceSessionClient(
    projects: { RemoteWidgetStore.appGroup()?.read([RemoteProject].self, from: .projects) ?? [] },
    saveProjects: { _ = try? RemoteWidgetStore.appGroup()?.write($0, to: .projects) },
    draft: { RemoteWidgetStore.appGroup()?.read(VoiceDraft.self, from: .voiceDraft) },
    saveDraft: { draft in
      guard let store = RemoteWidgetStore.appGroup() else { return }
      if let draft { _ = try? store.write(draft, to: .voiceDraft) } else { store.remove(.voiceDraft) }
    }
  )

  static let testValue = VoiceSessionClient(
    projects: { [] }, saveProjects: { _ in }, draft: { nil }, saveDraft: { _ in })
}

extension DependencyValues {
  var voiceSessionClient: VoiceSessionClient {
    get { self[VoiceSessionClient.self] }
    set { self[VoiceSessionClient.self] = newValue }
  }
}
