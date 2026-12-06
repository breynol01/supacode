import ComposableArchitecture
import SupacodeRemoteKit
import SwiftUI
import UIKit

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
      if !store.pinnedWorktrees.isEmpty {
        Section {
          ForEach(store.pinnedWorktrees) { pinned in
            row(pinned.worktree, repositoryName: pinned.repositoryName)
          }
        } header: {
          Text("Pinned").accessibilityIdentifier("pinned-section")
        }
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
  /// Set in the Pinned and Active sections, where rows from different repositories mix.
  var repositoryName: String?

  var body: some View {
    HStack(spacing: 10) {
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 4) {
          Text(worktree.name)
            .font(.body.monospaced())
            .lineLimit(1)
            .shimmer(isActive: worktree.isWorking)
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
      if let spokenStatus = worktree.spokenAgentStatus {
        AgentIndicators(worktree: worktree)
          // One element: the marks and the dot carry no text of their own.
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(spokenStatus)
          .accessibilityAddTraits(.isImage)
          .accessibilityIdentifier("agent-status-\(worktree.name)")
      }
    }
  }

  private var caption: String? {
    guard let repositoryName else { return summary }
    return [repositoryName, summary].compactMap { $0 }.joined(separator: " · ")
  }

  private var summary: String? {
    if worktree.status == .archived { return "Archived" }
    return worktree.tabs.isEmpty ? nil : "\(worktree.tabs.count) tab\(worktree.tabs.count == 1 ? "" : "s")"
  }
}

/// The Mac sidebar's trailing indicators: the attention dot, then the agents' marks.
private struct AgentIndicators: View {
  let worktree: RemoteWorktree

  private static let maxVisible = 3
  private static let badgeSize: CGFloat = 20

  var body: some View {
    let overflow = worktree.agents.count - Self.maxVisible
    HStack(spacing: 6) {
      if worktree.showsAttentionDot {
        Circle().fill(.orange).frame(width: 8, height: 8)
      }
      HStack(spacing: -Self.badgeSize * 0.35) {
        ForEach(Array(worktree.agents.prefix(Self.maxVisible).enumerated()), id: \.offset) { index, agent in
          AgentMarkBadge(agent: agent, size: Self.badgeSize)
            // Leftmost on top.
            .zIndex(Double(Self.maxVisible - index))
        }
      }
      if overflow > 0 {
        Text("+\(overflow)")
          .font(.caption2.weight(.semibold))
          .monospacedDigit()
          .foregroundStyle(.secondary)
      }
    }
  }
}

/// Circular badge with the agent's own mark, styled by its activity like the
/// Mac's `AgentBadgeView`: contrast-flipped while it waits on the user, red
/// with the mark knocked out after an error, pulsing while it compacts.
struct AgentMarkBadge: View {
  let agent: RemoteAgent
  let size: CGFloat
  @Environment(\.pixelLength) private var pixelLength
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let isError = agent.activity == .error
    let resolvedScheme: ColorScheme =
      agent.activity == .awaitingInput
      ? (colorScheme == .dark ? .light : .dark)
      : colorScheme
    let markColor: Color =
      isError
      ? (resolvedScheme == .dark ? .black : .white)
      : (resolvedScheme == .dark ? .white : .black)

    mark(forcingTemplate: isError)
      .padding(size * 0.18)
      .frame(width: size, height: size)
      .foregroundStyle(markColor)
      .background(isError ? AnyShapeStyle(.red) : AnyShapeStyle(.background), in: .circle)
      .overlay(Circle().strokeBorder(.separator, lineWidth: pixelLength))
      .environment(\.colorScheme, resolvedScheme)
      .animation(.smooth, value: agent.activity)
      .modifier(CompactingPulse(isActive: agent.activity == .compacting))
  }

  /// An agent this build has no mark for (a newer Mac) falls back to a symbol.
  @ViewBuilder
  private func mark(forcingTemplate: Bool) -> some View {
    if let image = UIImage(named: agent.markAssetName) {
      Image(agent.markAssetName)
        .renderingMode(forcingTemplate || image.renderingMode == .alwaysTemplate ? .template : .original)
        .resizable()
        .aspectRatio(contentMode: .fit)
    } else {
      Image(systemName: "sparkle")
        .resizable()
        .aspectRatio(contentMode: .fit)
    }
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
