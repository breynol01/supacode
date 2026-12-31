import OSLog
import SupacodeRemoteKit  // Fork (activity log)

public nonisolated struct SupaLogger: Sendable {
  private let category: String
  #if !DEBUG
    private let logger: Logger
  #endif

  public init(_ category: String) {
    self.category = category
    #if !DEBUG
      self.logger = Logger(subsystem: Bundle.main.bundleIdentifier!, category: category)
    #endif
  }

  public func debug(_ message: String) {
    #if DEBUG
      print("[\(category)] \(message)")
    #else
      logger.notice("\(message, privacy: .public)")
    #endif
  }

  public func info(_ message: String) {
    #if DEBUG
      print("[\(category)] \(message)")
    #else
      logger.notice("\(message, privacy: .public)")
    #endif
  }

  public func warning(_ message: String) {
    ActivityLog.log(.warning, category: category, message: message)  // Fork (activity log)
    #if DEBUG
      print("[\(category)] \(message)")
    #else
      logger.warning("\(message, privacy: .public)")
    #endif
  }

  public func error(_ message: String) {
    ActivityLog.log(.error, category: category, message: message)  // Fork (activity log)
    #if DEBUG
      print("[\(category)] \(message)")
    #else
      logger.error("\(message, privacy: .public)")
    #endif
  }
}
