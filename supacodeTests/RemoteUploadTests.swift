import Foundation
import SupacodeRemoteKit
import Testing

/// Fork (remote upload): the prompt the phone types for attached files, and
/// the command lines it uploads them with.
struct RemoteUploadTests {
  static let photo = "/Users/me/.supacode/remote-inbox/0E6A0C0B-0000-4000-8000-000000000001/photo.jpg"
  static let pdf = "/Users/me/.supacode/remote-inbox/0E6A0C0B-0000-4000-8000-000000000001/spec.pdf"

  @Test func promptListsThePathsUnderTheTextAndParsesBack() {
    let prompt = RemoteUpload.prompt(text: "  What is in these?\n", paths: [Self.photo, Self.pdf])
    #expect(prompt == "What is in these?\n\nAttached files:\n\(Self.photo)\n\(Self.pdf)")
    let parsed = RemoteUpload.parse(prompt)
    #expect(parsed.text == "What is in these?")
    #expect(parsed.paths == [Self.photo, Self.pdf])
  }

  @Test func filesAloneStillMakeAPromptThatIsNotJustAPath() {
    let prompt = RemoteUpload.prompt(text: "", paths: [Self.photo])
    #expect(prompt == "Attached files:\n\(Self.photo)")
    let parsed = RemoteUpload.parse(prompt)
    #expect(parsed.text.isEmpty)
    #expect(parsed.paths == [Self.photo])
  }

  @Test func aPromptWithoutUploadsComesBackWhole() {
    #expect(RemoteUpload.prompt(text: " hi ", paths: []) == "hi")
    for prompt in ["hi", "Attached files:", "Attached files:\n/etc/passwd", "Attached files:\nnot a path"] {
      let parsed = RemoteUpload.parse(prompt)
      #expect(parsed.text == prompt)
      #expect(parsed.paths.isEmpty)
    }
  }

  @Test func namesBecomeOneVisibleComponentWithoutSpaces() {
    #expect(RemoteUpload.safeName("IMG 0042.HEIC") == "IMG_0042.HEIC")
    #expect(RemoteUpload.safeName("../../.evil name.sh") == "evil_name.sh")
    #expect(RemoteUpload.safeName("--abort") == "abort")
    #expect(RemoteUpload.safeName("") == "file")
    #expect(RemoteUpload.safeName("...") == "file")
    #expect(RemoteUpload.safeName(String(repeating: "a", count: 200) + ".pdf").count == 84)
  }

  @Test func uploadCommandLinesQuoteEveryWord() {
    let builder = RemoteCommandBuilder(cliPath: "supacode")
    #expect(
      builder.upload(surfaceID: "S1", name: "it's.png", offset: 96, total: 200, base64: "aGk=")
        == "'supacode' 'remote' 'upload' '--surface' 'S1' '--name' 'it'\\''s.png' '--offset' '96' '--total' '200'"
        + " '--data' 'aGk='")
    #expect(
      builder.uploadAbort(surfaceID: "S1", name: "a.png")
        == "'supacode' 'remote' 'upload' '--surface' 'S1' '--name' 'a.png' '--abort'")
  }
}
