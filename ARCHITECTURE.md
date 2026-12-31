# Architecture: fork additions

How the fork's features plug into upstream Supacode. For upstream's own architecture and conventions, see `AGENTS.md`; for branches and syncing, see `FORK.md`.

## Browser pane (`fork/browser-pane`)
- **Model:** `ContentKind.browser` plus `ContentState.browser(BrowserContentState)` (persists the URL), in `Features/Terminal/Models/PaneLayout.swift`.
- **Content:** `Features/Browser/BrowserContent.swift`.
  - `BrowserContent: TabContent` uses a `WKWebView` renderer on `WKWebsiteDataStore.default()`, so one persistent profile is shared by every tab.
  - The URL bar is a `TabContentToolbar` (`BrowserToolbar`). Title and loading state go through `TabChrome` (`BrowserTabChrome`).
  - The tab never hibernates; `snapshot()` stores the URL.
- **Factory:** the `.browser` case in `TerminalContentBuilder.factory()` (`TerminalSurfaceRecipe.swift`).
- **Entry points:**
  - Deeplinks `tab/new?url=` and `pane/<id>/split?url=` become `Deeplink.browserNew` / `browserSplit`, handled in `AppFeature`.
  - Those send `TerminalClient.Command.createBrowserTab` / `splitPaneWithBrowser`, which `WorktreeTerminalManager.handleBrowserCommand` turns into the existing `createTabAsync` / `splitPane` with `browserURL:`.
  - CLI: `--url` on `tab new` / `pane split`.
  - Menu: "Open Browser in Split" (⌘⇧L), wired through `FocusedAction` `openBrowserSplitAction`.

- **Chrome sign-in bridge** (passkeys, 1Password, existing Chrome sessions):
  - Why: macOS disables WebAuthn in a third-party `WKWebView` without Apple's restricted `com.apple.developer.web-browser.public-key-credential` entitlement. The availability checks answer `false` and the system passkey sheet never opens.
  - Trigger: `BrowserWebAuthnProbe` (a document-start user script) reports modal `navigator.credentials` calls and the `PublicKeyCredential` availability checks. `BrowserToolbar.paneNavigated` also flags sign-in pages by path. Either one raises the URL-bar banner; a key button starts the bridge on any page.
  - Profile: `ChromeCookieStore.profiles()` reads Chrome's profiles from `Local State` (`profile.info_cache`). With more than one profile, "Sign in with Chrome" (toolbar and banner, `ChromeSignInButton`) is a menu.
    - A pick is remembered per site in `@Shared(.appStorage("browserChromeProfile.<site>"))`; the site is the host's last two labels (`BrowserPasskeyBridge.siteKey`).
    - A plain click uses the remembered profile while Chrome still has it, else Chrome's last-used profile (`BrowserToolbar.resolveChromeProfile`).
    - The profile the popup opened in is kept for the whole sign-in, so "Done" imports from that same profile.
  - Popup: `ChromePopup` opens the page as an app-mode Chrome window (in that profile) and tracks it through Chrome's AppleScript dictionary. Leaving the sign-in path on the same site, closing the popup, or clicking Done finishes the sign-in.
  - Import: `ChromeCookieStore` copies the profile's `Cookies` SQLite (with WAL) and decrypts `v10` values with the "Chrome Safe Storage" Keychain key (schema 24+ strips a 32-byte host digest). The cookies go into the pane's `httpCookieStore`, then the pane reloads.
  - Settle rule: Chrome writes cookies to disk late (2–30s). The import waits for a row written after the popup's last navigation, or for a 33s write-back window when nothing new was pending (`BrowserPasskeyBridge.isSettled`).
  - A `userInitiated` activity holds off App Nap during a sign-in.
  - QA: every step is traced to `~/Library/Logs/Supacode/browser-bridge.log` (`BrowserBridgeTrace`; no cookie values; skipped in the test host).
    - `scripts/browser-bridge/diagnose.sh <host>` shows the trace next to Chrome's and the pane's cookies.
    - `scripts/browser-bridge/run-harness.sh` drives real Chrome against a local fake site; `run-harness.sh popup <url>` traces a real site's popup redirects.

