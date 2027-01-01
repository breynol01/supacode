import ComposableArchitecture
import SupacodeRemoteKit
import SwiftUI

/// Split view on iPad (repositories | worktree), a stack on iPhone: the same
/// `NavigationSplitView` collapses automatically.
struct RemoteRootView: View {
  @Bindable var store: StoreOf<RemoteAppFeature>
  @Environment(\.scenePhase) private var scenePhase

  var body: some View {
    NavigationSplitView {
      RepositoryListView(store: store)
    } detail: {
      if let worktree = store.selectedWorktree {
        WorktreeDetailView(store: store, worktree: worktree)
      } else {
        ContentUnavailableView(
          "Select a Worktree",
          systemImage: "arrow.triangle.branch",
          description: Text("Pick a worktree to see its tabs and agents.")
        )
      }
    }
    .task { store.send(.task) }
    .onChange(of: scenePhase) { _, phase in
      store.send(.scenePhaseChanged(isActive: phase == .active))
    }
    .fullScreenCover(item: $store.terminal.sending(\.setTerminal)) { target in
      TerminalScreen(config: store.hostConfig, surfaceID: target.surfaceID, title: target.title)
    }
    // Separate host view: two full-screen covers on one view fight each other.
    .background {
      Color.clear.fullScreenCover(item: $store.scope(state: \.chat, action: \.chat)) { chatStore in
        ClaudeChatScreen(store: chatStore)
      }
    }
    .sheet(item: $store.scope(state: \.destination?.settings, action: \.destination.settings)) { settingsStore in
      RemoteSettingsView(store: settingsStore)
    }
    .sheet(item: $store.scope(state: \.destination?.newWorktree, action: \.destination.newWorktree)) {
      newWorktreeStore in
      NewWorktreeView(store: newWorktreeStore)
    }
    .alert($store.scope(state: \.destination?.alert, action: \.destination.alert))
  }
}

/// Sidebar: repositories and their worktrees with agent status.
struct RepositoryListView: View {
  @Bindable var store: StoreOf<RemoteAppFeature>

  var body: some View {
    List(selection: $store.selectedWorktreeID.sending(\.selectWorktree)) {
      if let banner = store.banner {
        Label(banner, systemImage: "exclamationmark.triangle")
          .foregroundStyle(.red)
          .font(.footnote)
      }
      if !store.activeWorktrees.isEmpty {
        Section {
          ForEach(store.activeWorktrees) { active in
            row(active.worktree, repositoryName: active.repositoryName)
          }
        } header: {
          Text("Active").accessibilityIdentifier("active-section")
        }
      }
      ForEach(store.visibleRepositories) { repository in
        Section {
          ForEach(repository.worktrees) { worktree in
            row(worktree, repositoryName: nil)
          }
        } header: {
          HStack {
            Text(repository.name)
            Spacer()
            if repository.isGitRepository {
              Button("New Worktree", systemImage: "plus") { store.send(.newWorktreeTapped(repository)) }
                .labelStyle(.iconOnly)
                .help("Create a worktree in \(repository.name)")
                .accessibilityIdentifier("new-worktree-\(repository.name)")
            }
          }
        }
      }
    }
    .overlay { connectionOverlay }
    .refreshable { store.send(.refresh) }
    .navigationTitle(store.snapshot?.hostName ?? "Supacode")
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Button("Settings", systemImage: "gearshape") { store.send(.settingsTapped) }
          .help("Host, SSH key and notifications")
      }
      ToolbarItem(placement: .topBarLeading) {
        Toggle(isOn: $store.showArchived) {
          Label("Show Archived", systemImage: "archivebox")
        }
        .toggleStyle(.button)
        .help("Show archived worktrees")
      }
      ToolbarItem(placement: .status) {
        ConnectionStatusLabel(state: store.connection, lastUpdated: store.lastUpdated)
      }
    }
  }

  private func row(_ worktree: RemoteWorktree, repositoryName: String?) -> some View {
    WorktreeRow(worktree: worktree, repositoryName: repositoryName)
      .tag(worktree.id)
      .swipeActions { archiveButton(for: worktree) }
      // Long-press and pointer right-click; trackpad swipes on iPad are easy to miss.
      .contextMenu { archiveButton(for: worktree) }
  }

  @ViewBuilder
  private func archiveButton(for worktree: RemoteWorktree) -> some View {
    switch worktree.status {
    case .archived:
      Button("Unarchive", systemImage: "arrow.uturn.backward") { store.send(.unarchiveTapped(worktree)) }
        .tint(.green)
    case .pinned, .unpinned:
      Button("Archive", systemImage: "archivebox") { store.send(.archiveTapped(worktree)) }
        .tint(.orange)
    case .main:
      EmptyView()
    }
  }

  @ViewBuilder
  private var connectionOverlay: some View {
    if store.snapshot == nil {
      switch store.connection {
      case .idle, .connecting:
        ProgressView("Connecting to your Mac…")
      case .failed(let message):
        ContentUnavailableView {
          Label("Can't Reach Your Mac", systemImage: "desktopcomputer.trianglebadge.exclamationmark")
        } description: {
          Text(message)
          Text("Check that the Mac is awake, Remote Login is on, and Tailscale is connected.")
        } actions: {
          Button("Retry") { store.send(.refresh) }
          Button("Settings") { store.send(.settingsTapped) }
        }
      case .connected:
        EmptyView()
      }
    }
  }
}

