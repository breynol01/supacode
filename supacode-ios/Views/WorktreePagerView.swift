import ComposableArchitecture
import SupacodeRemoteKit
import SupacodeFeatures
import SupacodeUI
import SwiftUI

/// Fork (remote pager): a worktree's tabs as swipeable pages, in the Mac's
/// pane order. The strip under the title names every page and jumps to one,
/// for when a terminal's own scrolling swallows the swipe.
struct WorktreePagerView: View {
  @Bindable var store: StoreOf<WorktreePagerFeature>
  let config: HostConfig

  var body: some View {
    NavigationStack {
      TabView(selection: $store.selection) {
        ForEach(store.pages) { tab in
          page(tab)
            .tag(tab.surfaceID)
        }
      }
      .tabViewStyle(.page(indexDisplayMode: .never))
      .safeAreaInset(edge: .top, spacing: 0) {
        if store.pages.count > 1 { pageStrip }
      }
      .navigationTitle(title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Done") { store.send(.doneTapped) }
            .help("Back to the worktree. Sessions keep running on the Mac.")
        }
        ToolbarItem(placement: .primaryAction) { panelButton }
        ToolbarItem(placement: .primaryAction) { modeButton }
      }
    }
  }

  private var title: String {
    if let chat = store.live?.chat { return chat.title }
    return store.selectedTab?.displayTitle ?? store.worktreeName
  }

  /// Fork (shared Claude panel): toggles the session's panel, like the Mac
  /// toolbar's Claude button.
  @ViewBuilder
  private var panelButton: some View {
    if !store.selectionClosed, store.selectedMode == .chat,
      let chatStore = store.scope(state: \.live?.chat, action: \.live.chat)
    {
      Button("Panel", systemImage: "checklist") {
        chatStore.send(.binding(.set(\.isShowingSidePanel, !chatStore.isShowingSidePanel)))
      }
      .help("Show the plan, tasks and your moves")
      .accessibilityIdentifier("side-panel-toggle")
    }
  }

  @ViewBuilder
  private var modeButton: some View {
    if !store.selectionClosed, let tab = store.selectedTab {
      switch store.selectedMode {
      case .chat:
        Button("Terminal", systemImage: "terminal") { store.send(.showTerminalTapped) }
          .help("Show this tab's raw terminal")
      case .terminal where tab.runsClaude:
        Button("Chat", systemImage: "bubble.left.and.text.bubble.right") { store.send(.showChatTapped) }
          .help("Show Claude Code as a chat")
      default:
        EmptyView()
      }
    }
  }

  private var pageStrip: some View {
    ScrollViewReader { proxy in
      ScrollView(.horizontal) {
        HStack(spacing: 6) {
          ForEach(store.pages) { tab in
            let isSelected = tab.surfaceID == store.selection
            Button {
              withAnimation { _ = store.send(.pageTapped(tab.surfaceID)) }
            } label: {
              Label(Self.label(tab), systemImage: Self.icon(tab, mode: store.state.mode(for: tab)))
                .font(.caption)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .background(
                  isSelected ? AnyShapeStyle(.tint.opacity(0.18)) : AnyShapeStyle(.quaternary), in: .capsule)
            }
            .buttonStyle(.plain)
            .help("Show \(Self.label(tab))")
            .accessibilityIdentifier("pager-page-\(Self.label(tab))")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .id(tab.surfaceID)
          }
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
      }
      .scrollIndicators(.hidden)
      .background(.bar)
      .onChange(of: store.selection) { _, selection in
        withAnimation { proxy.scrollTo(selection, anchor: .center) }
      }
    }
  }

  @ViewBuilder
  private func page(_ tab: RemoteTab) -> some View {
    if tab.surfaceID != store.selection {
      PagePlaceholder(tab: tab)
    } else if store.selectionClosed {
      ContentUnavailableView(
        "This tab was closed", systemImage: "xmark.rectangle",
        description: Text("It's no longer open on your Mac. Swipe to another tab or tap Done."))
    } else {
      switch store.state.mode(for: tab) {
      case .terminal:
        TerminalPage(config: config, surfaceID: tab.surfaceID, title: tab.title)
          .id(tab.surfaceID)
      case .chat:
        if let chatStore = store.scope(state: \.live?.chat, action: \.live.chat) {
          ClaudeChatContent(store: chatStore)
            // Fork (shared Claude panel): the Mac inspector's panel; a sheet on
            // iPhone, a trailing column on iPad.
            .inspector(isPresented: Binding(
              get: { chatStore.isShowingSidePanel },
              set: { chatStore.send(.binding(.set(\.isShowingSidePanel, $0))) }
            )) {
              SidePanelView(store: chatStore.scope(state: \.sidePanel, action: \.sidePanel))
                .presentationDetents([.medium, .large])
            }
        }
      case .sidePanel:
        if let panelStore = store.scope(state: \.live?.sidePanel, action: \.live.sidePanel) {
          SidePanelView(store: panelStore)
        }
      }
    }
  }

  static func label(_ tab: RemoteTab) -> String { tab.displayTitle }

  static func icon(_ tab: RemoteTab, mode: WorktreePagerFeature.PageMode) -> String {
    switch mode {
    case .chat: "bubble.left.and.text.bubble.right"
    case .sidePanel: "sidebar.right"
    case .terminal: "terminal"
    }
  }
}

/// A neighbouring page before it's swiped to: nothing attached yet.
private struct PagePlaceholder: View {
  let tab: RemoteTab

  var body: some View {
    VStack(spacing: 10) {
      if let agent = tab.agents.first {
        SidebarAgentBadge(agent: RemoteSidebarLayout.legacyAgent(agent), size: 28)
      } else {
        Image(systemName: tab.view?.isSupported == true ? "sidebar.right" : "terminal")
          .font(.largeTitle)
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)
      }
      Text(WorktreePagerView.label(tab)).font(.headline)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
