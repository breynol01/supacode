import Foundation

/// Fork (remote upload): a file the phone sends to a Claude tab on the Mac,
/// the reverse of `RemoteAttachment`.
///
/// `supacode remote upload` writes it to the tab's inbox,
/// `~/.supacode/remote-inbox/<surface>/`, and prints its path. The phone lists
/// the paths under the prompt it types, so Claude Code reads the files like
/// ones dragged into the terminal, and draws them as cards when the transcript
/// echoes the prompt back.
public enum RemoteUpload {
  /// Mirrors the CLI's inbox directory, relative to the home directory.
  public static let directory = ".supacode/remote-inbox"
  /// The CLI refuses larger files, as `remote send` does.
  public static let maxBytes = RemoteAttachment.maxBytes
  /// Raw bytes per command. A chunk travels base64-encoded inside the command
  /// line, and sshd drops any packet over 256 KB.
  public static let chunkSize = 96 * 1024
  /// Photos are scaled down to this on their longest side before sending.
  public static let photoMaxPixels = 2048

  /// Heads the list of paths in a prompt. It also keeps a lone image path from
  /// being the whole paste, which Claude Code would swallow as `[Image #1]`
  /// and the transcript would never echo back.
  static let marker = "Attached files:"

  /// One visible path component with no spaces, so the path survives a prompt
  /// unquoted. The CLI's `RemoteInbox.safeName` mirrors this.
  public static func safeName(_ name: String) -> String {
    let last = name.split(separator: "/").last.map(String.init) ?? ""
    let mapped = String(last.map { $0.isLetter || $0.isNumber || "._-".contains($0) ? $0 : "_" })
    let visible = String(mapped.drop { $0 == "." || $0 == "-" })
    guard !visible.isEmpty else { return "file" }
    let ext = (visible as NSString).pathExtension
    let stem = String((visible as NSString).deletingPathExtension.prefix(80))
    return ext.isEmpty || stem.isEmpty ? String(visible.prefix(80)) : "\(stem).\(ext.prefix(16))"
  }

  /// The prompt to type: `text`, then the uploaded files' paths on the Mac.
  public static func prompt(text: String, paths: [String]) -> String {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !paths.isEmpty else { return text }
    let list = ([marker] + paths).joined(separator: "\n")
    return text.isEmpty ? list : text + "\n\n" + list
  }

  /// Splits a prompt built by `prompt(text:paths:)` back into its text and
  /// inbox paths. Any other prompt comes back whole, with no paths.
  public static func parse(_ prompt: String) -> (text: String, paths: [String]) {
    let lines = prompt.components(separatedBy: "\n")
    guard let index = lines.lastIndex(of: marker) else { return (prompt, []) }
    let paths = lines[(index + 1)...].filter { !$0.isEmpty }
    guard !paths.isEmpty, paths.allSatisfy({ $0.hasPrefix("/") && $0.contains("/\(directory)/") }) else {
      return (prompt, [])
    }
    let text = lines[..<index].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    return (text, Array(paths))
  }
}
