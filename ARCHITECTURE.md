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
  - Popup: `ChromePopup` opens the page as an app-mode Chrome window (last-used profile) and tracks it through Chrome's AppleScript dictionary. Leaving the sign-in path on the same site, closing the popup, or clicking Done finishes the sign-in.
  - Import: `ChromeCookieStore` copies the profile's `Cookies` SQLite (with WAL) and decrypts `v10` values with the "Chrome Safe Storage" Keychain key (schema 24+ strips a 32-byte host digest). The cookies go into the pane's `httpCookieStore`, then the pane reloads.
  - Settle rule: Chrome writes cookies to disk late (2–30s). The import waits for a row written after the popup's last navigation, or for a 33s write-back window when nothing new was pending (`BrowserPasskeyBridge.isSettled`).
  - A `userInitiated` activity holds off App Nap during a sign-in.
  - QA: every step is traced to `~/Library/Logs/Supacode/browser-bridge.log` (`BrowserBridgeTrace`; no cookie values; skipped in the test host).
    - `scripts/browser-bridge/diagnose.sh <host>` shows the trace next to Chrome's and the pane's cookies.
    - `scripts/browser-bridge/run-harness.sh` drives real Chrome against a local fake site; `run-harness.sh popup <url>` traces a real site's popup redirects.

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
  - ES256 token straight to `api(.sandbox).push.apple.com`; `.p8` in the Keychain (`RemotePushKeychain`). Dead tokens dropped.
- **Settings:** `~/.config/supacode/remote.json` via `@Shared(.remoteSettings)`, not `GlobalSettings`, so upstream's schema is untouched. UI: Settings → Remote Access.
- **iOS app** (`supacode-ios/`): TCA `RemoteAppFeature` (3s polling, `pendingOpen` for new tabs and push taps), `NewWorktreeFeature`, `RemoteSettingsFeature`; `RemoteConnection` actor (one SSH session, exec channel per command); `SSHIdentity` (Secure Enclave P-256); `HostKeyStore` (TOFU).
  - Citadel and NIO are Tuist externals; SwiftTerm uses Xcode's native package integration (`.package.resolved`) because its build plugin generates sources.
  - Signing from git-ignored `Configurations/RemoteLocal.xcconfig`.
- **Not on this branch:** the hourglass list. `RowSnapshot.backgroundCommands` exists only on `fork/background-work`, so the snapshot sends `[]`.

## No auto-update (`fork/no-auto-update`)
- `UpdaterClient.liveValue` forces Sparkle's automatic checks and downloads off, and makes `checkForUpdates` a no-op.

## Release sync (`fork/tooling`)
- `.fork/sync.sh`: rebase each `fork/*` branch onto the release tag (with `rerere`), regenerate `personal`, run build, lint and test, then install and push.
- `.fork/check.sh`: a weekly launchd check. On a new tag it starts headless Claude with the `supacode-fork-sync` skill.
- Details and exit codes are in `FORK.md`.
