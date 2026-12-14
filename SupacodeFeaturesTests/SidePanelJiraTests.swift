import Foundation
import SupacodeRemoteKit
import SupacodeUI
import Testing

/// Fork (shared Claude panel): the mod's `jira` field, on the Mac and the phone.
struct SidePanelJiraTests {
  @Test func aSnapshotWithJiraDecodesAndOneWithoutStillDoes() throws {
    let json = """
      {"sessionId":"s","tasks":[],"jira":[{"key":"REL-7",\
      "url":"https://alternativepartners.atlassian.net/browse/REL-7",\
      "source":"prompt","summary":"Fix","status":"In Progress","statusCategory":"indeterminate","priority":"High",\
      "due":"2026-12-20","assignee":"Ben","error":null,"fetchedAt":1}]}
      """
    let panel = try JSONDecoder().decode(SidePanel.self, from: Data(json.utf8))
    let issue = try #require(panel.jira?.first)
    #expect(issue.id == "REL-7")
    #expect(issue.status == "In Progress")
    #expect(issue.link?.absoluteString == "https://alternativepartners.atlassian.net/browse/REL-7")
    let old = try JSONDecoder().decode(SidePanel.self, from: Data(#"{"sessionId":"s","tasks":[]}"#.utf8))
    #expect(old.jira == nil)
  }

  @Test func aKeyWithoutAURLStillLinksToItsJiraPage() {
    #expect(
      SidePanel.JiraIssue(key: "REL-9").link?.absoluteString
        == "https://alternativepartners.atlassian.net/browse/REL-9")
  }

  @Test func overdueIsBeforeTodayAndNeverForDoneIssues() throws {
    let calendar = Calendar.current
    let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 15)))
    #expect(SidePanel.JiraIssue(key: "A-1", due: "2026-12-10").isOverdue(now: now))
    #expect(!SidePanel.JiraIssue(key: "A-1", due: "2026-12-11").isOverdue(now: now))
    #expect(!SidePanel.JiraIssue(key: "A-1", statusCategory: "done", due: "2026-12-01").isOverdue(now: now))
    #expect(!SidePanel.JiraIssue(key: "A-1").isOverdue(now: now))
    #expect(SidePanel.JiraIssue(key: "A-1", due: "garbage").dueDate == nil)
  }

  // `jiraTone` is main-actor isolated (a SwiftUI view's static), and the iOS test
  // target's strict concurrency refuses its non-Sendable result off the main actor.
  @MainActor
  @Test func statusCategoriesMapToTones() {
    #expect(SidePanelContent.jiraTone("done") == .done)
    #expect(SidePanelContent.jiraTone("indeterminate") == .inProgress)
    #expect(SidePanelContent.jiraTone("new") == .todo)
    #expect(SidePanelContent.jiraTone(nil) == .todo)
  }
}
