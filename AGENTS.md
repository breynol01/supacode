## Build Commands

```bash
make # this show available commands
```

Requires [mise](https://mise.jdx.dev/) for zig, swiftlint, swift-format, xcbeautify, and xcsift tooling. Run `mise install` once to fetch the pinned versions.

## Architecture

Supacode is a macOS terminal emulator that for running multiple coding agents in parallel in Git worktrees, using GhosttyKit as the underlying terminal.

### Key Dependencies

- **TCA (swift-composable-architecture)**: App state, reducers, side effects
- **GhosttyKit**: Terminal emulator (built from Zig source in ThirdParty/ghostty)
- **Sparkle**: Auto-update framework
- **swift-dependencies**: Dependency injection for TCA clients
- **PostHog**: Analytics
- **Sentry**: Error tracking

## Code Guidelines

- Target macOS 26.0+, Swift 6.0
- Before doing a big feature or when planning, consult with pfw (pointfree) skills on TCA, Observable best practices first.
- Use `@ObservableState` for TCA feature state; use `@Observable` for non-TCA shared stores; never `ObservableObject`
- Always mark `@Observable` classes with `@MainActor`
- Modern SwiftUI only: `foregroundStyle()`, `NavigationStack`, `Button` over `onTapGesture()`
- When a new logic changes in the Reducer, always add tests
- In unit tests, never use `Task.sleep`; use `TestClock` (or an injected clock) and drive time with `advance`.
- Prefer Swift-native APIs over Foundation where they exist (e.g., `replacing()` not `replacingOccurrences()`)
- Avoid `GeometryReader` when `containerRelativeFrame()` or `visualEffect()` would work
- Do not use NSNotification to communicate between reducers.
- Prefer `@Shared` directly in reducers for app storage and shared settings; do not introduce new dependency clients solely to wrap `@Shared`.
- Every main-actor class declares `nonisolated deinit` (empty, or its body wrapped in `MainActor.assumeIsolated`): a synthesized isolated deinit aborts on macOS 26.3 and earlier when released in a task-local scope (#853). Enforced by `make build-app` and `make test`; drop at macOS 26.4+.
- Use `SupaLogger` for all logging. Never use `print()` or `os.Logger` directly. `SupaLogger` prints in DEBUG and uses `os.Logger` in release.
- Avoid top-level free functions. Default to `static` methods, computed properties, or instance methods on a relevant type (enum/struct/extension). Free functions pollute the module namespace, are harder to discover, and easily drift from the inline implementation a consumer ends up writing instead. If the operation is pure and stateless, make it a `static` on a caseless `enum` or the most relevant type, not a top-level `func`.
- Closure-typed focused values invalidate the AppKit menu on every body run (closures have no Equatable conformance, so SwiftUI re-publishes every time). Always wrap menu-bar action closures with `FocusedAction<Input>` and publish via `.focusedSceneAction(_:enabled:token:perform:)` / `.focusedAction(_:enabled:token:perform:)`. The wrapper dedupes on `(isEnabled, token)`, so AppKit only rebuilds the menu when something the menu actually displays changes. Token rules in `App/Models/FocusedAction.swift`: set `token` to a hashable projection of any captured state that affects behavior; leave it `nil` when the closure captures only the store / `@State` bindings. Consumers should read the action with `@FocusedValue(\.x)` and gate with `action?.isEnabled != true`, not `action == nil`.
- Sidebar rows must not fan out invalidation. Per-row state lives in `RepositoriesFeature.State.sidebarItems` so a per-leaf mutation (notification tick, agent activity, running-script update) invalidates only that leaf, not every sibling. The view renders the cached `state.sidebarStructure` (computed in the reducer's post-reduce hook), never reading `sidebarItems[id:]` from a view body; derive per-leaf data in `computeSidebarStructure(...)`, not in the view.
- Never lift content-specific (e.g. terminal-only) mechanics or state into the layout layer. `LayoutFeature` owns topology and strip mechanics only (panes, tabs, selection, focus, zoom, rename identity); anything a specific content kind produces (agent badges, progress, script locks, busyness, reported title, pwd) lives on the content side, exposed to the strip through the content's observable `TabChrome` (`Features/Terminal/Content/TabChrome.swift`), never as layout reducer state or actions. High-frequency reported signals (title, pwd, bell) are the sharp edge of this rule: an agent TUI rewrites its title several times a second, so a reported title lands on the content's chrome and reaches the layout only as one discrete commit at teardown (`titleCommitted`), never one reducer action per report. The strip and window title read the live value off `TabChrome` (`TabTitle.resolved`), and persistence pulls it into the snapshot (`TabTitle.stored`).

## UX Standards

- Buttons must have tooltips explaining the action and associated hotkey
- Use Dynamic Type, avoid hardcoded font sizes
- Components should be layout-agnostic (parents control layout, children control appearance)
- Never use custom colors, always use system provided ones.
- We use `.monospaced()` modifier on fonts when appropriate

## Rules

- After a task, ensure the app builds: `make build-app`
- Automatically commit your changes and your changes only. Do not use `git add .`
- Before you go on your task, check the current git branch name, if it's something generic like an animal name, name it accordingly. Do not do this for main branch
- Do not open a pull request unless the user explicitly asks for one. Commit to the working branch and let the user decide when to push and open a PR.
- When the user does ask you to open an issue or pull request, follow the templates in `.github`: fill the bug or feature issue form, and use the pull request template (link the issue with `Closes #<number>`, complete the checklist, and disclose any AI tools you used). A human is the author of record: never set an AI agent as a commit author or co-author.

## Fork (breynol01/supacode)

This checkout is a personal fork. Everything above is upstream's guidance and still applies to the code. The rules below govern the fork and win where they differ.

- Canon: `AGENTS.md` (policy), `PRD.md` (fork requirements), `ARCHITECTURE.md` (how fork features plug into upstream), `MEMORY.md` (decisions and history), `FORK.md` (branch model, release sync, conflict runbook).
- The repo is **public**. Never commit secrets, tokens, 1Password secret references, home paths, or client/work names or data. The local `pre-push` hook enforces this.
- Work on a `fork/<name>` branch, never on `main` (an upstream mirror) or `personal` (regenerated by `.fork/sync.sh`). Commit and push fork branches; no PRs to upstream unless asked.
- Commits carry the AI co-author trailer. When a branch is offered upstream, rewrite it to drop the trailer, per upstream's rule above.
- Build on Supacode's existing mechanisms (OSC 7501 program status, `AgentPresenceFeature`, the `TabContent` layer, the sidebar row snapshot) before adding parallel heuristics.
- Before `make test`, clear `.build/.tuist-generated-stamps/development`; otherwise the test runner hangs.
- A fork feature ships only once its branch is listed in `.fork/branches.txt` (merged into `personal`). A PR against `main` never ships; promote the work to a `fork/*` branch instead.
- Don't strip or bypass license gating (`Features/License`, `LicenseBuild.isEnforced`). The fork owner holds a paid Supacode license, so fork builds are licensed, not cracked.
- Sidebar row UI goes into `SidebarRowPresentation` (`SupacodeRemoteKit`) plus a `SupacodeUI` component, never straight into `SidebarItemView`. The Mac sidebar and Supacode Remote both draw that model, so a row feature built this way reaches the iPhone and iPad with no iOS work. `SharedSidebarPresentationTests` must pass: it fails on any `SidebarItemFeature.State` field nobody classified.
- **Shared first (Mac and iOS).** A user-facing feature is built once and drawn by both apps: the wire model in `SupacodeRemoteKit`, SwiftUI in `SupacodeUI` (values in, closures out, no TCA), and TCA logic in `SupacodeFeatures`, behind a client interface (`TestDependencyKey`). Each app registers only the live client (its transport: the Mac runs its bundled CLI, the phone runs the same command lines over SSH) and a thin shell. `#if os` stays at the edges. Move platform-only code into those targets rather than copying it, and build and test on both destinations: `SupacodeFeaturesTests/` compiles into both `supacodeTests` and `supacodeIOSTests`. Model: the Claude panel (`SidePanelFeature`).
- Record durable decisions in `MEMORY.md`.
- Hands-on QA steps (anything that needs a person with the device) go in a GitHub issue labeled `qa` and `human-only`, one checkbox per step saying where to look and what passes. The PR links that issue. The session sidebar only mirrors it, because the issue outlives the session.
