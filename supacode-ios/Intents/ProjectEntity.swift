import AppIntents
import SupacodeRemoteKit

/// Fork (remote voice): a project on the Mac, as Siri and Shortcuts name it.
struct ProjectEntity: AppEntity {
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Project"
  static let defaultQuery = ProjectQuery()

  /// `RemoteProject.id`.
  var id: String

  @Property(title: "Name")
  var name: String

  var path: String

  var displayRepresentation: DisplayRepresentation {
    DisplayRepresentation(title: "\(name)", subtitle: "\(path)")
  }

  init(_ project: RemoteProject) {
    id = project.id
    path = project.path
    name = project.name
  }
}

struct ProjectQuery: EntityStringQuery, EnumerableEntityQuery {
  private var session: SpokenSession { SpokenSession() }

  func allEntities() async throws -> [ProjectEntity] {
    if SiriRehearsal.isOn { return SiriRehearsal.projects.map(ProjectEntity.init) }
    return await session.projects().map(ProjectEntity.init)
  }

  func suggestedEntities() async throws -> [ProjectEntity] { try await allEntities() }

  func entities(for identifiers: [ProjectEntity.ID]) async throws -> [ProjectEntity] {
    try await allEntities().filter { identifiers.contains($0.id) }
  }

  func entities(matching string: String) async throws -> [ProjectEntity] {
    if SiriRehearsal.isOn {
      switch RepositoryMatcher(projects: SiriRehearsal.projects).match(string) {
      case .confident(let project): return [ProjectEntity(project)]
      case .ambiguous(let projects): return projects.map(ProjectEntity.init)
      case .none: return []
      }
    }
    return await session.candidates(for: string).map(ProjectEntity.init)
  }
}
