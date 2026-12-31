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

/// Siri finds a spoken name in the full list, so this must stay enumerable:
/// without the list it couldn't find any project (iPhone, 2026-12-31).
struct ProjectQuery: EntityStringQuery, EnumerableEntityQuery {
  private var session: SpokenSession { SpokenSession() }

  func projects() async -> [RemoteProject] {
    SiriRehearsal.isOn ? SiriRehearsal.projects : await session.projects()
  }

  func allEntities() async throws -> [ProjectEntity] { await projects().map(ProjectEntity.init) }

  /// The projects to ask about when Siri's pick isn't certain.
  func doubts(about entity: ProjectEntity, said: String?) async -> [ProjectEntity] {
    let projects = await projects()
    guard let project = projects.first(where: { $0.id == entity.id }) else { return [] }
    return RepositoryMatcher(projects: projects).doubts(about: project, said: said).map(ProjectEntity.init)
  }

  func suggestedEntities() async throws -> [ProjectEntity] { try await allEntities() }

  func entities(for identifiers: [ProjectEntity.ID]) async throws -> [ProjectEntity] {
    try await allEntities().filter { identifiers.contains($0.id) }
  }

  func entities(matching string: String) async throws -> [ProjectEntity] {
    if SiriRehearsal.isOn {
      let matcher = RepositoryMatcher(projects: SiriRehearsal.projects)
      if let named = matcher.wholeName(string) { return [ProjectEntity(named)] }
      switch matcher.match(string) {
      case .confident(let project): return [ProjectEntity(project)]
      case .ambiguous(let projects): return projects.map(ProjectEntity.init)
      case .none: return []
      }
    }
    return await session.candidates(for: string).map(ProjectEntity.init)
  }
}
