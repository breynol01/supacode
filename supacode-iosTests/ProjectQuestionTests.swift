import Dependencies
import Foundation
import Sharing
import Testing

@testable import SupacodeRemote

/// Fork (remote voice): Siri runs the action again to deliver the answer to
/// "which project?", so the action must know the answer from a new request.
struct ProjectQuestionTests {
  let start = Date(timeIntervalSince1970: 1_000)

  private func at<Value>(_ seconds: TimeInterval, _ work: (ProjectQuestion) -> Value) -> Value {
    withDependencies { $0.date.now = start.addingTimeInterval(seconds) } operation: { work(ProjectQuestion()) }
  }

  @Test func aChoiceJustOfferedIsAnAnswerOnce() {
    withDependencies { $0.defaultAppStorage = .inMemory } operation: {
      #expect(!at(0) { $0.isAnswered(by: "acme") })
      at(0) { $0.asked(["acme", "acme-website"]) }
      #expect(at(5) { $0.isAnswered(by: "acme") })
      #expect(!at(6) { $0.isAnswered(by: "acme") }, "the next request asks again")
    }
  }

  @Test func anotherProjectOrALateReplyIsANewRequest() {
    withDependencies { $0.defaultAppStorage = .inMemory } operation: {
      at(0) { $0.asked(["acme", "acme-website"]) }
      #expect(!at(5) { $0.isAnswered(by: "orchard") })
      at(10) { $0.asked(["acme", "acme-website"]) }
      #expect(!at(10 + ProjectQuestion.answerWindow + 1) { $0.isAnswered(by: "acme") })
    }
  }
}
