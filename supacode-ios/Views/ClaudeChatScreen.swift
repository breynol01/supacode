import ComposableArchitecture
import SupacodeRemoteKit
import SwiftUI

/// Chat with a Claude Code session on the Mac: one page of the worktree
/// pager, which owns the navigation bar (title, Done, Terminal).
struct ClaudeChatContent: View {
  @Bindable var store: StoreOf<ClaudeChatFeature>
  @State private var isNearBottom = true
  @State private var confirmClear = false
  @FocusState private var composerFocused: Bool
  /// The chat's visible height, to cap the choice card so its Submit button stays on screen.
  @State private var viewHeight: CGFloat = 800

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
              } else {
                ChatRow(item: item)
              }
            }
            if let pending = store.pendingPrompt {
              UserBubble(text: pending).opacity(0.5)
            }
            if store.isBusy {
              WorkingIndicator()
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
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewHeight = $0 }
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
      pills
      HStack(alignment: .bottom, spacing: 8) {
        TextField(composerPlaceholder, text: $store.draft, axis: .vertical)
          .lineLimit(1...6)
          .focused($composerFocused)
          .textInputAutocapitalization(.sentences)
          .padding(.horizontal, 14)
          .padding(.vertical, 10)
          .glassEffect(.regular, in: .rect(cornerRadius: 22))
          .accessibilityIdentifier("claude-composer")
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

  private var pills: some View {
    ScrollView(.horizontal) {
      HStack(spacing: 8) {
        Menu {
          ForEach(ClaudeMode.allCases, id: \.self) { mode in
            Button {
              store.send(.modeSelected(mode))
            } label: {
              if mode == store.mode { Label(mode.label, systemImage: "checkmark") } else { Text(mode.label) }
            }
          }
        } label: {
          Pill(
            title: store.isSwitchingMode ? "Switching…" : (store.mode?.label ?? "Mode"),
            systemImage: Self.icon(for: store.mode)
          )
        }
        .disabled(store.isSwitchingMode || store.isAsking)
        .accessibilityIdentifier("pill-mode")

        Menu {
          ForEach(["opus", "sonnet", "haiku"], id: \.self) { model in
            Button(model.capitalized) { store.send(.slashCommand("/model \(model)")) }
          }
        } label: {
          Pill(title: Self.modelName(store.transcript.model), systemImage: "cpu")
        }
        .disabled(store.isAsking)
        .accessibilityIdentifier("pill-model")

        if store.isBusy {
          Button {
            store.send(.keyTapped(.esc))
          } label: {
            Pill(title: "Stop", systemImage: "stop.fill", tint: .red)
          }
          .accessibilityIdentifier("pill-stop")
        }

        Button {
          store.send(.slashCommand("/compact"))
        } label: {
          Pill(title: "Compact", systemImage: "rectangle.compress.vertical")
        }
        .disabled(store.isAsking)
        .accessibilityIdentifier("pill-compact")
        Button {
          confirmClear = true
        } label: {
          Pill(title: "Clear", systemImage: "eraser")
        }
        .disabled(store.isAsking)
        .accessibilityIdentifier("pill-clear")
      }
      .padding(.vertical, 2)
    }
    .scrollIndicators(.hidden)
    .scrollEdgeEffectHidden(true, for: .all)
    .buttonStyle(.plain)
  }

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

  /// `claude-opus-5-5` → `Opus 5.5`.
  static func modelName(_ model: String?) -> String {
    guard let model else { return "Model" }
    let parts = model.replacingOccurrences(of: "claude-", with: "").split(separator: "-")
    guard let family = parts.first else { return model }
    let version = parts.dropFirst().prefix(2).joined(separator: ".")
    return version.isEmpty ? family.capitalized : "\(family.capitalized) \(version)"
  }
}

// MARK: - Rows.

private struct ChatRow: View {
  let item: ClaudeChatItem

  var body: some View {
    switch item {
    case .user(_, let text):
      UserBubble(text: text)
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

/// Markdown prose with fenced code blocks set apart.
private struct MarkdownBlocks: View {
  let text: String

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      ForEach(Array(Self.segments(text).enumerated()), id: \.offset) { _, segment in
        if segment.isCode {
          ScrollView(.horizontal) {
            Text(segment.text)
              .font(.footnote.monospaced())
              .textSelection(.enabled)
              .padding(10)
          }
          .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
        } else {
          Text(Self.attributed(segment.text))
            .textSelection(.enabled)
        }
      }
    }
  }

  static func segments(_ text: String) -> [(text: String, isCode: Bool)] {
    var result: [(String, Bool)] = []
    for (index, part) in text.components(separatedBy: "```").enumerated() {
      var body = part
      if index % 2 == 1, let newline = body.firstIndex(of: "\n") {
        // Drop the fence's language tag.
        body = String(body[body.index(after: newline)...])
      }
      let trimmed = body.trimmingCharacters(in: .newlines)
      if !trimmed.isEmpty { result.append((trimmed, index % 2 == 1)) }
    }
    return result
  }

  /// Inline Markdown per line, plus the block bits chat replies use most:
  /// bullets become "•" and headings turn bold.
  static func attributed(_ text: String) -> AttributedString {
    let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    var result = AttributedString()
    for (index, rawLine) in text.components(separatedBy: "\n").enumerated() {
      if index > 0 { result.append(AttributedString("\n")) }
      var line = rawLine
      var isHeading = false
      let indent = String(line.prefix { $0 == " " })
      let body = line.dropFirst(indent.count)
      if body.hasPrefix("- ") || body.hasPrefix("* ") {
        line = indent + "• " + body.dropFirst(2)
      } else if let hashes = body.firstIndex(where: { $0 != "#" }), hashes != body.startIndex,
        body[hashes] == " ", body.distance(from: body.startIndex, to: hashes) <= 6
      {
        line = String(body[body.index(after: hashes)...])
        isHeading = true
      }
      var piece = (try? AttributedString(markdown: line, options: options)) ?? AttributedString(line)
      if isHeading { piece.font = .body.bold() }
      result.append(piece)
    }
    return result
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
      if isExpanded, let result = call.result, !result.isEmpty {
        Text(result)
          .font(.caption.monospaced())
          .foregroundStyle(.secondary)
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

private struct WorkingIndicator: View {
  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "sparkle")
        .symbolEffect(.pulse, options: .repeating)
        .foregroundStyle(.orange)
      Text("Claude is working…").font(.footnote).foregroundStyle(.secondary)
    }
    .accessibilityElement(children: .combine)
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
