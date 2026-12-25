import ComposableArchitecture
import SupacodeRemoteKit
import SwiftUI
import UniformTypeIdentifiers

/// Chat with a Claude Code session on the Mac: one page of the worktree
/// pager, which owns the navigation bar (title, Done, Terminal).
struct ClaudeChatContent: View {
  @Bindable var store: StoreOf<ClaudeChatFeature>
  @State private var isNearBottom = true
  @State private var confirmClear = false
  /// Fork (remote upload): plain state, since the composer is a UIKit text view.
  @State private var composerFocused = false
  /// The chat's visible height, to cap the choice card so its Submit button stays on screen.
  @State private var viewHeight: CGFloat = 800
  /// Fork (remote upload): a drag is over the chat.
  @State private var isDropTargeted = false
  /// Fork (quick worktree): the one-time keyboard for a just-started Claude.
  @State private var didAutoFocus = false

  var body: some View {
    Group {
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 14) {
            if store.hasLoaded, store.transcript.items.isEmpty, store.pendingPrompt == nil {
              ContentUnavailableView(
                "No messages yet",
                systemImage: "bubble.left.and.text.bubble.right",
                description: Text(
                  store.sessionID == nil ? "No Claude Code session found in this tab." : "Send a message to start.")
              )
            }
            ForEach(store.transcript.items) { item in
              if case .attachment(let attachment) = item {
                AttachmentCard(
                  attachment: attachment,
                  preview: store.previews[attachment.id],
                  isOpening: store.openingAttachments.contains(attachment.id),
                  open: { store.send(.attachmentTapped(attachment.id)) }
                )
                .onAppear { store.send(.attachmentAppeared(attachment.id)) }
              } else if case .user(_, let text) = item {
                userPrompt(text)
              } else {
                ChatRow(item: item)
              }
            }
            if let pending = store.pendingPrompt {
              userPrompt(pending).opacity(0.5)
            }
            Color.clear.frame(height: 1).id(Self.bottomID)
          }
          .padding(.horizontal)
          .padding(.top, 8)
        }
        .defaultScrollAnchor(.bottom)
        .scrollDismissesKeyboard(.interactively)
        .onScrollGeometryChange(for: Bool.self) { geometry in
          geometry.visibleRect.maxY >= geometry.contentSize.height - 120
        } action: { _, nearBottom in
          isNearBottom = nearBottom
        }
        .onChange(of: store.transcript.items.count) {
          if isNearBottom { withAnimation { proxy.scrollTo(Self.bottomID, anchor: .bottom) } }
        }
        .overlay(alignment: .bottomTrailing) {
          if !isNearBottom {
            Button("Latest", systemImage: "arrow.down") {
              withAnimation { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.glass)
            .padding()
          }
        }
        .overlay {
          if !store.hasLoaded { ProgressView("Loading session…") }
        }
      }
      .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
      // Fork (remote upload): drop files or images anywhere on the chat (iPad).
      .onDrop(of: [.item], isTargeted: $isDropTargeted) { providers in
        guard !store.isAsking, AttachmentIntake.canAccept(providers) else { return false }
        Task {
          let loaded = await AttachmentIntake.sources(from: providers)
          attach(loaded.sources, failure: loaded.failure)
        }
        return true
      }
      .overlay {
        if isDropTargeted, !store.isAsking {
          RoundedRectangle(cornerRadius: 18)
            .strokeBorder(.tint, style: StrokeStyle(lineWidth: 2, dash: [8]))
            .padding(6)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
      }
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewHeight = $0 }
      .onAppear {
        guard store.focusComposerOnAppear, !didAutoFocus else { return }
        didAutoFocus = true
        composerFocused = true
      }
      .onChange(of: store.screen.choices.isEmpty) { _, noQuestion in
        // A question needs taps, not typing; the keyboard would squeeze the card.
        if !noQuestion, store.freeTextChoice == nil { composerFocused = false }
      }
      .fullScreenCover(item: $store.viewer) { viewer in
        AttachmentViewerScreen(viewer: viewer)
      }
      .sheet(isPresented: $store.isShowingPlan) {
        PlanSheet(plan: store.plan ?? "", choices: store.screen.choices, choose: choose)
      }
      .confirmationDialog("Clear the conversation?", isPresented: $confirmClear, titleVisibility: .visible) {
        Button("Clear", role: .destructive) { store.send(.slashCommand("/clear")) }
      } message: {
        Text("Runs /clear in Claude Code on the Mac. The session starts over.")
      }
    }
    .task { await store.send(.task).finish() }
  }

  static let bottomID = "bottom"

  @ViewBuilder
  private var bottomBar: some View {
    VStack(spacing: 8) {
      if store.isSessionMissing, !store.transcript.items.isEmpty {
        Label("Claude Code isn't running in this tab anymore.", systemImage: "moon.zzz")
          .font(.caption)
          .foregroundStyle(.secondary)
          .accessibilityIdentifier("claude-session-missing")
      }
      if let error = store.error {
        Label(error, systemImage: "exclamationmark.triangle")
          .font(.caption)
          .foregroundStyle(.red)
          .lineLimit(2)
      }
      if let attachmentError = store.attachmentError {
        Label(attachmentError, systemImage: "exclamationmark.triangle")
          .font(.caption)
          .foregroundStyle(.red)
          .lineLimit(3)
          .accessibilityIdentifier("attachment-error")
      }
      if !store.screen.choices.isEmpty {
        ChoiceCard(
          screen: store.screen,
          freeTextChoice: store.freeTextChoice,
          reviewPlan: store.plan == nil ? nil : { store.isShowingPlan = true },
          choose: choose,
          submitMultiSelect: { store.send(.multiSelectSubmitTapped) },
          isSubmitting: store.isSubmittingMultiSelect,
          maxChoicesHeight: max(160, viewHeight * 0.4)
        )
      }
      busyRow
      if !store.outgoing.isEmpty || store.preparingCount > 0 {
        AttachmentChipRow(
          chips: store.outgoing.elements,
          preparingCount: store.preparingCount,
          isUploading: store.isUploading,
          remove: { store.send(.chipRemoveTapped($0)) }
        )
      }
      HStack(alignment: .bottom, spacing: 8) {
        AttachMenu(
          attach: { attach($0, failure: nil) },
          pasteText: { store.draft += $0 },
          fail: { store.send(.attachmentPickFailed($0)) }
        )
        .disabled(store.isAsking || store.isUploading)
        optionsMenu
        ComposerTextView(
          text: $store.draft,
          isFocused: $composerFocused,
          placeholder: composerPlaceholder,
          pasteAttachments: pasteAttachments
        )
        .overlay(alignment: .topLeading) {
          if store.draft.isEmpty {
            Text(composerPlaceholder)
              .foregroundStyle(.tertiary)
              .lineLimit(1)
              .allowsHitTesting(false)
              .accessibilityHidden(true)
          }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        // The whole pill takes focus, not only the text's own hit area: on a
        // wide iPad a tap in the middle of the pill missed the field (#29).
        .contentShape(.rect(cornerRadius: 22))
        .simultaneousGesture(TapGesture().onEnded { composerFocused = true })
        Button("Send", systemImage: "arrow.up") { store.send(.sendTapped) }
          .labelStyle(.iconOnly)
          .font(.title3.weight(.semibold))
          .frame(width: 44, height: 44)
          .buttonStyle(.glassProminent)
          .disabled(!store.canSend)
          .accessibilityIdentifier("claude-send")
      }
    }
    .padding(.horizontal)
    .padding(.vertical, 8)
  }

  /// A screenshot pasted into the text box becomes an attachment.
  private func pasteAttachments(_ providers: [NSItemProvider]) {
    guard !store.isAsking, !store.isUploading else { return }
    Task {
      let loaded = await AttachmentIntake.sources(from: providers)
      let failure = loaded.failure ?? (loaded.sources.isEmpty ? "Couldn't paste that image." : nil)
      attach(loaded.sources, failure: failure)
    }
  }

  private func attach(_ sources: [AttachmentSource], failure: String?) {
    if !sources.isEmpty { store.send(.attachmentsPicked(sources)) }
    if let failure { store.send(.attachmentPickFailed(failure)) }
  }

  /// A prompt's bubble, with any files it carried as cards above it.
  @ViewBuilder
  private func userPrompt(_ prompt: String) -> some View {
    let parsed = RemoteUpload.parse(prompt)
    if parsed.paths.isEmpty {
      UserBubble(text: prompt)
    } else {
      VStack(alignment: .trailing, spacing: 8) {
        SentAttachmentCards(paths: parsed.paths, surfaceID: store.surfaceID) { store.viewer = $0 }
        if !parsed.text.isEmpty { UserBubble(text: parsed.text) }
      }
    }
  }

  private var composerPlaceholder: String {
    if let number = store.freeTextChoice, let choice = store.screen.choices.first(where: { $0.number == number }) {
      return choice.label
    }
    return store.isAsking ? "Answer Claude's question first" : "Message Claude"
  }

  private func choose(_ choice: ClaudeScreen.Choice) {
    store.send(.choiceTapped(choice.number))
    if choice.isFreeText { composerFocused = true }
  }

  /// While Claude is busy: its live status line, then Stop. One row, so a
  /// long status line truncates instead of running under the pill (#95).
  @ViewBuilder
  private var busyRow: some View {
    if store.isBusy {
      HStack(spacing: 8) {
        WorkingIndicator(activity: store.screen.activity)
          .layoutPriority(-1)
        Spacer(minLength: 0)
        Button {
          store.send(.keyTapped(.esc))
        } label: {
          Pill(title: "Stop", systemImage: "stop.fill", tint: .red)
        }
        .accessibilityIdentifier("pill-stop")
      }
    }
  }

  /// Mode, model, compact and clear behind one button.
  private var optionsMenu: some View {
    Menu {
      Menu {
        ForEach(ClaudeMode.allCases, id: \.self) { mode in
          Button {
            store.send(.modeSelected(mode))
          } label: {
            if mode == store.mode { Label(mode.label, systemImage: "checkmark") } else { Text(mode.label) }
          }
          .accessibilityIdentifier("chat-options-mode-\(mode.rawValue)")
        }
      } label: {
        Label(store.isSwitchingMode ? "Switching…" : "Mode", systemImage: Self.icon(for: store.mode))
      }
      .disabled(store.isSwitchingMode)
      .accessibilityIdentifier("chat-options-mode")

      Menu {
        ForEach(Self.models, id: \.self) { model in
          Button {
            store.send(.slashCommand("/model \(model)"))
          } label: {
            if store.transcript.model?.contains(model) == true {
              Label(model.capitalized, systemImage: "checkmark")
            } else {
              Text(model.capitalized)
            }
          }
          .accessibilityIdentifier("chat-options-model-\(model)")
        }
      } label: {
        Label("Model", systemImage: "cpu")
      }
      .accessibilityIdentifier("chat-options-model")

      Button("Compact", systemImage: "rectangle.compress.vertical") { store.send(.slashCommand("/compact")) }
        .accessibilityIdentifier("chat-options-compact")
      Button("Clear…", systemImage: "eraser", role: .destructive) { confirmClear = true }
        .accessibilityIdentifier("chat-options-clear")
    } label: {
      Image(systemName: Self.icon(for: store.mode))
        .font(.title3.weight(.semibold))
        .frame(width: 44, height: 44)
        .contentShape(.circle)
        .glassEffect(.regular.interactive(), in: .circle)
    }
    .buttonStyle(.plain)
    .disabled(store.isAsking)
    .help("Chat options: mode, model, compact and clear")
    .accessibilityLabel("Chat options")
    .accessibilityValue(store.isSwitchingMode ? "Switching…" : (store.mode?.label ?? ""))
    .accessibilityIdentifier("chat-options")
  }

  static let models = ["opus", "sonnet", "haiku"]

  static func icon(for mode: ClaudeMode?) -> String {
    switch mode {
    case .manual: "hand.raised"
    case .acceptEdits: "pencil.and.list.clipboard"
    case .plan: "list.bullet.clipboard"
    case .auto: "sparkles"
    case .bypass: "bolt.fill"
    case nil: "slider.horizontal.3"
    }
  }
}

