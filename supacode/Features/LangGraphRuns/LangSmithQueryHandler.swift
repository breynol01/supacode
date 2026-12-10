import ComposableArchitecture
import Foundation
import SupacodeFeatures

/// Fork (LangGraph runs): `supacode langsmith set-key` hands the key to the app
/// over the socket. The app checks it against LangSmith and stores it itself,
/// so the Keychain item is the app's own and macOS never prompts for it.
@MainActor
enum LangSmithQueryHandler {
  static let setKey = "langSmithSetKey"
  static let keyParam = "key"

  static func handles(_ resource: String) -> Bool { resource == setKey }

  static func handle(params: [String: String], clientFD: Int32, store: StoreOf<AppFeature>) {
    let key = params[keyParam]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let client = LangSmithClient.liveValue
    guard !key.isEmpty else {
      store.send(.langGraphRuns(.forgetKeyTapped))
      AgentHookSocketServer.sendCommandResponse(clientFD: clientFD, ok: true)
      return
    }
    Task {
      do {
        try client.saveAPIKey(key)
        let projects = try await client.projects()
        store.send(.langGraphRuns(.keySaved(.success(projects))))
        AgentHookSocketServer.sendCommandResponse(clientFD: clientFD, ok: true)
      } catch {
        try? client.saveAPIKey(nil)
        AgentHookSocketServer.sendCommandResponse(
          clientFD: clientFD, ok: false, error: error.localizedDescription)
      }
    }
  }
}