## Agent browser access (`fork/browser-agent-access`, stacked on `fork/obsidian-open`)
The agent in a worktree's terminal reads and drives that worktree's browser panes. Design and security scope: `docs/design/agent-browser-access.md`.
- **CLI:** `supacode browser list | info | text | snapshot | navigate | screenshot | eval`. `supacode mcp` serves the same operations as a stdio MCP server; both go through `BrowserClient` (`supacode-cli/Transport/`).
- **Mac queries** (`Features/Browser/BrowserAutomation.swift`), hooked in from `supacodeApp.handleQuery`:
  - `BrowserAutomation` (pure): the caller's `SUPACODE_SURFACE_ID` resolves to the worktree whose layout holds it, and panes resolve only inside that layout. `-w` is the explicit override.
  - `BrowserQueryHandler`: runs the request on the pane's `WKWebView` (`ContentRuntime` → `BrowserContent.automationWebView`). Nothing is added to `LayoutFeature`.
- **Eval gate:** `browserEvaluate` is refused unless `browserAutomationAllowEvaluate` is set in the app's defaults.

## Obsidian notes (`fork/obsidian-open`, stacked on `fork/link-routing`)
- Obsidian is an `OpenWorktreeAction` (opened via `obsidian://open?path=` so the right vault and note activate). `ObsidianVaultClient` finds a file's vault in Obsidian's own registry, so git worktrees of a vault (unknown to Obsidian) keep the normal open chain.
- The routing is a step inside link-routing's `AppFeature.openFileWithHook`, so it covers file-inspector double-clicks and terminal cmd-clicks alike. Precedence:
  1. Remote worktree → the default app.
  2. The repository open-file script.
  3. Obsidian, for a note (`.md`, `.canvas`, `.base`) in a registered vault when the repo's "Open notes in Obsidian" toggle is on.
  4. The global open-file script.
  5. The default app.
- The toggle (`RepositorySettings.openNotesInObsidian`) shows in repo settings only for registered vaults.

## Background-work indicator (`fork/background-work`)
- **Signal:** `BackgroundWorkProbe` (`Features/AgentPresence/BusinessLogic/`).
  - Lists `claude` processes and reads `SUPACODE_SURFACE_ID` from their environment (`KERN_PROCARGS2`).
  - Child processes whose argv carries Claude Code's `~/.claude/shell-snapshots/` wrapper count as agent-spawned shell commands. MCP servers, LSPs and `caffeinate` don't match.
  - Injected as `BackgroundWorkClient`: the live app scans; `testValue` returns nothing, because the test host is the live app.
- **State:**
  - `AgentPresenceFeature`'s 2-second liveness sweep probes every surface not in `busySurfaces` (agent working or awaiting input).
  - `backgroundWorkResult` is sent only when the result changes. `State.backgroundWork` maps a surface to its commands.
- **Display:** `RowSnapshot.backgroundCommands` drives `SidebarBackgroundWorkIndicator` (`SidebarItemView.swift`). A row with background work counts as `hasAgent` in `SidebarActiveClassification`, so it stays in Active.
- **Why not presence records alone:**
  - Claude Code reports via OSC 7501 with no pid.
  - It clears its record when a turn ends, so an idle Claude has no record.
  - Supacode's Claude hooks were retired upstream (#939).
- **Known gap:** daemon-hosted sessions (`claude daemon` → `bg-pty-host` → `bg-spare`) don't run under the tab, and their `SUPACODE_SURFACE_ID` goes stale across relaunches. Candidate fix: Claude's session registry, `~/.claude/sessions/<pid>.json` (cwd, status, kind), matched to worktree rows by path.