// MARK: - Rows.

private struct ChatRow: View {
  let item: ClaudeChatItem

  var body: some View {
    switch item {
    case .user:
      // Drawn by `userPrompt`, which needs the store.
      EmptyView()
    case .assistant(_, let text):
      MarkdownBlocks(text: text)
        .frame(maxWidth: .infinity, alignment: .leading)
    case .tool(let call):
      ToolRow(call: call)
    case .note(_, let text):
      Text(text)
        .font(.caption.monospaced())
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
    case .compacted:
      HStack {
        VStack { Divider() }
        Text("Conversation compacted").font(.caption).foregroundStyle(.secondary).fixedSize()
        VStack { Divider() }
      }
    case .attachment:
      // Drawn by `AttachmentCard`, which needs the store.
      EmptyView()
    }
  }
}

private struct UserBubble: View {
  let text: String

  var body: some View {
    Text(text)
      .textSelection(.enabled)
      .padding(.horizontal, 14)
      .padding(.vertical, 10)
      .background(Color.accentColor.opacity(0.18), in: .rect(cornerRadius: 18))
      .frame(maxWidth: .infinity, alignment: .trailing)
      .padding(.leading, 48)
  }
}

/// A reply's Markdown, block by block (see `ChatMarkdown`).
private struct MarkdownBlocks: View {
  let text: String

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      ForEach(Array(ChatMarkdown.blocks(text).enumerated()), id: \.offset) { _, block in
        switch block {
        case .paragraph(let text):
          Text(Self.inline(text)).textSelection(.enabled)
        case .heading(let level, let text):
          Text(Self.inline(text))
            .font(level == 1 ? .title3.bold() : level == 2 ? .headline : .body.bold())
            .textSelection(.enabled)
        case .code(let code, let language):
          ScrollView(.horizontal) {
            Text(Self.highlighted(code, language: language))
              .font(.footnote.monospaced())
              .textSelection(.enabled)
              .padding(10)
          }
          .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
        case .quote(let text):
          Text(Self.inline(text))
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
            .padding(.leading, 12)
            .overlay(alignment: .leading) {
              Capsule().fill(.tertiary).frame(width: 3)
            }
        case .listItem(let depth, let marker, let text):
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(marker).foregroundStyle(.secondary).monospacedDigit()
            Text(Self.inline(text)).textSelection(.enabled)
          }
          .padding(.leading, CGFloat(depth) * 16)
          // Items of one list sit closer than separate blocks.
          .padding(.vertical, -3)
        case .table(let header, let rows):
          MarkdownTable(header: header, rows: rows)
        case .rule:
          Divider()
        }
      }
    }
  }

  static func inline(_ text: String) -> AttributedString {
    let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
  }

  static func highlighted(_ code: String, language: String?) -> AttributedString {
    var result = AttributedString()
    for token in ChatCodeHighlighter.tokens(code, language: language) {
      var run = AttributedString(token.text)
      switch token.kind {
      case .plain: break
      case .keyword: run.swiftUI.foregroundColor = Color.purple
      case .string: run.swiftUI.foregroundColor = Color.orange
      case .comment: run.swiftUI.foregroundColor = Color.secondary
      case .number: run.swiftUI.foregroundColor = Color.teal
      }
      result.append(run)
    }
    return result
  }
}

