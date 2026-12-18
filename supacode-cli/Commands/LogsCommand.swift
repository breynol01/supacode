import ArgumentParser
import Foundation
import SupacodeRemoteKit

/// Fork (activity log): reads the Mac's activity log and what Supacode Remote
/// devices uploaded, and prints what's worth a look. Works without the app
/// running, so a scheduled job can call it. Links `SupacodeRemoteKit` for
/// `ActivityEvent` / `ActivityDigest`, the same code the apps write with.
struct LogsCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "logs",
    abstract: "Read Supacode's activity log.",
    subcommands: [Digest.self, Paths.self]
  )

  /// Days of history read before the window, as the baseline for "new".
  static let historyDays = 14

  struct Digest: ParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Summarize problems, crashes, slow actions and friction for a window.",
      discussion: """
        Reads ~/Library/Logs/Supacode (the Mac app) and ~/Library/Logs/SupacodeRemote/<device> \
        (Supacode Remote). Each problem carries a [sig:…] id that stays the same across days.
        """
    )

    @Option(name: .long, help: "Window ending now: 30m, 24h, 7d.")
    var since: String = "24h"

    func validate() throws {
      guard LogsCommand.interval(since) != nil else {
        throw ValidationError("--since takes a number and m, h or d, such as 24h.")
      }
    }

    func run() throws {
      let now = Date()
      let length = LogsCommand.interval(since) ?? 86_400
      let window = DateInterval(start: now.addingTimeInterval(-length), end: now)
      let sources = ActivitySources()
      let earliest = window.start.addingTimeInterval(-Double(LogsCommand.historyDays) * 86_400)
      let digest = ActivityDigest(
        events: sources.events(since: earliest), reports: sources.reports(), window: window)
      print(digest.markdown(), terminator: "")
    }
  }

  struct Paths: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Print where the activity logs are read from.")

    func run() throws {
      let sources = ActivitySources()
      print("mac: \(sources.macDirectory.path)")
      print("devices: \(sources.devicesDirectory.path)")
    }
  }

  /// `30m`, `24h`, `7d` in seconds.
  static func interval(_ text: String) -> TimeInterval? {
    guard let unit = text.last, let value = Double(text.dropLast()), value > 0 else { return nil }
    switch unit {
    case "m": return value * 60
    case "h": return value * 3_600
    case "d": return value * 86_400
    default: return nil
    }
  }
}

/// The Mac's activity files and each device's uploads.
nonisolated struct ActivitySources {
  let macDirectory: URL
  let devicesDirectory: URL

  init(environment: [String: String] = ProcessInfo.processInfo.environment) {
    if let override = environment["SUPACODE_ACTIVITY_LOG_DIR"], !override.isEmpty {
      macDirectory = URL(filePath: override, directoryHint: .isDirectory)
    } else {
      macDirectory = URL(filePath: RemoteDoctor.home(environment), directoryHint: .isDirectory)
        .appending(path: "Library/Logs/Supacode", directoryHint: .isDirectory)
    }
    devicesDirectory = RemoteDiagnosticsStore(environment: environment).root
  }

  private var deviceFolders: [URL] {
    let contents =
      (try? FileManager.default.contentsOfDirectory(
        at: devicesDirectory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
    return contents.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
      .sorted { $0.lastPathComponent < $1.lastPathComponent }
  }

  /// Events on or after `date`'s UTC day, from the Mac and every device. A
  /// device's events take its folder name as their source.
  func events(since date: Date) -> [ActivityEvent] {
    let firstDay = ActivityLogWriter.day(of: date)
    func read(_ directory: URL, source: String?) -> [ActivityEvent] {
      ActivityLogWriter.files(in: directory)
        .filter { (ActivityLogWriter.day(ofFileName: $0.lastPathComponent) ?? "") >= firstDay }
        .flatMap { url in
          ActivityEvent.parse(lines: (try? Data(contentsOf: url)) ?? Data()).map { event in
            guard let source else { return event }
            var event = event
            event.source = source
            return event
          }
        }
    }
    var events = read(macDirectory, source: nil)
    for folder in deviceFolders {
      events += read(folder, source: folder.lastPathComponent)
    }
    return events
  }

  /// Crash, hang and unclean-exit files the devices uploaded.
  func reports() -> [ActivityDigest.Report] {
    var reports: [ActivityDigest.Report] = []
    for folder in deviceFolders {
      let files =
        (try? FileManager.default.contentsOfDirectory(
          at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])) ?? []
      for url in files {
        let name = url.lastPathComponent
        // The name holds when the phone wrote it; the file date is when it arrived.
        let modified =
          ActivityDigest.Report.date(fromName: name)
          ?? (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
          ?? .distantPast
        let report = ActivityDigest.Report(source: folder.lastPathComponent, name: name, modified: modified)
        guard report.kind != "diagnostic" else { continue }
        reports.append(report)
      }
    }
    return reports
  }
}
