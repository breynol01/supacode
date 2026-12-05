import Foundation
import Testing

@testable import SupacodeSettingsShared
@testable import supacode

struct AgentContextOSCTests {
  // MARK: - parse.

  @Test func parsesAContextSignal() {
    let signal = AgentPresenceOSC.parseContext(id: "claude", metadata: "kind=context;used=42")
    #expect(signal == .init(agent: "claude", usedPercent: 42))
    #expect(AgentPresenceOSC.isContextMetadata("kind=context;used=42"))
    #expect(!AgentPresenceOSC.isNotifyMetadata("kind=context;used=42"))
  }

  @Test func anEmptyFigureMeansNoFigureYet() {
    let signal = AgentPresenceOSC.parseContext(id: "claude", metadata: "kind=context;used=")
    #expect(signal == .init(agent: "claude", usedPercent: nil))
  }

  @Test func clampsOutOfRangeFigures() {
    #expect(AgentPresenceOSC.parseContext(id: "claude", metadata: "kind=context;used=140")?.usedPercent == 100)
    #expect(AgentPresenceOSC.parseContext(id: "claude", metadata: "kind=context;used=-3")?.usedPercent == 0)
  }

  @Test func rejectsMalformedContextSignals() {
    #expect(AgentPresenceOSC.parseContext(id: "claude", metadata: "kind=context;used=abc") == nil)
    #expect(AgentPresenceOSC.parseContext(id: "claude", metadata: "kind=context") == nil)
    #expect(AgentPresenceOSC.parseContext(id: "claude", metadata: "kind=notify;used=4") == nil)
    #expect(AgentPresenceOSC.parseContext(id: "", metadata: "kind=context;used=4") == nil)
  }

  @Test func presenceParseRejectsContextMetadata() {
    #expect(AgentPresenceOSC.parse(id: "claude", metadata: "kind=context;used=42") == nil)
  }

  // MARK: - Attribution.

  @Test func contextUsageAttributesToReceivingSurface() {
    let surfaceID = UUID()
    let result = AgentSignal.contextUsage(
      id: "claude", metadata: "kind=context;used=7", surfaceID: surfaceID, surfaceExists: true)
    #expect(result == .success(AgentContextUsage(agent: .claude, surfaceID: surfaceID, usedPercent: 7)))
  }

  @Test func contextUsageDropsUnknownSurfaceAndAgent() {
    #expect(
      AgentSignal.contextUsage(id: "claude", metadata: "kind=context;used=7", surfaceID: UUID(), surfaceExists: false)
        == .failure(.unknownSurface))
    #expect(
      AgentSignal.contextUsage(id: "nobody", metadata: "kind=context;used=7", surfaceID: UUID(), surfaceExists: true)
        == .failure(.parseFailed))
  }

  // MARK: - Status line extractor.

  private func extract(_ json: String) throws -> String {
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/awk")
    process.arguments = [AgentPresenceOSC.contextUsedAwk]
    process.environment = ["LC_ALL": "C"]
    let input = Pipe()
    let output = Pipe()
    process.standardInput = input
    process.standardOutput = output
    try process.run()
    input.fileHandleForWriting.write(Data(json.utf8))
    try input.fileHandleForWriting.close()
    process.waitUntilExit()
    return String(bytes: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
  }

  @Test func extractsTheContextWindowFigureNotTheRateLimitOne() throws {
    let json = """
      {"rate_limits":{"five_hour":{"used_percentage":91}},\
      "context_window":{"current_usage":{"input_tokens":5,"note":"}{"},\
      "used_percentage":42.6,"context_window_size":200000}}
      """
    #expect(try extract(json) == "43")
  }

  @Test func reportsANullFigureAsN() throws {
    let json = #"{"context_window":{"used_percentage":null,"current_usage":null},"rate_limits":{"used_percentage":9}}"#
    #expect(try extract(json) == "n")
  }

  @Test func printsNothingWithoutAContextWindow() throws {
    #expect(try extract(#"{"rate_limits":{"used_percentage":9}}"#) == "")
  }

  @Test func handlesPrettyPrintedJSON() throws {
    let json = """
      {
        "context_window": {
          "total_input_tokens": 1,
          "used_percentage": 7
        }
      }
      """
    #expect(try extract(json) == "7")
  }

  @Test func statusLineCommandIsGuardedAndMarked() {
    let command = AgentPresenceOSC.emitContextShell(agent: .claude)
    #expect(command.hasPrefix(#"[ -n "${SUPACODE_SURFACE_ID:-}" ]"#))
    #expect(command.hasSuffix(AgentPresenceOSC.statusLineOwnershipMarker))
    #expect(command.contains("kind=context;used=%s"))
  }

  @Test func statusLineCommandIsInertOutsideSupacode() throws {
    let process = Process()
    process.executableURL = URL(filePath: "/bin/sh")
    process.arguments = ["-c", AgentPresenceOSC.emitContextShell(agent: .claude)]
    process.environment = [:]
    let input = Pipe()
    let output = Pipe()
    process.standardInput = input
    process.standardOutput = output
    try process.run()
    input.fileHandleForWriting.write(Data(#"{"context_window":{"used_percentage":5}}"#.utf8 + [0x0a]))
    try input.fileHandleForWriting.close()
    process.waitUntilExit()
    #expect(process.terminationStatus == 0)
    #expect(output.fileHandleForReading.readDataToEndOfFile().isEmpty)
  }
}
