import Foundation
import IdentifiedCollections
import OrderedCollections
import Sharing
import SupacodeRemoteKit
import SupacodeSettingsShared

// Fork (shared sidebar): the Mac's sidebar, projected for Supacode Remote.
extension RepositoriesFeature.State {
  /// The sidebar as the Mac computes it, with Pinned and Active always hoisted
  /// (as the menu bar does) so the phone gets them whatever the Mac's grouping
  /// toggles say. Built at query time only: never from a view or the reducer's
  /// post-reduce hook, so it adds no per-tick work.
  ///
  /// Collapsed repository groups still carry their repositories, built from
  /// the group's leaf rows, so the phone can expand them locally.
  func sidebarPresentation(hideSubtitleOnMatch: Bool = true) -> SidebarPresentation {
    @Shared(.sidebarSectionSort) var sectionSort
    let structure = computeSidebarStructure(groupPinned: true, groupActive: true, sectionSort: sectionSort)
    var sections: [SidebarPresentation.Section] = []
    var rows: [String: SidebarRowPresentation] = [:]

    func addRows(_ ids: [Worktree.ID], placement: (SidebarItemFeature.State) -> SidebarRowPlacement) -> [String] {
      ids.compactMap { id in
        guard let item = sidebarItems[id: id] else { return nil }
        let row = item.rowPresentation(placement(item))
        rows[row.id] = row
        return row.id
      }
    }

    func repository(_ repositoryID: Repository.ID, rowIDs: [String]) -> SidebarPresentation.Repository? {
      guard let repository = repositories[id: repositoryID] else { return nil }
      let section = sidebar.sections[repositoryID]
      let summary = structure.hoistSummaryByRepositoryID[repositoryID]
      return SidebarPresentation.Repository(
        id: WorktreeStatusQueryResponse.encoded(id: repositoryID.rawValue),
        title: Repository.sidebarDisplayName(custom: section?.title, fallback: repository.name),
        tint: section?.color?.presentation,
        hostLabel: repository.host?.displayAuthority,
        isGitRepository: repository.isGitRepository,
        rowIDs: rowIDs,
        hoistedPinnedCount: summary?.pinnedCount ?? 0,
        hoistedActiveCount: summary?.activeCount ?? 0
      )
    }

    let highlightPlacement: (SidebarItemFeature.State) -> SidebarRowPlacement = { item in
      SidebarRowPlacement(
        hideSubtitleOnMatch: hideSubtitleOnMatch,
        highlight: structure.repositoryHighlightByID[item.repositoryID]
      )
    }

    for section in structure.sections {
      switch section {
      case .highlight(.pinned, let ids):
        sections.append(.pinned(rowIDs: addRows(ids, placement: highlightPlacement)))

      case .highlight(.active, let ids):
        sections.append(.active(rowIDs: addRows(ids, placement: highlightPlacement)))

      case .repositoryGroup(let name, let isCollapsed, _, let leafIDs):
        let members = repositoryIDs(inGroup: name, structure: structure)
        sections.append(
          .repositoryGroup(
            name: name,
            isCollapsed: isCollapsed,
            repositoryIDs: members.map { WorktreeStatusQueryResponse.encoded(id: $0.rawValue) }
          )
        )
        // A collapsed group omits its repositories from `structure.sections`.
        guard isCollapsed else { continue }
        let visibleLeaves = leafIDs.filter { !structure.hoistedRowIDs.contains($0) }
        for repositoryID in members {
          let ids = visibleLeaves.filter { sidebarItems[id: $0]?.repositoryID == repositoryID }
          let rowIDs = addRows(ids) { _ in SidebarRowPlacement(hideSubtitleOnMatch: hideSubtitleOnMatch) }
          if let entry = repository(repositoryID, rowIDs: rowIDs) {
            sections.append(.repository(entry))
          }
        }

      case .repository(let repositoryID, let groups):
        var rowIDs: [String] = []
        for group in groups {
          rowIDs += addRows(group.rowIDs) { _ in
            SidebarRowPlacement(hideSubtitle: group.hideSubtitle, hideSubtitleOnMatch: hideSubtitleOnMatch)
          }
        }
        if let entry = repository(repositoryID, rowIDs: rowIDs) {
          sections.append(.repository(entry))
        }

      case .folder(let repositoryID, let rowID):
        let rowIDs = addRows([rowID]) { _ in SidebarRowPlacement(hideSubtitleOnMatch: hideSubtitleOnMatch) }
        if let entry = repository(repositoryID, rowIDs: rowIDs) {
          sections.append(.repository(entry))
        }

      // Recents is Mac-only for now; this pass never asks for it.
      case .highlight(.recent, _), .failedRepository, .environmentBlockedRepository, .placeholder:
        continue
      }
    }
    return SidebarPresentation(sections: sections, rows: rows)
  }

  /// Members of a repository group, in the Mac's repository order.
  private func repositoryIDs(inGroup name: String, structure: SidebarStructure) -> [Repository.ID] {
    let ordered = structure.reorderableRepositoryIDs.filter { structure.repositoryGroupByID[$0] == name }
    guard ordered.isEmpty else { return ordered }
    // Collapsed members may be missing from the reorderable list; fall back to
    // the persisted group assignment in sidebar order.
    return sidebar.sections.keys.filter { sidebar.sections[$0]?.group == name && repositories[id: $0] != nil }
  }
}