private struct MarkdownTable: View {
  let header: [String]
  let rows: [[String]]

  var body: some View {
    ScrollView(.horizontal) {
      Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
        GridRow {
          ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
            Text(MarkdownBlocks.inline(cell)).fontWeight(.semibold)
          }
        }
        Divider()
        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
          GridRow {
            ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
              Text(MarkdownBlocks.inline(cell))
            }
          }
        }
      }
      .font(.footnote)
      .textSelection(.enabled)
      .padding(10)
    }
    .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
  }
}

private struct ToolRow: View {
  let call: ClaudeToolCall
  @State private var isExpanded = false

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Button {
        withAnimation(.snappy) { isExpanded.toggle() }
      } label: {
        HStack(spacing: 8) {
          statusIcon.frame(width: 16)
          Text(call.name).font(.footnote.weight(.semibold).monospaced())
          Text(call.summary).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
          if !call.diff.isEmpty {
            let stat = call.diffStat
            Text("+\(stat.added)").font(.caption.monospaced()).foregroundStyle(.green)
            Text("−\(stat.removed)").font(.caption.monospaced()).foregroundStyle(.red)
          }
          Spacer(minLength: 0)
          if call.result?.isEmpty == false {
            Image(systemName: "chevron.right")
              .font(.caption2)
              .foregroundStyle(.tertiary)
              .rotationEffect(.degrees(isExpanded ? 90 : 0))
          }
        }
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      if !call.todos.isEmpty {
        TodoList(todos: call.todos)
      }
      if !call.diff.isEmpty {
        DiffView(hunks: call.diff, isTruncated: call.isDiffTruncated)
      }
      if isExpanded, let result = call.result, !result.isEmpty {
        Text(result)
          .font(.caption.monospaced())
          .foregroundStyle(
            call.status == .failed ? AnyShapeStyle(Color.red) : AnyShapeStyle(HierarchicalShapeStyle.secondary)
          )
          .textSelection(.enabled)
          .padding(8)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 8))
      }
    }
    .padding(.vertical, 4)
    .accessibilityElement(children: .combine)
  }

  @ViewBuilder
  private var statusIcon: some View {
    switch call.status {
    case .running: ProgressView().controlSize(.mini)
    case .succeeded: Image(systemName: "checkmark").font(.caption).foregroundStyle(.green)
    case .failed: Image(systemName: "xmark").font(.caption).foregroundStyle(.red)
    }
  }
}

