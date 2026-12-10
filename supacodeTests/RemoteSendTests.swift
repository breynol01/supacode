import Foundation
import SupacodeRemoteKit
import Testing

@testable import supacode

// Transcript fixtures are one JSON object per line, so they run long.
// swiftlint:disable line_length

/// Fork (remote send): the shared model, the phone's command line, the push
/// text and where a sent file lands in the chat.
struct RemoteSendTests {
  static func attachment(_ id: String, at createdAt: String, mime: String = "image/png") -> RemoteAttachment {
    RemoteAttachment(id: id, name: "\(id).png", mime: mime, bytes: 10, createdAt: createdAt, previewBytes: 5)
  }

  static func lines(_ text: String) throws -> [ClaudeTranscriptLine] {
    try text.split(separator: "\n").map { try JSONDecoder().decode(ClaudeTranscriptLine.self, from: Data($0.utf8)) }
  }

  static let jsonl = """
    {"type":"user","uuid":"u1","timestamp":"2026-12-05T20:00:00.000Z","message":{"role":"user","content":"Show me the grid"}}
    {"type":"assistant","uuid":"a1","timestamp":"2026-12-05T20:00:05.000Z","message":{"id":"m1","role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"description":"Screenshot Bitwig"}}]}}
    {"type":"assistant","uuid":"a2","timestamp":"2026-12-05T20:00:20.000Z","message":{"id":"m2","role":"assistant","content":[{"type":"text","text":"Sent it."}]}}
    """

  @Test func outboxReadQuotesEveryArgument() {
    let builder = RemoteCommandBuilder(cliPath: "supacode")
    #expect(
      builder.outboxRead(surfaceID: "S", id: "1-ab", variant: .preview, offset: 0, length: 4096)
        == "'supacode' 'remote' 'outbox' 'read' '--surface' 'S' '--id' '1-ab' '--variant' 'preview'"
        + " '--offset' '0' '--length' '4096'"
    )
  }

  @Test func attachmentDecodesTheCLIRecordAndItsDate() throws {
    let json =
      #"{"bytes":42,"caption":"Grid","createdAt":"2026-12-05T20:00:10.250Z","id":"1-ab","mime":"image/png","name":"grid.png","previewBytes":7}"#
    let attachment = try JSONDecoder().decode(RemoteAttachment.self, from: Data(json.utf8))
    #expect(attachment.isImage)
    #expect(attachment.size(of: .preview) == 7)
    #expect(attachment.date == Date(timeIntervalSince1970: 1_796_500_810.25))
    #expect(RemoteAttachment.parseDate("2026-12-05T20:00:10Z") == Date(timeIntervalSince1970: 1_796_500_810))
  }

  @Test func sessionResponseWithoutAttachmentsStillDecodes() throws {
    let response = try JSONDecoder().decode(ClaudeSessionResponse.self, from: Data(#"{"offset":3}"#.utf8))
    #expect(response.attachments == nil)
  }

  @Test func attachmentLandsWhereItWasSentAndKeepsToolIndexes() throws {
    var transcript = ClaudeTranscript()
    transcript.append(try Self.lines(Self.jsonl))
    // Sent between the screenshot call and the reply.
    transcript.merge([Self.attachment("1-ab", at: "2026-12-05T20:00:10.000Z")])
    #expect(transcript.items.map(\.id) == ["u1", "t1", "attachment-1-ab", "a2"])
    // The tool result arrives after the insert and still finds its call.
    transcript.append(
      try Self.lines(
        #"{"type":"user","uuid":"u2","timestamp":"2026-12-05T20:00:21.000Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"ok"}]}}"#
      ))
    guard case .tool(let call) = transcript.items[1] else {
      Issue.record("expected the tool call at index 1")
      return
    }
    #expect(call.status == .succeeded)
    #expect(call.result == "ok")
  }

  @Test func mergeIsIdempotentAndNewOrUndatedFilesGoLast() throws {
    var transcript = ClaudeTranscript()
    transcript.append(try Self.lines(Self.jsonl))
    let late = Self.attachment("2-cd", at: "2026-12-05T21:00:00.000Z")
    let undated = Self.attachment("3-ef", at: "not a date")
    let early = Self.attachment("4-aa", at: "2026-12-05T19:00:00.000Z")
    transcript.merge([late, undated, early])
    transcript.merge([late, undated, early])
    #expect(
      transcript.items.map(\.id) == ["attachment-4-aa", "u1", "t1", "a2", "attachment-2-cd", "attachment-3-ef"])
  }

  @Test func pushNamesTheAgentAndCaption() {
    let surfaceID = UUID()
    let photo = RemotePushClient.alert(
      for: RemotePushClient.AttachmentSent(
        surfaceID: surfaceID, name: "grid.png", mime: "image/png", caption: "Tape Color grid",
        agentName: "Claude", worktreeID: "wt", worktreeName: "rc20grid"))
    #expect(photo.title == "rc20grid")
    #expect(photo.body == "Claude sent a photo: Tape Color grid")
    #expect(photo.payload == RemotePushPayload(kind: .notification, worktreeID: "wt", surfaceID: surfaceID.uuidString))

    let file = RemotePushClient.alert(
      for: RemotePushClient.AttachmentSent(
        surfaceID: surfaceID, name: "spec.pdf", mime: "application/pdf", caption: nil,
        agentName: nil, worktreeID: nil, worktreeName: nil))
    #expect(file.title == "Supacode")
    #expect(file.body == "Your Mac sent “spec.pdf”.")
  }
}

// swiftlint:enable line_length
