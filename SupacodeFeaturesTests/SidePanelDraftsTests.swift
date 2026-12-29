import Foundation
import SupacodeRemoteKit
import Testing

/// Fork (email drafts): the mod's `drafts` field, on the Mac and the phone.
struct SidePanelDraftsTests {
  @Test func aSnapshotWithDraftsDecodesAndOneWithoutStillDoes() throws {
    let json = """
      {"sessionId":"s","tasks":[],"drafts":[{"id":"r-12","messageId":"m1","threadId":"ff",\
      "account":"sam@work.example","to":"paula@example.com","subject":"Re: Import",\
      "snippet":"Hi Paula,","url":"https://mail.google.com/mail/?authuser=sam%40work.example#all?compose=thread-f:255%2Bmsg-a:r-12",\
      "status":"draft","createdAt":1797320124000,"sentAt":null,"error":null,"fetchedAt":1}]}
      """
    let panel = try JSONDecoder().decode(SidePanel.self, from: Data(json.utf8))
    let draft = try #require(panel.drafts?.first)
    #expect(draft.id == "r-12")
    #expect(!draft.isSent)
    #expect(draft.title == "Re: Import")
    #expect(draft.link?.absoluteString.hasSuffix("msg-a:r-12") == true)
    let old = try JSONDecoder().decode(SidePanel.self, from: Data(#"{"sessionId":"s","tasks":[]}"#.utf8))
    #expect(old.drafts == nil)
    #expect(old.listedDrafts.isEmpty)
  }

  @Test func unsentDraftsListFirstThenSentNewestFirstInEach() {
    let panel = SidePanel(drafts: [
      .init(id: "a", status: "sent", sentAt: 1),
      .init(id: "b", status: "draft"),
      .init(id: "c", status: "sent", sentAt: 2),
      .init(id: "d", status: "draft"),
    ])
    #expect(panel.listedDrafts.map(\.id) == ["d", "b", "c", "a"])
  }

  @Test func aDraftWithoutALinkOpensItsAccountsDrafts() {
    let draft = SidePanel.EmailDraft(id: "r1", account: "a@b.c")
    #expect(draft.link?.absoluteString == "https://mail.google.com/mail/?authuser=a%40b%2Ec#drafts")
    #expect(SidePanel.EmailDraft(id: "r1", subject: "").title == "(no subject)")
    #expect(
      SidePanel.EmailDraft(id: "r1", sentAt: 1_797_320_124_000).sentDate == Date(timeIntervalSince1970: 1_797_320_124))
  }
}