struct ConnectionStatusLabel: View {
  let state: RemoteAppFeature.ConnectionState
  let lastUpdated: Date?

  var body: some View {
    switch state {
    case .connected:
      if let lastUpdated {
        Text("Updated \(lastUpdated, style: .relative) ago")
          .font(.caption)
          .lineLimit(1)
          .fixedSize()
          .foregroundStyle(.secondary)
      }
    case .failed:
      Label("Offline", systemImage: "wifi.slash")
        .font(.caption)
        .foregroundStyle(.red)
    case .idle, .connecting:
      EmptyView()
    }
  }
}

struct WorktreeRow: View {
  let worktree: RemoteWorktree
  /// Set in the Active section, where rows from different repositories mix.
  var repositoryName: String?

  var body: some View {
    HStack(spacing: 10) {
      AgentBadge(activity: worktree.headlineActivity, isWorking: worktree.isWorking)
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 4) {
          Text(worktree.name)
            .font(.body.monospaced())
            .lineLimit(1)
          if worktree.status == .pinned {
            Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary)
          }
          if worktree.isFocused {
            Image(systemName: "macwindow").font(.caption2).foregroundStyle(.secondary)
              .accessibilityLabel("Focused on the Mac")
          }
        }
        if let caption {
          Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
      }
      Spacer(minLength: 0)
      if !worktree.backgroundCommands.isEmpty {
        Image(systemName: "hourglass")
          .foregroundStyle(.secondary)
          .accessibilityLabel("Background commands running")
      }
    }
  }

  private var caption: String? {
    guard let repositoryName else { return summary }
    return [repositoryName, summary].compactMap { $0 }.joined(separator: " · ")
  }

  private var summary: String? {
    if let agent = worktree.agents.first(where: { $0.activity == .awaitingInput }) {
      return "\(agent.displayName) is waiting for you"
    }
    if let agent = worktree.agents.first(where: { $0.activity == .error }) {
      return "\(agent.displayName) hit an error"
    }
    if let agent = worktree.agents.first(where: { $0.activity == .busy || $0.activity == .compacting }) {
      return "\(agent.displayName) is working"
    }
    if worktree.status == .archived { return "Archived" }
    return worktree.tabs.isEmpty ? nil : "\(worktree.tabs.count) tab\(worktree.tabs.count == 1 ? "" : "s")"
  }
}

struct AgentBadge: View {
  let activity: RemoteAgent.Activity?
  let isWorking: Bool

  var body: some View {
    Group {
      switch activity {
      case .awaitingInput:
        Image(systemName: "hand.raised.circle.fill").foregroundStyle(.orange)
      case .error:
        Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.red)
      case .busy, .compacting:
        Image(systemName: "circle.dotted.circle").foregroundStyle(.blue)
          .symbolEffect(.rotate, isActive: isWorking)
      case .idle:
        Image(systemName: "checkmark.circle").foregroundStyle(.secondary)
      case nil:
        Image(systemName: "circle").foregroundStyle(.quaternary)
      }
    }
    .font(.title3)
    .accessibilityLabel(accessibilityText)
  }

  private var accessibilityText: String {
    switch activity {
    case .awaitingInput: "Waiting for input"
    case .error: "Error"
    case .busy, .compacting: "Working"
    case .idle: "Idle"
    case nil: "No agent"
    }
  }
}
