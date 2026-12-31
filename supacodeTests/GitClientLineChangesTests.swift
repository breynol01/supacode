import Foundation
import Testing

@testable import SupacodeSettingsShared
@testable import supacode

actor LineChangesShellCallStore {
  private(set) var calls: [[String]] = []

  func record(_ arguments: [String]) {
    calls.append(arguments)
  }
}

struct GitClientLineChangesTests {
  @Test func lineChangesUsesShortstatAndParsesOutput() async {
    let store = LineChangesShellCallStore()
    let output = " 1 file changed, 12 insertions(+), 3 deletions(-)\n"
    let shell = ShellClient(
      run: { _, arguments, _ in
        await store.record(arguments)
        return ShellOutput(stdout: output, stderr: "", exitCode: 0)
      },
      runLoginImpl: { _, _, _, _ in ShellOutput(stdout: "", stderr: "", exitCode: 0) }
    )
    let client = GitClient(shell: shell)

    let changes = await client.lineChanges(at: URL(fileURLWithPath: "/tmp/repo"))

    #expect(changes?.added == 12)
    #expect(changes?.removed == 3)
    let calls = await store.calls
    #expect(calls.count == 1)
    let args = calls[0]
    #expect(args.first == "git")
    #expect(args.contains("--no-optional-locks"))
    #expect(args.contains("diff"))
    #expect(args.contains("HEAD"))
    #expect(args.contains("--shortstat"))
    #expect(!args.contains("--numstat"))
  }

  @Test func lineChangesHandlesMissingDeletions() async {
    let output = " 1 file changed, 5 insertions(+)\n"
    let shell = ShellClient(
      run: { _, _, _ in ShellOutput(stdout: output, stderr: "", exitCode: 0) },
      runLoginImpl: { _, _, _, _ in ShellOutput(stdout: "", stderr: "", exitCode: 0) }
    )
    let client = GitClient(shell: shell)

    let changes = await client.lineChanges(at: URL(fileURLWithPath: "/tmp/repo"))

    #expect(changes?.added == 5)
    #expect(changes?.removed == 0)
  }

  @Test func lineChangesParsesShortstatLine() async {
    let output = "1 file changed, 10 insertions(+), 4 deletions(-)\n"
    let shell = ShellClient(
      run: { _, _, _ in ShellOutput(stdout: output, stderr: "", exitCode: 0) },
      runLoginImpl: { _, _, _, _ in ShellOutput(stdout: "", stderr: "", exitCode: 0) }
    )
    let client = GitClient(shell: shell)

    let changes = await client.lineChanges(at: URL(fileURLWithPath: "/tmp/repo"))

    #expect(changes?.added == 10)
    #expect(changes?.removed == 4)
  }

  @Test func lineChangesHandlesEmptyOutput() async {
    let shell = ShellClient(
      run: { _, _, _ in ShellOutput(stdout: "\n", stderr: "", exitCode: 0) },
      runLoginImpl: { _, _, _, _ in ShellOutput(stdout: "", stderr: "", exitCode: 0) }
    )
    let client = GitClient(shell: shell)

    let changes = await client.lineChanges(at: URL(fileURLWithPath: "/tmp/repo"))

    #expect(changes?.added == 0)
    #expect(changes?.removed == 0)
  }

  @Test func lineChangesSkipsWhenIndexLocked() async throws {
    let fileManager = FileManager.default
    let tempRoot = fileManager.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? fileManager.removeItem(at: tempRoot) }
    let gitDirectory = tempRoot.appending(path: ".git")
    try fileManager.createDirectory(at: gitDirectory, withIntermediateDirectories: true)
    let headURL = gitDirectory.appending(path: "HEAD")
    try "ref: refs/heads/main\n".write(to: headURL, atomically: true, encoding: .utf8)
    let lockURL = gitDirectory.appending(path: "index.lock")
    try Data().write(to: lockURL)
    let store = LineChangesShellCallStore()
    let shell = ShellClient(
      run: { _, arguments, _ in
        await store.record(arguments)
        return ShellOutput(stdout: "", stderr: "", exitCode: 0)
      },
      runLoginImpl: { _, _, _, _ in ShellOutput(stdout: "", stderr: "", exitCode: 0) }
    )
    let client = GitClient(shell: shell)

    let changes = await client.lineChanges(at: tempRoot)