/// `TodoWrite`'s list, as Claude Code draws it: done items struck through,
/// the one in progress bold.
private struct TodoList: View {
  let todos: [ClaudeTodo]

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      ForEach(Array(todos.enumerated()), id: \.offset) { _, todo in
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          switch todo.status {
          case .completed: Image(systemName: "checkmark.square.fill").foregroundStyle(.green)
          case .inProgress: Image(systemName: "square.dotted").foregroundStyle(.orange)
          case .pending: Image(systemName: "square").foregroundStyle(.secondary)
          }
          Text(todo.content)
            .fontWeight(todo.status == .inProgress ? .semibold : .regular)
            .strikethrough(todo.status == .completed)
            .foregroundStyle(todo.status == .completed ? .secondary : .primary)
        }
        .font(.footnote)
      }
    }
    .padding(.leading, 24)
  }
}

/// An Edit/Write change: removed lines red, added lines green.
private struct DiffView: View {
  let hunks: [ClaudeDiffHunk]
  let isTruncated: Bool

  var body: some View {
    ScrollView(.horizontal) {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(Array(hunks.enumerated()), id: \.offset) { index, hunk in
          if index > 0 {
            Text("⋯").foregroundStyle(.tertiary).padding(.horizontal, 8)
          }
          ForEach(Array(hunk.rows.enumerated()), id: \.offset) { _, row in
            HStack(alignment: .firstTextBaseline, spacing: 6) {
              if let number = row.number {
                Text("\(number)").foregroundStyle(.tertiary).frame(minWidth: 28, alignment: .trailing)
              }
              Text(Self.sign(row.kind)).foregroundStyle(Self.tint(row.kind))
              Text(row.text)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Self.tint(row.kind).opacity(row.kind == .context ? 0 : 0.16))
          }
        }
        if isTruncated {
          Text("Diff truncated").foregroundStyle(.secondary).padding(.horizontal, 8).padding(.top, 4)
        }
      }
      .font(.caption.monospaced())
      .textSelection(.enabled)
      .padding(.vertical, 6)
    }
    .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 8))
    .clipShape(.rect(cornerRadius: 8))
  }

  static func sign(_ kind: ClaudeDiffHunk.Row.Kind) -> String {
    switch kind {
    case .added: "+"
    case .removed: "-"
    case .context: " "
    }
  }

  static func tint(_ kind: ClaudeDiffHunk.Row.Kind) -> Color {
    switch kind {
    case .added: .green
    case .removed: .red
    case .context: .secondary
    }
  }
}

