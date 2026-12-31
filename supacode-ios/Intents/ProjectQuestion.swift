import Dependencies
import Foundation
import Sharing

/// Fork (remote voice): remembers that `StartSessionIntent` just asked which
/// project was meant. Siri doesn't resume the action with the answer; it runs
/// it again from the start, with the chosen project. Without this, choosing
/// "acme" over "acme-website" would ask the same question forever.
struct ProjectQuestion {
  static let answerWindow: TimeInterval = 90
  private static let choicesKey = "projectQuestionChoices"
  private static let dateKey = "projectQuestionDate"

  @Dependency(\.defaultAppStorage) private var storage
  @Dependency(\.date.now) private var now

  func asked(_ projectIDs: [String]) {
    storage.set(projectIDs, forKey: Self.choicesKey)
    storage.set(now, forKey: Self.dateKey)
  }

  /// Whether this project answers the question. Forgets the question, so the
  /// next request with the same name asks again.
  func isAnswered(by projectID: String) -> Bool {
    let choices = storage.stringArray(forKey: Self.choicesKey) ?? []
    let date = storage.object(forKey: Self.dateKey) as? Date
    forget()
    guard let date, choices.contains(projectID) else { return false }
    return (0...Self.answerWindow).contains(now.timeIntervalSince(date))
  }

  func forget() {
    storage.removeObject(forKey: Self.choicesKey)
    storage.removeObject(forKey: Self.dateKey)
  }
}
