import ComposableArchitecture
import SupacodeRemoteKit
import SupacodeUI
import SwiftUI

/// One worktree: its tabs (tap to attach), agents, and quick actions.
struct WorktreeDetailView: View {
  @Bindable var store: StoreOf<RemoteAppFeature>
  let worktree: RemoteWorktree
  @State private var newTabCommand = ""
  @State private var isNewTabPromptPresented = false
  @State private var sendTarget: RemoteTab?
  @State private var sendText = ""

  var body: some View {
    List {
      if !worktree.agents.isEmpty || !worktree.backgroundCommands.isEmpty {
        Section("Agents") {
          ForEach(Array(worktree.agents.enumerated()), id: \.offset) { _, agent in
            HStack {
              SidebarAgentBadge(agent: RemoteSidebarLayout.legacyAgent(agent), size: 22)
              Text(agent.displayName)
              Spacer()
              Text(Self.label(for: agent.activity)).foregroundStyle(.secondary)
            }
          }
          ForEach(worktree.backgroundCommands, id: \.self) { command in
            Label(command, systemImage: "hourglass")
              .font(.callout.monospaced())
              .lineLimit(2)
          }
        }
      }

      Section {
        if worktree.tabs.isEmpty {
          Text("No open tabs. This worktree hasn't been opened on the Mac since it launched, or all tabs are closed.")
            .foregroundStyle(.secondary)
        }
        // Agent tabs first, most urgent on top; otherwise the Mac's tab order.
        ForEach(worktree.tabs.sortedByActivity) { tab in
          Button {
            store.send(.openTab(tab, worktreeID: worktree.id))
          } label: {
            TabRow(tab: tab)
          }
          .disabled(tab.kind != .terminal)
          .contextMenu {
            Button("Open Terminal", systemImage: "terminal") { store.send(.openTab(tab, worktreeID: worktree.id)) }
            Button("Send a Line…", systemImage: "paperplane") { sendTarget = tab }
          }
          .swipeActions {
            Button("Send", systemImage: "paperplane") { sendTarget = tab }.tint(.blue)
          }
        }
      } header: {
        Text("Tabs")
      } footer: {
        Text("Tapping a tab attaches to the same live session the Mac shows.")
      }

      Section("Actions") {
        Button("New Tab", systemImage: "plus.rectangle") {
          newTabCommand = ""
          isNewTabPromptPresented = true
        }
        Button("New Claude Tab", systemImage: "sparkles") {
          store.send(.newTabTapped(worktreeID: worktree.id, input: "claude"))
        }
        if worktree.status != .main, worktree.status != .archived {
          Button("Archive Worktree", systemImage: "archivebox", role: .destructive) {
            store.send(.archiveTapped(worktree))
          }
        }
        if worktree.status == .archived {
          Button("Unarchive Worktree", systemImage: "arrow.uturn.backward") {
            store.send(.unarchiveTapped(worktree))
          }
        }
      }
      .disabled(store.actionInFlight)
    }
    .navigationTitle(worktree.name)
    .navigationSubtitle(UpdatedSubtitle.text(store.freshness))
    .navigationBarTitleDisplayMode(.inline)
    .overlay(alignment: .bottom) {
      if store.actionInFlight {
        ProgressView().padding().background(.regularMaterial, in: .capsule).padding()
      }
    }
    .alert("New Tab", isPresented: $isNewTabPromptPresented) {
      TextField("Command (optional)", text: $newTabCommand)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
      Button("Open") {
        store.send(.newTabTapped(worktreeID: worktree.id, input: newTabCommand))
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Runs in a new tab in \(worktree.name) on the Mac, then opens it here.")
    }
    // `presenting:` hands the tab to the actions. Reading `sendTarget` inside
    // them fails: dismissal clears it before the button action runs.
    .alert(
      "Send to \(sendTarget?.title ?? "tab")",
      isPresented: Binding(get: { sendTarget != nil }, set: { if !$0 { sendTarget = nil } }),
      presenting: sendTarget
    ) { tab in
      TextField("Text, then Return", text: $sendText)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
      Button("Send") {
        store.send(.sendText(worktreeID: worktree.id, tabID: tab.id, text: sendText))
        sendText = ""
      }
      Button("Cancel", role: .cancel) {
        sendText = ""
      }
    } message: { _ in
      Text("Types the text into the tab and presses Return, like a prompt for a running agent.")
    }
  }

  static func label(for activity: RemoteAgent.Activity) -> String {
    switch activity {
    case .awaitingInput: "Waiting for you"
    case .busy: "Working"
    case .compacting: "Compacting"
    case .idle: "Idle"
    case .error: "Error"
    }
  }
}

struct TabRow: View {
  let tab: RemoteTab

  var body: some View {
    HStack {
      Image(systemName: tab.kind == .browser ? "globe" : tab.view?.isSupported == true ? "sidebar.right" : "terminal")
        .foregroundStyle(.secondary)
      VStack(alignment: .leading) {
        Text(tab.displayTitle)
          .foregroundStyle(.primary)
          .lineLimit(1)
        if let agent = tab.agents.first {
          Text("\(agent.displayName) · \(WorktreeDetailView.label(for: agent.activity))")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
      Spacer()
      if tab.isFocused {
        Image(systemName: "macwindow").foregroundStyle(.secondary).accessibilityLabel("Focused on the Mac")
      }
    }
  }
}