private struct WorkingIndicator: View {
  /// Claude Code's live status line; the generic label until one shows.
  let activity: String?

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "sparkle")
        .symbolEffect(.pulse, options: .repeating)
        .foregroundStyle(.orange)
      Text(activity ?? "Claude is working…")
        .font(.footnote)
        .foregroundStyle(.secondary)
        .monospacedDigit()
        .lineLimit(1)
        .truncationMode(.tail)
        .contentTransition(.numericText())
    }
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("working-indicator")
  }
}

private struct ChoiceCard: View {
  let screen: ClaudeScreen
  let freeTextChoice: Int?
  let reviewPlan: (() -> Void)?
  let choose: (ClaudeScreen.Choice) -> Void
  let submitMultiSelect: () -> Void
  /// Submit was tapped; waiting for Claude's review page.
  let isSubmitting: Bool
  /// Past this the options scroll, so the title and Submit stay visible.
  let maxChoicesHeight: CGFloat
  @State private var expanded: Set<Int> = []
  /// The rows' natural height, measured inside the scroll view.
  @State private var choicesHeight: CGFloat = 0

  private var hasDetails: Bool { screen.choices.contains { $0.detail != nil } }
  private var allExpanded: Bool { screen.choices.allSatisfy { $0.detail == nil || expanded.contains($0.number) } }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .firstTextBaseline) {
        Label(
          screen.prompt ?? "Claude is waiting for you",
          systemImage: screen.isPlanApproval ? "list.bullet.clipboard.fill" : "hand.raised.fill"
        )
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.orange)
        Spacer(minLength: 0)
        if hasDetails {
          Button(allExpanded ? "Collapse" : "Expand all") {
            withAnimation(.snappy) {
              expanded = allExpanded ? [] : Set(screen.choices.filter { $0.detail != nil }.map(\.number))
            }
          }
          .font(.caption.weight(.medium))
          .buttonStyle(.plain)
          .foregroundStyle(.secondary)
          .accessibilityIdentifier("choice-expand-all")
        }
      }
      if let reviewPlan {
        Button(action: reviewPlan) {
          Label("Review plan", systemImage: "doc.text.magnifyingglass")
            .font(.subheadline.weight(.medium))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
        .buttonStyle(.glass)
        .accessibilityIdentifier("choice-review-plan")
      }
      // Sized to the rows, capped at maxChoicesHeight. An explicit height (not
      // ViewThatFits + maxHeight) so the card shrinks again when the next
      // question is shorter, e.g. a multiselect's two-row review step.
      ScrollView {
        choiceRows
          .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { choicesHeight = $0 }
      }
      .scrollBounceBehavior(.basedOnSize)
      .frame(height: min(choicesHeight, maxChoicesHeight))
      .disabled(isSubmitting)
      if screen.isMultiSelect {
        Button(action: submitMultiSelect) {
          Group {
            if isSubmitting {
              ProgressView()
            } else {
              Label("Submit", systemImage: "checkmark.circle.fill")
            }
          }
          .font(.subheadline.weight(.semibold))
          .frame(maxWidth: .infinity)
          .padding(.vertical, 8)
        }
        .buttonStyle(.glassProminent)
        .disabled(isSubmitting || !screen.choices.contains { $0.isChecked == true })
        .accessibilityIdentifier("choice-multiselect-submit")
      }
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .glassEffect(.regular, in: .rect(cornerRadius: 18))
  }

  private var choiceRows: some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(screen.choices) { choice in
        ChoiceRow(
          choice: choice,
          isExpanded: expanded.contains(choice.number),
          isTyping: freeTextChoice == choice.number,
          toggle: {
            withAnimation(.snappy) {
              if expanded.contains(choice.number) {
                expanded.remove(choice.number)
              } else {
                expanded.insert(choice.number)
              }
            }
          },
          choose: { choose(choice) }
        )
      }
    }
  }
}

