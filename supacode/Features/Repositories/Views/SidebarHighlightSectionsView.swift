import ComposableArchitecture
import SupacodeSettingsShared
import SupacodeUI
import SwiftUI

/// Pinned / Active highlight section renderer. Receives an already-ordered
/// row ID list from `SidebarStructure` and just lays it out; no per-leaf
/// classification or sort runs here.
struct SidebarHighlightSection: View {
  let kind: SidebarStructure.HighlightKind
  let rowIDs: [Worktree.ID]
  let store: StoreOf<RepositoriesFeature>
  let terminalManager: WorktreeTerminalManager
  let repositoryHighlightByID: [Repository.ID: SidebarHighlightRepoTag]
  /// Hint string to render in the row's trailing slot, keyed by `Worktree.ID`.
  /// Empty when Cmd isn't pressed; the caller builds it once for the whole
  /// composed hotkey order.
  let shortcutHintByID: [Worktree.ID: String]

  var body: some View {
    Section {
      ForEach(rowIDs, id: \.self) { rowID in
        if kind == .recent {
          SidebarRecentRow(rowID: rowID, store: store, repositoryHighlightByID: repositoryHighlightByID)
        } else {
          SidebarHighlightRow(
            rowID: rowID,
            store: store,
            terminalManager: terminalManager,
            repositoryHighlightByID: repositoryHighlightByID,
            shortcutHint: shortcutHintByID[rowID]
          )
        }
      }
    } header: {
      HStack(spacing: 4) {
        Text(kind.title)
        SidebarHighlightHeaderDot(color: kind.indicatorColor)
      }
      .appFontInheriting(.subheadline, weight: .semibold)
    }
  }
}

extension SidebarStructure.HighlightKind {
  var indicatorColor: Color {
    switch self {
    case .pinned: .orange
    case .active: .blue
    case .recent: .purple
    }
  }
}

/// Colored dot shown after a highlight section title and reused after each
/// bucket label in the per-repo hoist summary line.
struct SidebarHighlightHeaderDot: View {
  let color: Color
  @Environment(\.pixelLength) private var pixelLength

  var body: some View {
    Circle()
      .fill(color.opacity(0.6))
      .overlay(Circle().stroke(color, lineWidth: pixelLength))
      .frame(width: 6, height: 6)
      .accessibilityHidden(true)
  }
}

/// Single highlight-section row. Resolves its repo identity via per-leaf
/// scope so observation stays bounded to the leaf, then forwards into
/// `SidebarItemRow` for the actual draw. Extracted as a struct so each row
/// gets its own SwiftUI identity (per "view subviews as structs").
private struct SidebarHighlightRow: View {
  let rowID: SidebarItemID
  @Bindable var store: StoreOf<RepositoriesFeature>
  let terminalManager: WorktreeTerminalManager
  let repositoryHighlightByID: [Repository.ID: SidebarHighlightRepoTag]
  let shortcutHint: String?

  var body: some View {
    let highlight =
      store.scope(state: \.sidebarItems[id: rowID], action: \.sidebarItems[id: rowID])
      .flatMap { repositoryHighlightByID[$0.state.repositoryID] }
    SidebarItemRow(
      rowID: rowID,
      store: store,
      terminalManager: terminalManager,
      isRepositoryRemoving: false,
      hideSubtitle: false,
      moveMode: .alwaysDisabled,
      shortcutHint: shortcutHint,
      highlightSubtitle: highlight
    )
  }
}

/// Fork (sidebar recents): shortcut to a recently selected worktree. The row
/// itself still lives in its repository section, so this one carries no
/// `.tag` or `.id`: it stays out of selection, arrow-key navigation, and
/// reveal-scrolling, and a click just selects the real row.
private struct SidebarRecentRow: View {
  let rowID: SidebarItemID
  let store: StoreOf<RepositoriesFeature>
  let repositoryHighlightByID: [Repository.ID: SidebarHighlightRepoTag]

  var body: some View {
    if let itemStore = store.scope(state: \.sidebarItems[id: rowID], action: \.sidebarItems[id: rowID]) {
      let row = itemStore.state.rowPresentation(
        SidebarRowPlacement(highlight: repositoryHighlightByID[itemStore.state.repositoryID])
      )
      Button {
        store.send(.selectWorktree(rowID, focusTerminal: true))
      } label: {
        SidebarRowContent(row: row)
          .contentShape(.interaction, .rect)
      }
      .buttonStyle(.plain)
      .moveDisabled(true)
      .help("Switch to \(row.title)")
    }
  }
}