## Remote companion (`fork/remote-companion`)
Supacode Remote, an iPhone/iPad app, drives the Mac over SSH. Setup: `docs/remote-setup.md` on that branch.
- **Transport:** macOS Remote Login, reachable from anywhere through Tailscale. The app runs the bundled CLI (`Contents/Resources/bin/supacode`) by absolute path. No new listener on the Mac: everything goes through the existing app socket (`AgentHookSocketServer`).
- **Shared contract:** `SupacodeRemoteKit/`, a Foundation-only framework for macOS and iOS.
  - DTOs (`RemoteSnapshot`, `RemoteAttachInfo`, `RemoteDevice`, `RemotePushPayload`), `RemoteCommandBuilder` (quoted CLI lines), `APNsRequestBuilder` (JWT, headers, body).
  - The CLI doesn't link it. It passes JSON through, and its query names mirror `RemoteProtocol` by hand.
- **Mac queries** (`supacode/Features/Remote/RemoteQueryHandler.swift`), hooked in from `supacodeApp.handleQuery`:
  - `remoteSnapshot`: `RemoteSnapshotBuilder` over `RepositoriesFeature.State`, the layouts, and `AgentPresenceFeature.rowSnapshot`, badges always on.
  - `remoteAttachInfo`: zmx binary, `ZmxSocketBudget.socketDir()`, session name. Refuses surfaces that aren't open, because `zmx attach` would create one.
  - `remoteRegisterDevice`, `remotePushTest`.
  - Replies use `AgentHookSocketServer.sendJSONResponse`; the string-map reply can't carry the nested snapshot.
