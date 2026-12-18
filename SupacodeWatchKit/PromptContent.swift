import SupacodeRemoteKit
import SwiftUI

/// Fork (watch app, issue #74 phase 2): the prompt views the watch draws,
/// values in and closures out. Plain SwiftUI with nothing watch-only in it,
/// so the Mac and iOS builds compile it too.

/// What the agent asks: the question, the plan's opening, and each option
/// with its real label and description. Used by the notification and the detail.
public struct PromptSummaryContent: View {
  let prompt: RemotePushPrompt
  let showsChoices: Bool

  public init(prompt: RemotePushPrompt, showsChoices: Bool = true) {
    self.prompt = prompt
    self.showsChoices = showsChoices
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let question = prompt.question {
        Text(question)
          .font(.headline)
      }
      if let plan = prompt.planSummary {
        Text(plan)
          .font(.footnote)
          .foregroundStyle(.secondary)
      }
      if showsChoices {
        ForEach(Array(prompt.choices.enumerated()), id: \.element.number) { index, choice in
          VStack(alignment: .leading, spacing: 2) {
            // Numbered like the notification's buttons, which can't carry labels.
            Text(verbatim: "\(index + 1). \(choice.label)")
              .font(.body)
            if let description = choice.description {
              Text(description)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// "Waiting on you": every pending prompt, across worktrees.
public struct WaitingListContent: View {
  let prompts: [RemoteWatchPrompt]
  let isLoading: Bool
  let onSelect: (String) -> Void
  let onRefresh: () -> Void

  public init(
    prompts: [RemoteWatchPrompt],
    isLoading: Bool,
    onSelect: @escaping (String) -> Void,
    onRefresh: @escaping () -> Void
  ) {
    self.prompts = prompts
    self.isLoading = isLoading
    self.onSelect = onSelect
    self.onRefresh = onRefresh
  }

  public var body: some View {
    List {
      if prompts.isEmpty {
        Label(
          isLoading ? "Checking…" : "Nothing is waiting",
          systemImage: isLoading ? "hourglass" : "checkmark.circle"
        )
        .foregroundStyle(.secondary)
      }
      ForEach(prompts) { entry in
        Button {
          onSelect(entry.id)
        } label: {
          VStack(alignment: .leading, spacing: 2) {
            Text(entry.title)
              .font(.headline)
              .lineLimit(1)
            Text(Self.subtitle(for: entry.prompt))
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(2)
          }
        }
        .help("Open this prompt")
      }
      Button("Refresh", systemImage: "arrow.clockwise", action: onRefresh)
        .disabled(isLoading)
        .help("Ask the iPhone what is waiting")
    }
  }

  static func subtitle(for prompt: RemotePushPrompt) -> String {
    if let question = prompt.question { return question }
    switch prompt.kind {
    case .plan: return "A plan is ready for review."
    case .permission: return "Permission needed."
    case .question: return "A question is waiting."
    }
  }
}

/// One prompt, answerable: a button per option, checkboxes and Submit for a
/// multi-select question, and a text field (dictation or Scribble on the
/// watch) for "Other…" and plan feedback.
public struct PromptDetailContent: View {
  let entry: RemoteWatchPrompt
  let isAnswering: Bool
  let onAction: (RemotePromptAction) -> Void

  @State private var text = ""
  @State private var checked: Set<Int>

  public init(entry: RemoteWatchPrompt, isAnswering: Bool, onAction: @escaping (RemotePromptAction) -> Void) {
    self.entry = entry
    self.isAnswering = isAnswering
    self.onAction = onAction
    _checked = State(initialValue: Set(entry.prompt.choices.filter { $0.isChecked == true }.map(\.number)))
  }

  private var prompt: RemotePushPrompt { entry.prompt }

  public var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 10) {
        PromptSummaryContent(prompt: prompt, showsChoices: false)
        if prompt.isMultiSelect {
          multiSelect
        } else {
          choices
        }
        if entry.acceptsText {
          textAnswer
        }
        if isAnswering {
          ProgressView()
            .frame(maxWidth: .infinity)
        }
      }
      .padding(.horizontal)
    }
    .disabled(isAnswering)
    .navigationTitle(entry.title)
  }

  @ViewBuilder private var choices: some View {
    ForEach(Array(prompt.choices.enumerated()), id: \.element.number) { index, choice in
      Button {
        onAction(.choice(index + 1))
      } label: {
        ChoiceLabel(choice: choice)
      }
      .help("Answer with this option")
    }
    if prompt.kind == .permission {
      Button("Deny", role: .destructive) {
        onAction(.deny)
      }
      .help("Refuse the request")
    }
  }

  @ViewBuilder private var multiSelect: some View {
    ForEach(prompt.choices, id: \.number) { choice in
      Toggle(
        isOn: Binding(
          get: { checked.contains(choice.number) },
          set: { isOn in
            if isOn { checked.insert(choice.number) } else { checked.remove(choice.number) }
          }
        )
      ) {
        ChoiceLabel(choice: choice)
      }
    }
    Button("Submit") {
      onAction(.multiSelect(checked.sorted()))
    }
    .help("Tick these options on the Mac and move on")
  }

  @ViewBuilder private var textAnswer: some View {
    TextField(prompt.kind == .plan ? "Reject with feedback" : "Other…", text: $text)
    Button("Send") {
      onAction(.text(text))
    }
    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    .help("Send the text as the answer")
  }
}

private struct ChoiceLabel: View {
  let choice: RemotePushPrompt.Choice

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(choice.label)
        .font(.body)
      if let description = choice.description {
        Text(description)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
