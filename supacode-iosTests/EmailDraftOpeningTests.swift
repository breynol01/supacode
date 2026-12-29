import Foundation
import SupacodeUI
import Testing

@testable import SupacodeRemote

/// Fork (email drafts): the phone's draft targets.
struct EmailDraftOpeningTests {
  @Test func safariGetsItsOwnSchemeSoGmailCannotClaimTheLink() throws {
    let url = try #require(
      URL(string: "https://mail.google.com/mail/?authuser=a%40b.c#all?compose=thread-f:1%2Bmsg-a:r-1"))
    #expect(
      EmailDraftOpenTarget.safariURL(url)?.absoluteString
        == "x-safari-https://mail.google.com/mail/?authuser=a%40b.c#all?compose=thread-f:1%2Bmsg-a:r-1")
    #expect(EmailDraftOpenTarget.safariURL(try #require(URL(string: "googlegmail://"))) == nil)
  }

  @Test func everyTargetRoundTripsThroughItsStoredValue() {
    for target in EmailDraftOpenTarget.allCases {
      #expect(EmailDraftOpenTarget(rawValue: target.target.id) == target)
    }
    #expect(EmailDraftOpenTarget.allCases.first == .safari)
  }

  @Test func browsersOpenMobileGmailDraftsForTheAccount() {
    #expect(
      EmailDraftOpenTarget.draftsURL(account: "a@b.c").absoluteString
        == "https://mail.google.com/mail/mu/mp/?authuser=a@b.c#tl/Drafts")
    #expect(
      EmailDraftOpenTarget.draftsURL(account: nil).absoluteString == "https://mail.google.com/mail/mu/mp/#tl/Drafts")
  }
}