/// One option: tap to answer; the chevron opens its description.
private struct ChoiceRow: View {
  let choice: ClaudeScreen.Choice
  let isExpanded: Bool
  let isTyping: Bool
  let toggle: () -> Void
  let choose: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Button(action: choose) {
          HStack(alignment: .firstTextBaseline) {
            if let checked = choice.isChecked {
              Image(systemName: checked ? "checkmark.square.fill" : "square")
                .foregroundStyle(checked ? Color.accentColor : .secondary)
                .accessibilityLabel(checked ? "Selected" : "Not selected")
            } else {
              Text("\(choice.number)").font(.footnote.monospaced()).foregroundStyle(.secondary)
            }
            Text(choice.label).multilineTextAlignment(.leading)
            if isTyping {
              Image(systemName: "keyboard").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
          }
          .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("choice-\(choice.number)")
        if choice.detail != nil {
          Button(action: toggle) {
            Image(systemName: "chevron.down")
              .font(.caption.weight(.semibold))
              .foregroundStyle(.secondary)
              .rotationEffect(.degrees(isExpanded ? 180 : 0))
              .frame(width: 32, height: 28)
              .contentShape(.rect)
          }
          .buttonStyle(.plain)
          .accessibilityLabel(isExpanded ? "Hide details" : "Show details")
          .accessibilityIdentifier("choice-detail-toggle-\(choice.number)")
        }
      }
      if isExpanded, let detail = choice.detail {
        Text(Self.formatted(detail))
          .font(.footnote)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.leading)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.leading, 20)
          .accessibilityIdentifier("choice-detail-\(choice.number)")
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 10)
    .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 12))
  }

  /// `Pro: …; Con: …` reads better as two lines.
  static func formatted(_ detail: String) -> String {
    guard let range = detail.range(of: "; Con:") else { return detail }
    return detail.replacingCharacters(in: range, with: "\nCon:")
  }
}