    #expect(changes == nil)
    let calls = await store.calls
    #expect(calls.isEmpty)
  }

  nonisolated private static let unbornHeadStderr =
    "fatal: ambiguous argument 'HEAD': unknown revision or path not in the working tree."

  @Test func lineChangesDiffsAgainstEmptyTreeOnUnbornHead() async {
    let store = LineChangesShellCallStore()
    let shell = ShellClient(
      run: { _, arguments, _ in
        await store.record(arguments)
        guard arguments.contains("--cached") else {
          throw ShellClientError(
            command: "git diff", stdout: "", stderr: Self.unbornHeadStderr, exitCode: 128)
        }
        return ShellOutput(stdout: " 2 files changed, 7 insertions(+)\n", stderr: "", exitCode: 0)
      },
      runLoginImpl: { _, _, _, _ in ShellOutput(stdout: "", stderr: "", exitCode: 0) }
    )
    let client = GitClient(shell: shell)

    let changes = await client.lineChanges(at: URL(fileURLWithPath: "/tmp/repo"))

    #expect(changes?.added == 7)
    #expect(changes?.removed == 0)
    let calls = await store.calls
    #expect(calls.count == 2)
    #expect(calls.last?.contains("4b825dc642cb6eb9a060e54bf8d69288fbee4904") == true)
    #expect(calls.last?.contains("--no-optional-locks") == true)
  }

  @Test func lineChangesStillFailsOutsideARepository() async {
    let store = LineChangesShellCallStore()
    let shell = ShellClient(
      run: { _, arguments, _ in
        await store.record(arguments)
        throw ShellClientError(
          command: "git diff",
          stdout: "",
          stderr: "fatal: not a git repository (or any of the parent directories): .git",
          exitCode: 128
        )
      },
      runLoginImpl: { _, _, _, _ in ShellOutput(stdout: "", stderr: "", exitCode: 0) }
    )
    let client = GitClient(shell: shell)

    let changes = await client.lineChanges(at: URL(fileURLWithPath: "/tmp/repo"))

    #expect(changes == nil)
    let calls = await store.calls
    #expect(calls.count == 1)
  }

  @Test(arguments: [(nil, false), (128, true), (1, false), (127, false)] as [(Int32?, Bool)])
  func onlyGitExit128MarksARepositoryUnreadable(exitCode: Int32?, isUnreadable: Bool) async {
    let shell = ShellClient(
      run: { _, _, _ in
        if let exitCode {
          throw ShellClientError(command: "git rev-parse", stdout: "", stderr: "fatal", exitCode: exitCode)
        }
        return ShellOutput(stdout: ".git\n", stderr: "", exitCode: 0)
      },
      runLoginImpl: { _, _, _, _ in ShellOutput(stdout: "", stderr: "", exitCode: 0) }
    )
    #expect(await GitClient(shell: shell).isRepositoryUnreadable(URL(fileURLWithPath: "/tmp/repo")) == isUnreadable)
  }

  @Test func symbolicHeadBranchNamesAnUnbornBranch() async {
    let shell = ShellClient(
      run: { _, arguments, _ in
        guard arguments.contains("symbolic-ref") else {
          throw ShellClientError(
            command: "git rev-parse", stdout: "HEAD", stderr: Self.unbornHeadStderr, exitCode: 128)
        }
        return ShellOutput(stdout: "main\n", stderr: "", exitCode: 0)
      },
      runLoginImpl: { _, _, _, _ in ShellOutput(stdout: "", stderr: "", exitCode: 0) }
    )
    let client = GitClient(shell: shell)

    let branch = await client.symbolicHeadBranch(at: URL(fileURLWithPath: "/tmp/repo"))

    #expect(branch == "main")
  }

  @Test func symbolicHeadBranchKeepsDetachedHeadResult() async {
    let shell = ShellClient(
      run: { _, arguments, _ in
        if arguments.contains("symbolic-ref") {
          throw ShellClientError(
            command: "git symbolic-ref",
            stdout: "",
            stderr: "fatal: ref HEAD is not a symbolic ref",
            exitCode: 128
          )
        }
        return ShellOutput(stdout: "HEAD\n", stderr: "", exitCode: 0)
      },
      runLoginImpl: { _, _, _, _ in ShellOutput(stdout: "", stderr: "", exitCode: 0) }
    )
    let client = GitClient(shell: shell)

    let branch = await client.symbolicHeadBranch(at: URL(fileURLWithPath: "/tmp/repo"))

    #expect(branch == "HEAD")
  }

  @Test func symbolicHeadBranchIsNilOutsideARepository() async {
    let shell = ShellClient(
      run: { _, _, _ in
        throw ShellClientError(
          command: "git",
          stdout: "",
          stderr: "fatal: not a git repository (or any of the parent directories): .git",
          exitCode: 128
        )
      },
      runLoginImpl: { _, _, _, _ in ShellOutput(stdout: "", stderr: "", exitCode: 0) }
    )
    let client = GitClient(shell: shell)

    let branch = await client.symbolicHeadBranch(at: URL(fileURLWithPath: "/tmp/repo"))

    #expect(branch == nil)
  }

  @Test func failureCauseClassifiesGitDiagnostics() {
    #expect(GitFailureCause(output: Self.unbornHeadStderr) == .unbornHead)
    #expect(GitFailureCause(output: "fatal: invalid object name 'HEAD'.") == .unbornHead)
    #expect(
      GitFailureCause(output: "fatal: not a git repository (or any of the parent directories): .git")
        == .notARepo)
    #expect(
      GitFailureCause(output: "fatal: cannot change to '/tmp/gone': No such file or directory")
        == .missingPath)
    #expect(GitFailureCause(output: "fatal: ref HEAD is not a symbolic ref") == .unknown)
    #expect(GitFailureCause(output: "") == .unknown)
  }
}
