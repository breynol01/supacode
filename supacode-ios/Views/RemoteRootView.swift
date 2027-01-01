import ComposableArchitecture
import SupacodeFeatures
import SupacodeRemoteKit
import SupacodeUI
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
      // `.inactive` (app switcher, Notification Center) keeps the connection.
      switch phase {
      case .active: store.send(.scenePhaseChanged(isActive: true))
      case .background: store.send(.scenePhaseChanged(isActive: false))
      default: break
      }
    }
    // Fork (remote upload): the Share Extension opens the app when it is done;
    // already on screen (Split View), the scene phase doesn't change.
    .onOpenURL { url in store.send(.linkOpened(url)) }
    // Fork (remote pager): one cover for every tab, so a push tap can retarget
    // it instead of stacking a second cover on top.
    .fullScreenCover(item: $store.scope(state: \.pager, action: \.pager)) { pagerStore in
      WorktreePagerView(store: pagerStore, config: store.hostConfig)
    }
    .sheet(item: $store.scope(state: \.destination?.settings, action: \.destination.settings)) { settingsStore in
      RemoteSettingsView(store: settingsStore)
    }
    .sheet(item: $store.scope(state: \.destination?.langGraphRuns, action: \.destination.langGraphRuns)) { runsStore in
      LangGraphRunsView(store: runsStore, onClose: { store.send(.destination(.dismiss)) })
        .presentationSizing(.page)
    }
    .sheet(item: $store.scope(state: \.destination?.newWorktree, action: \.destination.newWorktree)) {
      newWorktreeStore in
      NewWorktreeView(store: newWorktreeStore)
    }
    .sheet(item: $store.scope(state: \.destination?.voice, action: \.destination.voice)) { voiceStore in
      VoiceSessionView(store: voiceStore)
    }
    .alert($store.scope(state: \.destination?.alert, action: \.destination.alert))
  }
}

/// Sidebar: the Mac's sidebar, section for section, each row drawn by the
/// shared `SidebarRowContent` from the Mac's own row presentation.
struct RepositoryListView: View {
  @Bindable var store: StoreOf<RemoteAppFeature>

