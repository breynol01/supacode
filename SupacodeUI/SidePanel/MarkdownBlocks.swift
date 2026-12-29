import Foundation
import SwiftUI

/// Fork (shared Claude panel): block-level Markdown for the panel's plan.
/// SwiftUI's `Text` only renders inline Markdown, so headings, lists, task
/// boxes and code arrive as literal `#` and `-`. This splits the text into
/// blocks; each block's own text still goes through inline Markdown (bold,
/// code, links). Shared, so the Mac inspector and the phone draw it alike.
public enum MarkdownBlock: Equatable, Sendable {
  case heading(level: Int, text: String)
  case paragraph(String)
  /// `number` is "1." for an ordered item, nil for a bullet. `checked` is set
  /// for a task item (`- [ ]`, `1. [x]`).
  case listItem(indent: Int, number: String?, checked: Bool?, text: String)
  /// A fenced code block, or a table kept as its rows.
  case code(String)
  case rule

  /// Splits `text` into blocks. A leading heading equal to `droppingTitle` is
  /// left out: the panel already shows it as the plan's title.
  public static func parse(_ text: String, droppingTitle title: String? = nil) -> [MarkdownBlock] {
    var blocks: [MarkdownBlock] = []
    var paragraph: [String] = []
    var fence: [String]?
    var table: [String] = []

    func flushParagraph() {
      if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: " "))) }
      paragraph = []
    }
    func flushTable() {
      if !table.isEmpty { blocks.append(.code(table.joined(separator: "\n"))) }
      table = []
    }

    for rawLine in text.components(separatedBy: .newlines) {
      if var lines = fence {
        if rawLine.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
          blocks.append(.code(lines.joined(separator: "\n")))
          fence = nil
        } else {
          lines.append(rawLine)
          fence = lines
        }
        continue
      }
      let line = rawLine.trimmingCharacters(in: .whitespaces)
      if line.hasPrefix("|") {
        flushParagraph()
        // The |---|---| separator row adds nothing in monospace.
        if !line.allSatisfy({ "|-: ".contains($0) }) { table.append(line) }
        continue
      }
      flushTable()
      if line.isEmpty {
        flushParagraph()
      } else if line.hasPrefix("```") {
        flushParagraph()
        fence = []
      } else if let heading = Self.heading(line) {
        flushParagraph()
        blocks.append(heading)
      } else if line.count >= 3, line.allSatisfy({ $0 == "-" || $0 == "*" || $0 == "_" }) {
        flushParagraph()
        blocks.append(.rule)
      } else if let item = Self.listItem(rawLine) {
        flushParagraph()
        blocks.append(item)
      } else if case .listItem(let indent, let number, let checked, let text) = blocks.last, paragraph.isEmpty,
        rawLine.first == " "
      {
        // An indented continuation line belongs to the item above it.
        blocks[blocks.count - 1] = .listItem(indent: indent, number: number, checked: checked, text: text + " " + line)
      } else {
        paragraph.append(line)
      }
    }
    if let fence { blocks.append(.code(fence.joined(separator: "\n"))) }
    flushParagraph()
    flushTable()

    if let title, case .heading(_, let text) = blocks.first, text == title {
      blocks.removeFirst()
    }
    return blocks
  }

  private static func heading(_ line: String) -> MarkdownBlock? {
    let hashes = line.prefix { $0 == "#" }.count
    guard (1...6).contains(hashes) else { return nil }
    let rest = line.dropFirst(hashes)
    guard rest.first == " " else { return nil }
    return .heading(level: hashes, text: rest.trimmingCharacters(in: .whitespaces))
  }

  private static func listItem(_ rawLine: String) -> MarkdownBlock? {
    let leading = rawLine.prefix { $0 == " " || $0 == "\t" }
    let indent = leading.reduce(0) { $0 + ($1 == "\t" ? 2 : 1) } / 2
    var rest = Substring(rawLine.dropFirst(leading.count))
    var number: String?
    if let marker = rest.first, "-*+".contains(marker), rest.dropFirst().first == " " {
      rest = rest.dropFirst(2)
    } else {
      let digits = rest.prefix { $0.isNumber }
      guard !digits.isEmpty, digits.count <= 3 else { return nil }
      let after = rest.dropFirst(digits.count)
      guard let dot = after.first, dot == "." || dot == ")", after.dropFirst().first == " " else { return nil }
      number = "\(digits)."
      rest = after.dropFirst(2)
    }
    var checked: Bool?
    if rest.hasPrefix("[ ] ") || rest == "[ ]" {
      checked = false
      rest = rest.dropFirst(min(4, rest.count))
    } else if rest.lowercased().hasPrefix("[x] ") || rest.lowercased() == "[x]" {
      checked = true
      rest = rest.dropFirst(min(4, rest.count))
    }
    return .listItem(
      indent: indent, number: number, checked: checked, text: rest.trimmingCharacters(in: .whitespaces))
  }
}

/// Draws `MarkdownBlock`s: real headings, bullets, numbers, task boxes and
/// code, with inline Markdown inside each block.
public struct MarkdownBlocksView: View {
  let blocks: [MarkdownBlock]

  public init(_ text: String, droppingTitle title: String? = nil) {
    blocks = MarkdownBlock.parse(text, droppingTitle: title)
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
        row(block)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder
  private func row(_ block: MarkdownBlock) -> some View {
    switch block {
    case .heading(let level, let text):
      Text(Self.inline(text))
        .font(level <= 1 ? .title3.bold() : level == 2 ? .headline : .subheadline.bold())
        .padding(.top, level <= 2 ? 8 : 4)
    case .paragraph(let text):
      Text(Self.inline(text))
    case .listItem(let indent, let number, let checked, let text):
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        if let checked {
          Image(systemName: checked ? "checkmark.square.fill" : "square")
            .foregroundStyle(checked ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
            .accessibilityLabel(checked ? "Done" : "Not done")
        }
        if let number {
          Text(number).monospacedDigit().foregroundStyle(.secondary)
        } else if checked == nil {
          Text("•").foregroundStyle(.secondary)
        }
        Text(Self.inline(text))
          .foregroundStyle(checked == true ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
      }
      .padding(.leading, CGFloat(indent) * 14)
    case .code(let code):
      Text(code)
        .font(.system(.caption, design: .monospaced))
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
    case .rule:
      Divider()
    }
  }

  static func inline(_ text: String) -> AttributedString {
    (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
      ?? AttributedString(text)
  }
}
