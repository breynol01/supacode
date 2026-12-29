import ComposableArchitecture
import Foundation
import SupacodeFeatures
import SupacodeRemoteKit

/// Fork (remote pager): one full-screen view per worktree that swipes across
/// its tabs in the Mac's pane order.
///
/// Only the selected page is live (one chat poller, one side-panel poller, or
/// one attached terminal): attaching every page would resize every Mac pane to
/// the phone and fight over the keyboard. Neighbours draw a placeholder.
@Reducer
struct WorktreePagerFeature {
  enum PageMode: Equatable, Sendable {
    case chat
    case terminal
    case sidePanel
  }

  @ObservableState
  struct State: Equatable, Identifiable {
    var worktreeID: String
    var worktreeName: String
    /// The worktree's tabs, in the Mac's order (pane by pane).
    var pages: [RemoteTab]
    /// Surface ID of the page on screen.
    var selection: String
    /// A tab that closed on the Mac while it was on screen; its page stays (to
    /// say so) until the user moves to another page.
    var closedSurface: String?
    /// Per-surface choices that override the tab's natural mode: "Terminal"
    /// from a chat, or a new `claude` tab before its agent badge shows.
    var modeOverrides: [String: PageMode] = [:]
    /// Fork (quick worktree): a Claude tab just started from the phone, whose
    /// chat opens with the keyboard up so the first thing is the prompt.
    var focusComposerSurface: String?
    @Presents var live: Live.State?

    var id: String { worktreeID }

    init(worktreeID: String, worktreeName: String, pages: [RemoteTab], selection: String, forceChat: Bool = false) {
      self.worktreeID = worktreeID
      self.worktreeName = worktreeName
      self.pages = pages
      self.selection = Self.canonical(selection, in: pages)
      if forceChat {
        modeOverrides[self.selection] = .chat
        focusComposerSurface = self.selection
      }
      self.live = makeLive()
    }

    var selectedTab: RemoteTab? { pages.first { $0.surfaceID == selection } }
    var selectionClosed: Bool { closedSurface == selection }

    func mode(for tab: RemoteTab) -> PageMode {
      if let override = modeOverrides[tab.surfaceID] { return override }
      if let view = tab.view, view.isSupported { return .sidePanel }
      return tab.runsClaude ? .chat : .terminal
    }

    var selectedMode: PageMode? { selectedTab.map(mode(for:)) }

    /// The tab's own surface ID spelling (pushes may differ in case).
    static func canonical(_ surfaceID: String, in pages: [RemoteTab]) -> String {
      pages.first { $0.surfaceID.caseInsensitiveCompare(surfaceID) == .orderedSame }?.surfaceID ?? surfaceID
    }

    func makeLive() -> Live.State? {
      guard !selectionClosed, let tab = selectedTab else { return nil }
      switch mode(for: tab) {
      case .chat:
        return .chat(
          ClaudeChatFeature.State(
            surfaceID: tab.surfaceID, tabTitle: tab.title,
            focusComposerOnAppear: focusComposerSurface == tab.surfaceID))
      case .sidePanel: return .sidePanel(SidePanelFeature.State(surfaceID: tab.surfaceID, title: tab.title))
      // The terminal page owns its SSH session in the view.
      case .terminal: return nil
      }
    }

    /// Rebuilds the live child only when the selected page's identity or mode
    /// changed, so a poll doesn't reset a chat mid-conversation.
    mutating func refreshLive() {
      let wanted = makeLive()
      switch (live, wanted) {
      case (.chat(let current), .chat(let next)) where current.surfaceID == next.surfaceID: return
      case (.sidePanel(let current), .sidePanel(let next)) where current.surfaceID == next.surfaceID: return
      case (nil, nil): return
      default: live = wanted
      }
    }

    /// Selects a page, e.g. from a notification tap while the pager is open.
    mutating func select(_ surfaceID: String) {
      let surfaceID = Self.canonical(surfaceID, in: pages)
      guard surfaceID != selection else { return }
      selection = surfaceID
      selectionChanged()
    }

    /// After a swipe or `select`: drop a closed page left behind, go live.
    mutating func selectionChanged() {
      if let closedSurface, closedSurface != selection {
        pages.removeAll { $0.surfaceID == closedSurface }
        self.closedSurface = nil
      }
      refreshLive()
    }

    /// Applies a new snapshot of the worktree's tabs.
    mutating func update(tabs: [RemoteTab], worktreeName: String?) {
      if let worktreeName { self.worktreeName = worktreeName }
      var next = tabs
      if let selected = selectedTab, !tabs.contains(where: { $0.surfaceID == selection }) {
        // Keep the closed page where it was, so the screen doesn't jump.
        let index = pages.firstIndex { $0.surfaceID == selection } ?? 0
        next.insert(selected, at: min(index, next.count))
        closedSurface = selection
      } else {
        closedSurface = nil
      }
      pages = next
      let live = Set(tabs.map(\.surfaceID))
      modeOverrides = modeOverrides.filter { live.contains($0.key) }
      refreshLive()
    }
  }

  @Reducer
  enum Live {
    case chat(ClaudeChatFeature)
    case sidePanel(SidePanelFeature)
  }

  enum Action: BindableAction {
    case binding(BindingAction<State>)
    case doneTapped
    /// The page strip: jumps to a page without a swipe.
    case pageTapped(String)
    case showTerminalTapped
    case showChatTapped
    case live(PresentationAction<Live.Action>)
  }

  @Dependency(\.dismiss) var dismiss

  var body: some ReducerOf<Self> {
    BindingReducer()
      .onChange(of: \.selection) { _, _ in
        Reduce { state, _ in
          state.selectionChanged()
          return .none
        }
      }
    Reduce { state, action in
      switch action {
      case .binding:
        return .none

      case .doneTapped:
        return .run { _ in await dismiss() }

      case .pageTapped(let surfaceID):
        state.select(surfaceID)
        return .none

      case .showTerminalTapped:
        state.modeOverrides[state.selection] = .terminal
        state.refreshLive()
        return .none

      case .showChatTapped:
        state.modeOverrides[state.selection] = .chat
        state.refreshLive()
        return .none

      case .live(.presented(.chat(.delegate(.openTerminal(let surfaceID, _))))):
        state.modeOverrides[surfaceID] = .terminal
        state.refreshLive()
        return .none

      case .live:
        return .none
      }
    }
    .ifLet(\.$live, action: \.live)
  }
}

extension WorktreePagerFeature.Live.State: Equatable {}