/// The plan behind a plan-approval prompt. The plan owns the screen; the
/// prompt's options sit one tap away behind an opaque bar.
private struct PlanSheet: View {
  let plan: String
  let choices: [ClaudeScreen.Choice]
  let choose: (ClaudeScreen.Choice) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var isShowingOptions = false

  var body: some View {
    NavigationStack {
      ScrollView {
        MarkdownBlocks(text: plan)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding()
      }
      .navigationTitle("Plan")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Close") { dismiss() }
        }
      }
      .safeAreaInset(edge: .bottom, spacing: 0) {
        VStack(spacing: 0) {
          Divider()
          Button {
            isShowingOptions = true
          } label: {
            Label("Respond…", systemImage: "arrowshape.turn.up.left")
              .font(.body.weight(.semibold))
              .frame(maxWidth: .infinity)
          }
          .buttonStyle(.borderedProminent)
          .controlSize(.large)
          .disabled(choices.isEmpty)
          .accessibilityHint("Shows the options for this plan")
          .accessibilityIdentifier("plan-respond-button")
          .padding(.horizontal)
          .padding(.vertical, 10)
        }
        .background(.background)
      }
      .accessibilityIdentifier("plan-sheet")
      .sheet(isPresented: $isShowingOptions) {
        PlanOptionsSheet(choices: choices) { choice in
          isShowingOptions = false
          choose(choice)
        }
      }
    }
  }
}

/// The plan prompt's options, as an opaque list over the plan.
private struct PlanOptionsSheet: View {
  let choices: [ClaudeScreen.Choice]
  let choose: (ClaudeScreen.Choice) -> Void
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      List(choices) { choice in
        Button {
          choose(choice)
        } label: {
          HStack(alignment: .firstTextBaseline) {
            Text("\(choice.number)").font(.footnote.monospaced()).foregroundStyle(.secondary)
            Text(choice.label).multilineTextAlignment(.leading)
            Spacer(minLength: 0)
          }
          .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("plan-choice-\(choice.number)")
      }
      .navigationTitle("Respond")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Back to plan") { dismiss() }
        }
      }
      .accessibilityIdentifier("plan-options-sheet")
    }
    .presentationDetents([.medium, .large])
  }
}

private struct Pill: View {
  let title: String
  let systemImage: String
  var tint: Color = .primary
  @Environment(\.isEnabled) private var isEnabled

  var body: some View {
    Label(title, systemImage: systemImage)
      .font(.footnote.weight(.medium))
      .foregroundStyle(tint)
      .opacity(isEnabled ? 1 : 0.35)
      .padding(.horizontal, 12)
      .padding(.vertical, 7)
      .glassEffect(.regular.interactive(), in: .capsule)
  }
}
