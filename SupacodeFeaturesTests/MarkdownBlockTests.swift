import SupacodeUI
import Testing

struct MarkdownBlockTests {
  @Test func headingsListsTasksAndCodeBecomeBlocks() {
    let text = """
      # Ship it

      ## Context
      Why we do
      this at all.

      - **Replace** the split
        and keep a fallback
      1. [x] one
      2. [ ] two
        - nested
      ```
      let x = 1
      ```
      | A | B |
      |---|---|
      | 1 | 2 |
      ---
      """
    #expect(
      MarkdownBlock.parse(text, droppingTitle: "Ship it") == [
        .heading(level: 2, text: "Context"),
        .paragraph("Why we do this at all."),
        .listItem(indent: 0, number: nil, checked: nil, text: "**Replace** the split and keep a fallback"),
        .listItem(indent: 0, number: "1.", checked: true, text: "one"),
        .listItem(indent: 0, number: "2.", checked: false, text: "two"),
        .listItem(indent: 1, number: nil, checked: nil, text: "nested"),
        .code("let x = 1"),
        .code("| A | B |\n| 1 | 2 |"),
        .rule,
      ])
  }

  @Test func aDifferentFirstHeadingIsKept() {
    #expect(MarkdownBlock.parse("# Other\ntext", droppingTitle: "Ship it").first == .heading(level: 1, text: "Other"))
    #expect(MarkdownBlock.parse("#hashtag not a heading") == [.paragraph("#hashtag not a heading")])
  }

  @Test func tokenCountsReadShort() {
    #expect(SidePanelContent.tokenCount(950) == "950")
    #expect(SidePanelContent.tokenCount(90_000) == "90k")
    #expect(SidePanelContent.tokenCount(1_000_000) == "1M")
    #expect(SidePanelContent.tokenCount(1_200_000) == "1.2M")
  }
}