  var body: some View {
    List(selection: $store.selectedWorktreeID.sending(\.selectWorktree)) {
      if let banner = store.banner {
        Label(banner, systemImage: "exclamationmark.triangle")
          .foregroundStyle(.red)
          .font(.footnote)
      }
      ForEach(store.sidebarSections) { section in
        sectionView(section)
      }
    }
    .overlay { connectionOverlay }
    .refreshable { store.send(.refresh) }
    .navigationTitle(store.snapshot?.hostName ?? "Supacode")
    // Under the title rather than a floating bottom bar, which covered rows.
    .navigationSubtitle(updatedSubtitle)
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Button("LangGraph Runs", systemImage: "point.3.connected.trianglepath.dotted") { store.send(.runsTapped) }
          .help("Live LangGraph runs from LangSmith")
          .accessibilityIdentifier("langgraph-runs")
      }
      ToolbarItem(placement: .topBarTrailing) {
        Button("Settings", systemImage: "gearshape") { store.send(.settingsTapped) }
          .help("Host, SSH key and notifications")
      }
      ToolbarItem(placement: .topBarTrailing) {
        Button("New Session by Voice", systemImage: "mic") { store.send(.voiceTapped) }
          .help("Say what to work on, and start a Claude session with it")
          .accessibilityIdentifier("voice-session")
      }
      ToolbarItem(placement: .topBarLeading) {
        Toggle(isOn: $store.showArchived) {
          Label("Show Archived", systemImage: "archivebox")
        }
        .toggleStyle(.button)
        .help("Show archived worktrees")
      }
      if store.busySince != nil || store.connection.isFailed {
        ToolbarItem(placement: .status) {
          ConnectionStatusLabel(
            state: store.connection, lastUpdated: store.lastUpdated, failure: store.lastFailure,
            busySince: store.busySince)
        }
      }
    }
  }

  private var updatedSubtitle: Text { UpdatedSubtitle.text(store.freshness) }

  @ViewBuilder
  private func sectionView(_ section: RemoteSidebarSection) -> some View {
    switch section.kind {
    case .pinned:
      Section {
        rows(section.rows)
      } header: {
        Text("Pinned").accessibilityIdentifier("pinned-section")
      }
    case .active:
      Section {
        rows(section.rows)
      } header: {
        Text("Active").accessibilityIdentifier("active-section")
      }
    case .group(let name, let isCollapsed, let repositoryCount):
      Section {
        EmptyView()
      } header: {
        Button {
          store.send(.toggleGroup(name: name))
        } label: {
          HStack(spacing: 6) {
            Image(systemName: "chevron.right")
              .rotationEffect(.degrees(isCollapsed ? 0 : 90))
              .imageScale(.small)
            Text(name)
            if isCollapsed {
              Text("\(repositoryCount)").foregroundStyle(.secondary)
            }
          }
        }
        .buttonStyle(.plain)
        .help(isCollapsed ? "Show the repositories in \(name)" : "Hide the repositories in \(name)")
        .accessibilityIdentifier("group-\(name)")
      }
    case .repository(let repository):
      Section {
        rows(section.rows)
      } header: {
        HStack {
          Text(repository.title)
            .foregroundStyle(repository.tint.map { AnyShapeStyle($0.color) } ?? AnyShapeStyle(.secondary))
            .accessibilityIdentifier("repository-\(repository.title)")
          if let hostLabel = repository.hostLabel {
            Image(systemName: "wifi").imageScale(.small).accessibilityLabel("Remote host \(hostLabel)")
          }
          Spacer()
          if repository.isGitRepository, let remote = store.state.repository(id: repository.id) {
            NewWorktreeButton(store: store, repository: remote, title: repository.title)
          }
        }
      } footer: {
        if let summary = repository.hoistSummary {
          Text(summary).font(.caption).foregroundStyle(.tertiary)
        }
      }
    }
  }

  private func rows(_ rows: [SidebarRowPresentation]) -> some View {
    ForEach(rows) { row in
      SidebarRowContent(row: row)
        .tag(row.id)
        .swipeActions { archiveButton(for: row) }
        // Long-press and pointer right-click; trackpad swipes on iPad are easy to miss.
        .contextMenu { archiveButton(for: row) }
    }
  }

  @ViewBuilder
  private func archiveButton(for row: SidebarRowPresentation) -> some View {
    if let worktree = store.state.worktree(id: row.id) {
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
          // Fork (remote hardening): only when the Mac itself was out of reach;
          // a reachable Mac with a stuck app needs none of these (#103).
          if store.lastFailure == nil || store.lastFailure == .networkUnreachable {
            Text("Check that the Mac is awake, Remote Login is on, and Tailscale is connected.")
          }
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
  var failure: RemoteFailure?
  var busySince: Date?

  var body: some View {
    switch state {
    case .connected:
      if let busySince {
        // Fork (remote hardening): cached data from a stuck Mac app (#101).
        Label(
          "Mac app busy, showing data from \(busySince.formatted(date: .omitted, time: .shortened))",
          systemImage: "hourglass"
        )
        .font(.caption)
        .lineLimit(1)
        .foregroundStyle(.orange)
        .accessibilityIdentifier("mac-busy-banner")
      } else if let lastUpdated {
        Text("Updated \(lastUpdated, style: .relative) ago")
          .font(.caption)
          .lineLimit(1)
          .fixedSize()
          .foregroundStyle(.secondary)
      }
    case .failed where failure == .macAppNotAnswering:
      Label("Mac app not answering", systemImage: "desktopcomputer.trianglebadge.exclamationmark")
        .font(.caption)
        .foregroundStyle(.red)
    case .failed:
      Label("Offline", systemImage: "wifi.slash")
        .font(.caption)
        .foregroundStyle(.red)
    case .idle, .connecting:
      EmptyView()
    }
  }
}

/// "Updated N sec ago" under a navigation title, while connected.
enum UpdatedSubtitle {
  static func text(_ date: Date?) -> Text {
    guard let date else { return Text("") }
    return Text("Updated \(date, style: .relative) ago")
  }
}

/// Fork (quick worktree): the repository header's "+". With quick create on, a
/// tap makes a randomly named worktree running the start command and opens it;
/// a long press always offers the full New Worktree sheet.
private struct NewWorktreeButton: View {
  let store: StoreOf<RemoteAppFeature>
  let repository: RemoteRepository
  let title: String

  var body: some View {
    let isCreating = store.quickCreatingRepositoryID == repository.id
    let quick = store.isQuickWorktreeOn
    // A Menu with a primary action: a tap runs it, a press and hold shows the menu.
    Menu {
      Button("New Worktree…", systemImage: "slider.horizontal.3") {
        store.send(.newWorktreeOptionsTapped(repository))
      }
      .accessibilityIdentifier("new-worktree-options")
    } label: {
      if isCreating {
        ProgressView()
      } else {
        Label("New Worktree", systemImage: "plus")
      }
    } primaryAction: {
      store.send(.newWorktreeTapped(repository))
    }
    .labelStyle(.iconOnly)
    .disabled(store.quickCreatingRepositoryID != nil)
    .help(quick ? "Start a new worktree in \(title); press and hold for options" : "Create a worktree in \(title)")
    .accessibilityLabel(isCreating ? "Creating worktree" : "New Worktree")
    .accessibilityIdentifier("new-worktree-\(repository.name)")
  }
}
