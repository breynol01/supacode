// Siri's test framework is in the device SDK only.
#if canImport(SiriEvaluations)
  import AppIntentsTesting
  import SiriEvaluations
  import XCTest

  /// Fork (remote voice): speaks scripted requests to Siri on a real phone and
  /// writes down what it did. The app rehearses, so no session is started. Siri
  /// AI isn't in the Simulator: run `make test-ios-siri` with the phone unlocked.
  @available(iOS 27.3, *)
  final class SiriDeviceTests: XCTestCase {
    private struct Request: Sendable {
      var says: String
      /// Words the message must hold, exactly as said; nil when none was given.
      var message: String?
      /// Nil when Siri should ask which project.
      var project: String?
      /// What the person answers when Siri asks which project.
      var answer: String?
    }

    private static let requests: [Request] = [
      Request(
        says:
          "In Supacode, start a session in Orchard. Let's work on the retry logic for blocked jobs.",
        message: "work on the retry logic for blocked jobs", project: "orchard"),
      Request(
        says:
          "In Supacode, start a new session in the Lighthouse project and fix the flaky login test",
        message: "fix the flaky login test", project: "lighthouse"),
      Request(
        says: """
          Could you go ahead and start a new session in the Orchard project in Supacode? Let's go ahead and start working \
          on this new thing where, um, the export button sometimes does nothing on the first click, and I think it's \
          because the handler gets attached twice, so look into that before you change anything.
          """,
        message: "the export button sometimes does nothing on the first click", project: "orchard"),
      Request(
        says:
          "Use Supacode to start working on the website: make the footer links open in a new tab",
        message: "make the footer links open in a new tab", project: "acme-website"),
      Request(
        says: "In Supacode, begin a session in synth MCP about reconnecting the socket after sleep",
        message: "reconnecting the socket after sleep", project: "synth-MCP"),
      Request(
        says: "In Super Code, start a session in Orchard, let's rename the settings page",
        message: "rename the settings page", project: "orchard"),
      Request(
        says: "In Supacode Remote, start a session in Orchard, let's rename the settings page",
        message: "rename the settings page", project: "orchard"),
      Request(
        says: "Ask Supacode to open a session in Orion agent and tidy up the logs",
        message: "tidy up the logs", project: "orion-agent"),
      Request(
        says: "In Supacode, start a session in the Acme project, let's update the copyright year",
        message: nil, project: nil),
      Request(
        says: "In Supacode, start a session in synth, let's bump the version", message: nil,
        project: nil),
      // "orion" is a whole name and part of "orion-agent": Siri asks, and the answer picks.
      Request(
        says: "In Supacode, start a session in Orion, let's tidy up the logs",
        message: "tidy up the logs", project: "\"orion\"", answer: "Orion"),
      Request(
        says: "In Supacode, start a session in Orion, let's tidy up the logs",
        message: "tidy up the logs", project: "orion-agent", answer: "Orion agent"),
    ]

    private var bundleID: String {
      (Bundle(for: Self.self).bundleIdentifier ?? "").replacingOccurrences(of: ".uitests", with: "")
    }

    @MainActor func testStartSessionRequests() async throws {
      try XCTSkipUnless(
        ProcessInfo.processInfo.environment["SUPACODE_SIRI"] == "1", "run with make test-ios-siri")
      try launch(argument: "-supacode-siri-rehearsal-on")
      let start = IntentDefinitions(bundleIdentifier: bundleID).intents["StartSessionIntent"]
      // `make test-ios-siri SIRI_ONLY="orion|synth" SIRI_REPEAT=5` repeats the matching requests.
      let environment = ProcessInfo.processInfo.environment
      let only = environment["SUPACODE_SIRI_ONLY"].flatMap { $0.isEmpty ? nil : $0.lowercased().split(separator: "|") }
      let matching = Self.requests.filter { request in 
        only?.contains { request.says.lowercased().contains($0) } ?? true
      }
      let count = environment["SUPACODE_SIRI_REPEAT"].flatMap(Int.init) ?? 1
      let requests = Array(repeating: matching, count: count).flatMap(\.self)
      var report: [String] = []
      var passed = 0
      for request in requests {
        let turn = UserTurn(request.says) { Calls { start } }
        let answer = request.answer.map { UserTurn($0) { Calls { start } } }
        let scenario = SiriScenario {
          turn
          if let answer { answer }
        }
        var ok = false
        report.append("SAID     \(request.says)   [\(Date().formatted(date: .omitted, time: .standard))]")
        do {
          let transcript = try await SiriService.run(scenario: scenario).siriTranscript
          var asked = true
          var calls = transcript.turn(for: turn.id)?.intentInvocations.map(\.value) ?? []
          report.append("REPLY    \(transcript.turn(for: turn.id)?.response.value ?? "-")")
          if let answer {
            asked = !calls.contains(where: \.outcome.ran)
            let result = transcript.turn(for: answer.id)
            calls += result?.intentInvocations.map(\.value) ?? []
            report.append("ANSWER   \(request.answer ?? "")")
            report.append("REPLY    \(result?.response.value ?? "-")")
          }
          for call in calls { report.append("CALL     \(call.outcome) \(call.arguments)") }
          if let project = request.project, let message = request.message {
            ok = asked && calls.contains { call in
              let values = call.arguments.values.map { $0.lowercased() }
              return call.outcome.ran && values.contains { $0.contains(message.lowercased()) }
                && values.contains { $0.contains(project.lowercased()) }
            }
          } else {
            ok = !calls.contains(where: \.outcome.ran)
          }
        } catch {
          report.append("ERROR    \(error)")
        }
        passed += ok ? 1 : 0
        report.append(ok ? "PASS\n" : "FAIL\n")
      }
      try launch(argument: "-supacode-siri-rehearsal-off")
      let text = "SIRI REPORT \(passed)/\(requests.count)\n\n" + report.joined(separator: "\n")
      print(text)
      let attachment = XCTAttachment(string: text)
      attachment.lifetime = .keepAlways
      add(attachment)
      // Siri's wording and choices vary between runs.
      XCTAssertGreaterThanOrEqual(passed * 6, requests.count * 5, text)
    }

    @MainActor private func launch(argument: String) throws {
      let app = XCUIApplication()
      app.launchArguments = ["-supacode-uitest", argument]
      app.launch()
      XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
      // Siri must find the app by name, as it does when the app isn't on screen.
      XCUIDevice.shared.press(.home)
    }
  }
#endif