- **CLI:** `supacode remote snapshot | attach --surface | register-device | push-test`. `attach` exports the app's `ZMX_DIR` and `execv`s `zmx attach supa-<surface>`, since an SSH shell's `$TMPDIR` differs from the GUI app's.
- **Terminal:** a Citadel PTY channel (always a shell request), into which the app types `stty -echo; printf <marker>; exec … remote attach`. `MarkerFilter` drops output up to a private `OSC 9999` marker. SwiftTerm renders it. Sizing follows zmx's rule: the client that last typed is the leader (`loop.zig` `handleInput`, `util.isUserInput`). No zmx patch.
- **Push:** `RemotePushClient` (`supacode/Clients/RemotePush/`), a dependency with a no-op `testValue`.
  - Fed by two call sites in `AppFeature`: the `agentPresence(.delegate(.surfacesChanged))` merge and `terminalEvent(.notificationReceived)`. Helpers in `AppFeature+RemotePush.swift`.
  - `RemotePushTracker` turns per-surface edges into pushes (awaiting input, busy→idle, error), deduped per surface within 20s.
  - **Actionable pushes** (issue #74): with `RemoteSettings.actionablePush`, an awaiting-input push for a Claude tab carries a `RemotePushPrompt` (`RemotePushPayload.prompt`). `RemotePushPromptReader` gets it by running the bundled CLI (`supacode remote claude`) and parsing the screen with `ClaudeScreen`, the same path the phone uses. `APNsRequestBuilder` sets `aps.category` from `RemotePushCategory.identifier(for:)`. The send slot is claimed before the read, so the 20s dedupe holds.
  - **Answering** is `PromptActionFeature` (`SupacodeFeatures`, behind `PromptActionClient`): read the live screen, compare `promptID`, then press (`RemotePromptAction.steps(on:kind:)`), with a 20s timeout on the injected clock. The phone registers the fixed categories (`RemotePushCategory.all`) at launch and routes `userNotificationCenter(_:didReceive:)` into the reducer; its live client runs the command lines over SSH and owns Notification Center. A watch only mirrors the phone's notification, so there is no watch target.
  - ES256 token straight to `api(.sandbox).push.apple.com`; `.p8` in the Keychain (`RemotePushKeychain`). Dead tokens dropped.
- **Home Screen widget** (`fork/remote-widget`, target `supacode-ios-widget`):
  - `WidgetFetcher` runs `remote snapshot` over SSH; `WidgetLoader` picks cache, fresh or stale (12 s limit); `WidgetSummary` orders the rows. All pure parts live in `SupacodeRemoteKit`.
  - The app shares its key handle, host settings and pinned host keys through the App Group (`RemoteWidgetStore`). The widget never creates a key or trusts a new host key.
  - Mac: `RemoteActivityClock` stamps `RemoteTab.since` (kept in user defaults across relaunches); `WidgetNudger` sends a silent `widgets` push on state changes (5 s burst, one a minute, needs-you at once) to tokens from `register-device --kind widget`, kept apart from alert devices.
  - Taps are `RemoteDeepLink` URLs (`supacode-remote://open`), handled by `RemoteAppFeature.linkOpened`.
  - Each fetch's time and memory go to `fetch-log.json`, which the app copies into its diagnostics as `[widget]` lines.
- **Voice sessions** (`fork/remote-voice`, iOS only):
  - `SessionLauncher` is the one path for "+", Siri and the voice screen: upload the prompt as a file, `worktree-new`, then type the `claude` command that reads the file. Nothing is retried once the worktree command is sent.
  - Siri: `StartSessionIntent` (a `ToolIntent`, iOS 27.3) → `ProjectQuery` → `chosenProject()`. Siri picks the project from the full list; `RepositoryMatcher.doubts(about:said:)` checks that pick against the words said (`spokenProject`) and the action asks when they fit several. Siri answers by running the action again, so `ProjectQuestion` remembers for 90 s that it asked.
  - Voice screen: `VoiceSessionFeature` over `SpeechClient` (`SpeechAnalyzer` with `DictationTranscriber`, on the device). It finds the project in the transcript with the same matcher.
  - The words are saved on the phone (`voice-draft.json`) before anything is sent, and never logged. A failed Siri start posts a notification that opens the voice screen with them.
- **Settings:** `~/.config/supacode/remote.json` via `@Shared(.remoteSettings)`, not `GlobalSettings`, so upstream's schema is untouched. UI: Settings → Remote Access.
- **iOS app** (`supacode-ios/`): TCA `RemoteAppFeature` (3s polling, `pendingOpen` for new tabs and push taps), `NewWorktreeFeature`, `RemoteSettingsFeature`; `RemoteConnection` actor (one SSH session, exec channel per command); `SSHIdentity` (Secure Enclave P-256); `HostKeyStore` (TOFU).
  - Citadel and NIO are Tuist externals; SwiftTerm uses Xcode's native package integration (`.package.resolved`) because its build plugin generates sources.
  - Signing from git-ignored `Configurations/RemoteLocal.xcconfig`.
- **Not on this branch:** the hourglass list. `RowSnapshot.backgroundCommands` exists only on `fork/background-work`, so the snapshot sends `[]`.

## Shared sidebar presentation (`fork/shared-sidebar`)
The Mac sidebar and Supacode Remote draw rows from one model, so a row feature built on the Mac reaches iOS and iPad without iOS code.

- **Model:** `SidebarRowPresentation` (per row) and `SidebarPresentation` (Pinned, Active, repository groups, repositories, in the Mac's order) live in `SupacodeRemoteKit`, which both platforms link. Fields are semantic tokens (`Tint`, `Accent`, `ContextUsage.Level`), never colors; the 60/85 context thresholds live there only.
- **Projection, not re-derivation:** `SidebarItemFeature.State.rowPresentation(_:)` reuses the row's existing resolvers (`ResolvedRowDisplay`, `WorktreePullRequestDisplay`, `SidebarPullRequestIcon`, `SidebarCheckBadgeState`). Each row view computes it from its own leaf store, so the sidebar invalidation rule holds: nothing new in `sidebarStructure` or `CacheInvalidations`. `RepositoriesFeature.State.sidebarPresentation()` runs `computeSidebarStructure` with the menu bar's forced hoists, only when the phone asks for a snapshot.
- **Views:** `SupacodeUI` (macOS, iOS, iPadOS; depends only on RemoteKit, no TCA) holds the leaves: `SidebarRowTitle`, `SidebarRowLeading`, `SidebarRowTrailing`, and the badges. Platform shells stay native: the Mac keeps hover, drag, hotkeys, the notification popover (wrapped in through `wrapUnread`) and its font and shimmer (environment `sidebarFont` / `sidebarShimmer`); iOS keeps `NavigationSplitView`, swipe actions and pull-to-refresh.
- **Wire:** `RemoteSnapshot.sidebar` plus `protocolRevision = 2`, both optional. `protocolVersion` stays 1 because installed phones reject anything higher. The legacy `repositories` tree still ships for detail screens and old phones; iOS uses `RemoteSidebarLayout.legacySections` when `sidebar` is nil.
- **Not yet shared:** folders and branch nesting inside a repository show as flat rows on iOS; tabs, the detail screen and chat are still separate views.

## Remote pager (`fork/remote-pager`, top of the linear stack)
Supacode Remote opens a worktree's tabs as one swipeable pager instead of a cover per tab.

- **One cover:** `RemoteAppFeature.State.pager` (`WorktreePagerFeature`) replaced the separate terminal and chat covers. Pages are the worktree's `RemoteTab`s in the Mac's pane order. Only the selected page is live (one chat stream, polling as its fallback, one side-panel poller, or one attached SSH terminal); neighbours draw a placeholder, so Mac panes aren't all resized to the phone. A page's mode: a supported `RemoteTab.view` → side panel; a Claude agent → chat (toolbar toggle to terminal); otherwise terminal. Terminals don't take focus until tapped.
- **One tap:** `selectWorktree` opens the pager directly when the worktree has exactly one Claude tab; Done returns to its tab list.
- **Published views:** a tab's process may write `~/.supacode/remote-views/<SUPACODE_SURFACE_ID>.json` = `{"kind","source"}` (`RemoteViewDescriptor`). `RemoteViewRegistry` reads the directory once per snapshot (stale sources and non-UUID names skipped) and sets `RemoteTab.view` (protocol revision 3, additive; unknown kinds decode and fall back to the terminal). `supacode remote view --surface <id>` prints the source file. The claude-mods sidebar (≥ 0.10.0) publishes `claude-sidebar` for `/side`; iOS draws it natively (`SidePanelView`, polled every 2s).
- **Push routing:** a push tap retargets an open pager or replaces it. A pending open that never resolves expires after 15s or two snapshot misses with the banner "That tab is no longer open on your Mac."
- **Names:** tabs titled with a launch command show a short name (`RemoteTab.displayTitle`): the script's basename, or "Side panel" for a published view.

## No auto-update (`fork/no-auto-update`)
- `UpdaterClient.liveValue` forces Sparkle's automatic checks and downloads off, and makes `checkForUpdates` a no-op.

## Release sync (`fork/tooling`)
- `.fork/sync.sh`: rebase each `fork/*` branch onto the release tag (with `rerere`), regenerate `personal`, run build, lint and test, then install and push.
  - Preflight fetches `origin` and fast-forwards stale local fork refs (`fork/tooling` first, since it holds the branch list). It stops when origin has commits a local branch lacks.
  - The push is atomic, and each ref uses `--force-with-lease` with the SHA seen at preflight. A push from another session during the sync makes the push fail (exit 4) instead of being reverted.
  - `.fork/test-sync.sh` checks this against throwaway repos with a stub Makefile.
- `.fork/check.sh`: a weekly launchd check. On a new tag it starts headless Claude with the `supacode-fork-sync` skill.
- Details and exit codes are in `FORK.md`.
