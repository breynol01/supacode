# Fork maintenance (breynol01/supacode)

A personal fork of [supabitapp/supacode](https://github.com/supabitapp/supacode) (FSL-1.1, internal use).
Canon: `AGENTS.md` (upstream's guidance plus a **Fork** section at the end), `CLAUDE.md` (upstream's symlink to `AGENTS.md`), `PRD.md`, `ARCHITECTURE.md`, `MEMORY.md`. This file is the maintenance runbook.

## Public repo
`breynol01/supacode` is **public**: GitHub forks of public repos can't be private. Never commit secrets, 1Password secret references, tokens, home paths, or client/work names or data.
A local `pre-push` hook (`.git/hooks/pre-push`, not versioned) blocks pushes that match those markers or that gitleaks flags. Machine-specific config (the skill, the launchd plist) stays outside the repo.

## Policy
- Install only through `.fork/sync.sh`, never Homebrew's `supacode` cask: `brew upgrade` replaces the fork build with upstream's (no Remote, no fork branches). The sync's preflight refuses to run while the cask is installed.
- Follow **upstream releases only**: `v*` tags. Never sync to `tip` or `main`.
- Build on Supacode's own mechanisms (OSC 7501 program status, `AgentPresenceFeature`, the sidebar row snapshot, the kind-agnostic `TabContent` layer) before inventing a parallel path.
- Each fork change lives on its own `fork/*` branch, small enough to offer upstream as a PR.

## Overnight harness work (decided 2026-12-10)
The autonomous harness builds; an agent session lands. GitHub Actions is off on this fork, and the repo's default branch is `personal`, so harness PRs (`harness/issue-N` → `personal`) never get CI and park as `ci-never-triggered`. That's expected; don't merge them. `personal` is regenerated on every sync, so a merge there would be lost anyway.
- **Cadence:** `.fork/check.sh` (Monday launchd) notifies when `harness/*` PRs are open, so they get landed weekly instead of piling up (eleven had by 2026-12-16).
- **Landing:**
  - cherry-pick the PR's own commits (`git log $(git merge-base <pr> <old personal>)..<pr>`) onto the `fork/*` branch that owns the code;
  - move any FORK.md / MEMORY.md hunks to `fork/tooling`;
  - rebase the branches stacked above it;
  - run `sync.sh --rebuild`, plus `make build-ios` / `make test-ios` for iOS code;
  - install, then close the PR with a comment naming the landed commits.
- The harness writes iOS code on Linux without a compiler: expect compile fixes.
- `make test` launches an unsigned Debug app from DerivedData. Under `~/Documents`, that trips a Documents-access prompt; on a locked Mac nobody answers it, and the run dies with "test runner hung before establishing connection". `sync.sh` keeps its build checkout and DerivedData under `~/Library/Caches/supacode-fork-sync/` for this reason; do the same for manual runs.

## Branches
| Branch | Purpose |
|---|---|
| `main` | Mirror of `upstream/main`. Never commit here. |
| `fork/*` | One fork change each, rebased onto the current release tag. Listed in `.fork/branches.txt`, merged in that order. |
| `personal` | Build/install branch. **Regenerated** on every sync (release tag + every `fork/*`). Never edit it directly. |
| `backup/personal-<date>` (tag) | Snapshot taken before each sync. |

## Fork changes
- `fork/tooling`: this file plus `.fork/`.
  - `sync.sh` signs builds with the local `Apple Development` identity when the keychain has one. Ad-hoc signatures change every rebuild, so macOS drops privacy grants (the repeating "access files in your Documents folder" prompt). Set `XCODEBUILD_FLAGS` to override. One-time per machine: let codesign use the key without a prompt (`security set-key-partition-list -S apple-tool:,apple:,codesign: -s ~/Library/Keychains/login.keychain-db`, asks for the login password); otherwise codesign fails with `errSecInternalComponent`.
- `fork/no-auto-update`: Sparkle never checks or installs, so an upstream release can't replace the fork build.
- `fork/browser-pane`: a `browser` `ContentKind` (`supacode/Features/Browser/BrowserContent.swift`). WKWebView on the default persistent data store, so one sign-in is shared across worktrees. Adds `--url` on `supacode tab new` / `pane split`, the `url=` deeplink param, and "Open Browser in Split" (⌘⇧L). It plugs into upstream's `TabContent` / `TabContentToolbar` / `TabChrome` protocols. Upstream wants a browser too (issue #500); prefer their design if they ship one. It also carries the Chrome sign-in bridge for passkeys, 1Password and Chrome sessions (`ChromeCookieBridge.swift`, `BrowserBridgeTrace.swift`), with QA tooling in `scripts/browser-bridge/` (harness, diagnose).
- `fork/link-routing`: Settings > Terminal > Links > "Open links in" (`TerminalLinkTarget`). With "Browser split", a cmd-clicked http(s) link opens through `splitPaneWithBrowser` beside the clicked pane (`GhosttySurfaceBridge.onOpenURL`, wired in `LayoutSurfaceConduit`). It's a setting rather than a modifier because Ghostty only honors plain cmd for link clicks. Cmd-clicked file references (`path:line[:col]`) resolve against the shell's OSC 7 directory and go through the open-file script (`AppFeature.openFileFromTerminal`) with `SUPACODE_FILE_LINE` exported; with no script they open in the system default app. **Stacked on `fork/browser-pane`**, so keep it after that branch.
- `fork/obsidian-open`: Obsidian as an editor (`obsidian://open?path=`), and vault notes (`.md`, `.canvas`, `.base`) open in Obsidian when the repo is a vault Obsidian has registered and its "Open notes in Obsidian" toggle is on (`ObsidianVaultClient`, `RepositorySettings.openNotesInObsidian`). The routing is a step inside link-routing's `openFileWithHook`, so it covers the file inspector and terminal cmd-clicks alike. Precedence: repo open-file script > Obsidian > global script > default app; remote worktrees go straight to the default app. Detection reads Obsidian's own vault registry, so git worktrees of a vault keep the normal chain. **Stacked on `fork/link-routing`**, so keep it after that branch.
- `fork/hyperlinks-env`: adds `FORCE_HYPERLINK=1` to the `TERM_PROGRAM` overrides. `supports-hyperlinks` and Claude Code allowlist known terminals, so `TERM_PROGRAM=supacode` made them print plain-text URLs that cmd+click couldn't open once they wrapped. Drop it once those tools recognize `supacode`.
- `fork/background-work`: a sidebar hourglass, and the row counts as Active, when an idle Claude session still has background shell commands running.
  - `BackgroundWorkProbe` finds `claude` processes by `SUPACODE_SURFACE_ID` and looks for children carrying Claude Code's `~/.claude/shell-snapshots/` wrapper.
  - The probe is injected as `BackgroundWorkClient`; its `testValue` is empty, because the test host is the live app.
  - Known gap: daemon-hosted Claude sessions (`claude daemon` / `bg-spare`) aren't under the tab and their surface ID goes stale. The fallback idea is `~/.claude/sessions/*.json`.
- `fork/ghostty-renderer-fixes`: upstream Ghostty's dirty-row render retry (3e29fcd62), not yet in Supacode's pin; drop once the pin passes it. (The DisplayLink patch, ffaaf5d7a, was dropped at v0.11.10.)
- `fork/remote-companion`: **Stacked on `fork/sidebar-groups`** (linear stack since 2026-12-05, see below). Supacode Remote, an iPhone/iPad companion. It reaches the Mac over SSH (Tailscale) and drives the bundled CLI, attaches to a tab's live zmx session, and gets APNs pushes the Mac sends directly with a `.p8` key in the Keychain.
  - Mac side: `SupacodeRemoteKit/`, `supacode/Features/Remote/`, `supacode/Clients/RemotePush/`, `supacode remote …`. iOS side: `supacode-ios/`.
  - Conflict-prone hunks are marked `Fork (remote companion)`: the `handleQuery` case, two `AppFeature` call sites, `SettingsSection.remote`, and the target/package blocks in `Project.swift` and `Tuist/Package.swift`.
  - After a sync, run `make build-ios` and `make test-ios` as well as `make build-app`. Setup: `docs/remote-setup.md`.
- `fork/remote-send`: **Stacked under `fork/shared-claude-panel`.** `supacode remote send <file> [--caption]` puts a file (an agent's screenshot, a PDF) in a tab's Supacode Remote chat, with a push.
  - Outbox: `~/.supacode/remote-outbox/<SURFACE>/` (`<id>.original`, `<id>.preview` JPEG for images, `index.jsonl`), written by the CLI alone. `remote claude` returns the records as `attachments` (additive); the phone reads bytes with `remote outbox read` in 2 MB chunks and caches them. The app only pushes (`remoteAttachmentSent` query, `RemotePushClient.attachmentSent`, `.notification` kind so older phones still decode it).
  - The send defaults to `$SUPACODE_SURFACE_ID`, which upstream marks deprecated (so do the `/side` views); if upstream drops it, resolve the caller's surface another way.
  - Agents learn it from the `supacode-cli` skill (*Send something to the phone*).
  - Tests: `supacodeTests/RemoteSendTests.swift`, `RemoteSendCLITests.swift`, `supacode-iosTests/AttachmentTests.swift`, `FakeMacUITests.testSentPhotoShowsInChatAndOpensFullScreen`.
  - 2026-12-06 follow-ups, all on this branch:
    - Full-screen photos zoom with a `UIScrollView`; the SwiftUI pinch never reached it on a real device.
    - Tapping a "Your move" item in the iOS `/side` panel types `/done <id>` into the Claude tab. The panel is its own split pane, so `supacode remote claude-surface --session <id>` finds the tab running the panel's session first.
    - A tall "Review your answers" page (several questions) shows Submit: the heading is found anywhere once the page ends in its Submit answers choice.
    - `make install-ios-device` falls back to an iPhone paired over Wi-Fi.
    - Live simulator tests against this Mac: `make test-ios-live-human` (taps a throwaway Your move item) and `make test-ios-live-review` (submits a real review page in a scratch tab).
  - Pruning (`RemoteOutboxPruner`, after every send, best effort; problems go to stderr and never fail the send): folders of surfaces with no open tab whose newest file is over 7 days old go; records over 30 days go; the whole outbox is capped at 500 MB, oldest records first. `index.jsonl` is rewritten through a temp file and a rename, under `<outbox>/.lock` (appends take it too). A pruned ID reads as "That file is no longer on the Mac."
  - Open gap: "no open tab" comes from `remoteSnapshot`, which lists only worktrees opened this launch (and nothing when the app isn't running). A tab the app would still restore can lose its folder after 7 idle days instead of 30.
- `fork/remote-pager`: **Stacked under `fork/remote-send`.** Supacode Remote opens a worktree's only Claude tab in one tap, swipes across its tabs in one pager (`WorktreePagerFeature`, only the visible page is live), and lands push taps on their tab (retargeting an open pager; a closed tab gives up with a banner).
  - Published views: a tab's process writes `~/.supacode/remote-views/<surface>.json` (`RemoteViewDescriptor`); the Mac sets `RemoteTab.view` (protocol revision 3, additive) and `supacode remote view --surface` prints the source. The sidebar mod's `/side` (claude-mods sidebar ≥ 0.10.0) publishes `claude-sidebar`, drawn by `SidePanelView`.
  - Tests: `supacodeTests/RemotePagerTests.swift`, the pager and push cases in `RemoteAppFeatureTests`, and the pager UI tests in `FakeMacUITests`.
- `fork/shared-sidebar`: **Stacked under `fork/remote-pager`.** One sidebar row model for the Mac and Supacode Remote.
  - `SupacodeRemoteKit/SidebarPresentation.swift`: `SidebarRowPresentation` and `SidebarPresentation` (sections and rows), semantic tokens only. The Mac sends it as `RemoteSnapshot.sidebar` (protocol revision 2, additive; v1 phones ignore it, and new phones fall back to their own layout on older Macs).
  - `SupacodeUI/`: shared SwiftUI leaves (title, leading glyph, badges, context dial, agent stack). Images come from each app's asset catalog; the iOS catalog holds copies of the `*-mark` and `git-*` sets.
  - Mac projection: `supacode/Features/Repositories/Presentation/` (`rowPresentation(_:)` per leaf, `sidebarPresentation()` with the menu bar's forced hoists). `SidebarItemView.body` delegates in one hunk; upstream's private subviews stay so its edits still rebase.
  - Guardrail: `supacodeTests/SharedSidebarPresentationTests.swift` (field coverage, observation, parity, wire compatibility, assets). `sync.sh` warns when upstream touches `SidebarItemView.swift` or `SidebarItemFeature.swift`.
- `fork/sidebar-folders`: **Stacked on `fork/context-dial`.** User-named folders that group worktrees inside one repository section (`SidebarState.Item.folder`, rendered through `SidebarBranchNesting`). Assigned from "Move to Folder" or the worktree Customize Appearance sheet.
- `fork/sidebar-groups`: user-named groups that collect repositories under collapsible sidebar headers (`SidebarState.Section.group`, `SidebarState.collapsedGroups`, `SidebarStructure.Section.repositoryGroup`). Assigned from "Move to Group" in the repo "…" menu or a folder row's context menu, or from the Customize Appearance sheet. Drag-reorder stays inside a group. **Stacked on `fork/sidebar-folders`** (it reuses `SidebarFolderName` and the folder header's aggregated indicators), so keep it after that branch in `.fork/branches.txt`; the shared commits rebase to identical patches and merge cleanly.
- `fork/defer-merged-archive`: the "When a pull request is merged" archive/delete waits while an agent session is open on the row (or a surface reports progress), and runs when the last agent exits (`RepositoriesFeature.deferredMergedWorktreeRepositoryIDs`, `isWorktreeOccupiedByAgent`). Post-merge agent work (deploy checks, QA) was being killed mid-run. The policy is re-read when it fires; the deferral is in memory, so a relaunch drops it. Upstream candidate.
- `fork/context-dial`: a ring plus percentage on each sidebar worktree row showing how much of Claude Code's context window the deepest session there has used (orange from 60%, red from 85%).
  - The source is Claude Code's status line JSON (`context_window.used_percentage`), the only exact figure Claude exposes. The Claude integration installs a `statusLine` command (`ClaudeStatusLineInstaller`) that prints nothing and writes `OSC 3008 kind=context;used=<n>` to the agent's tty. A user-authored status line is never replaced.
  - App side: `AgentPresenceFeature.contextUsed` per (surface, agent), cleared when the presence record ends. Rows get a dedicated `contextUsageChanged` action with no cache invalidation, so per-turn ticks never rebuild the sidebar structure.
  - **Stacked on `fork/background-work`** (both add `AgentPresenceFeature.State` fields at the same spot), so keep it after that branch.

- `fork/shared-claude-panel`: **Stacked under `fork/langgraph-runs`.** The Claude Code sidebar mod's panel (plan, tasks, Your move, files, context) as a native Mac inspector pane, built shared-first with the phone.
  - Shared: `SupacodeFeatures` (new multiplatform TCA target) holds `SidePanelFeature` + the `SidePanelClient` interface; `SupacodeUI/SidePanel/SidePanelContent.swift` is the view. Both moved from `supacode-ios/`. Mac live client: `supacode/Clients/SidePanel/` (bundled CLI). iOS live client: `supacode-ios/Connection/SidePanelClient+Live.swift` (SSH).
  - Data: `supacode remote panel --surface <Claude tab>` prints `~/.claude/sidebar/<session>.json` for the session in that tab, so no viewer pane is needed. Ticks type `/done [drop] <id>` into the tab after checking that Claude isn't asking something.
  - Mac: `WorktreeInspectorPane.claude`, a toolbar `checklist` button with an orange dot for pending Your move items, ⌥⌘P, and `AppFeature.claudePanel`, which follows the selected worktree's Claude tab (`WorktreeDetailView.claudePanelSurface`). iOS: a Panel button on the chat page opens the same view in `.inspector`.
  - `supacode inspector show|hide|toggle <pane> [-w]` (deeplink `worktree/<id>/inspector/<pane>?action=`) acts only on the selected worktree and never selects. `supacode inspector panes` lets the mod detect support (claude-mods sidebar ≥ 0.11.0).
  - Jira (2026-12-11, claude-mods sidebar ≥ 0.12.0): the snapshot's `jira` array (`SidePanel.JiraIssue`) draws as the panel's first section: key links to the issue, status pill, due date (red when overdue), summary, priority · assignee. The mod detects keys and calls Jira; the app only renders.
  - Tests: `SupacodeFeaturesTests/` (both platforms), inspector cases in `DeeplinkClientTests` / `AppFeatureDeeplinkTests`, `AppShortcutsTests`.

- `fork/langgraph-runs`: **Stacked under `fork/remote-quick-worktree`.** A native LangGraph run viewer (replaces the `/graph` terminal view) on Mac, iPad and iPhone, read straight from LangSmith over HTTPS, so it works with the Mac asleep.
  - Shared: `SupacodeRemoteKit/LangGraph/` (LangSmith models, `RunGraph` mapping + layered layout), `SupacodeFeatures/LangGraphRuns/` (`LangGraphRunsFeature`, `LangSmithClient`, `LangGraphRunsView`), `SupacodeUI/LangGraphRuns/` (graph canvas, run list, node summary, key form).
  - Data: run list = recent root runs per active project; a trace polls every 2s while live. Topology comes from the `lg-topology` project (root run `lg_graph:<name>`, cached by `lg_graph_hash`); without it the graph is the executed path. Agents emit it per the lgsmith contract.
  - Scope (Mac): the pane lists only the selected worktree's runs, matched on the lgsmith `lg_repo` (lowercase `owner/name`) and `lg_branch` metadata; a picker widens to the whole repo. iOS lists every run. LangSmith v2 rejects `has(metadata, …)` and indexes metadata only once a run ends, so finished runs come from a `metadata_key`/`metadata_value` filter on `lg_repo` and in-flight runs from `eq(status, "pending")`; the branch is checked client-side.
  - Key: per device, in that device's Keychain (`app.supabit.supacode.langsmith`). On the Mac set it with `pbpaste | supacode langsmith set-key` so the app owns the item; an item written by `security` prompts on every read. iOS: the key form in the Runs screen.
  - Graph: force layout from Grape's `ForceSimulation` product only (pinned to a revision: 1.1.0 keeps `position` package-private), drawn by our own SwiftUI nodes. It settles at once, moves only while a node is dragged, and re-fits the view only for a new graph shape. Nodes show time, `model:effort` (`→` into a fallback) and loop count.
  - Tests: `LangGraphRunsTests` (both platforms; `liveWorkspaceListsAndMapsRuns` runs against LangSmith with `TEST_RUNNER_LANGSMITH_API_KEY`), `RunGraphForceLayoutTests`, deeplink cases, `FakeMacUITests.testLangGraphRunOpensItsGraphAndANodeSummary`, and the env-gated device test `LangSmithKeyDeviceTests`.

- `fork/remote-quick-worktree`: **Stacked under `fork/email-drafts`.** Supacode Remote's repository "+" starts work in one tap (worktrees are disposable since 2026-12-04).
  - With Settings › New Worktree › "Quick create on +" (on by default, `@Shared(.appStorage("quickWorktreeEnabled"))`), "+" runs `repo worktree-new --random --fetch`, then `tab send -w <id> -i <start command>` into the new worktree's first tab (after its setup script, no empty shell beside it). It opens that tab as chat with the keyboard up. The start command defaults to `claude --permission-mode plan`; blank opens a shell. Press and hold "+" for the full sheet.
  - Mac: `repo worktree-new --random` (deeplink `random=true`) sends `.createWorktreeInRepository(nameSource: .random)` directly, so a phone never parks on the branch-name prompt `promptForWorktreeCreation` shows.
  - Tests: the quick-worktree cases in `RemoteAppFeatureTests`, `RemoteCompanionTests.quickWorktreeUsesRandomAndTypesIntoTheFocusedTab`, `AppFeatureDeeplinkTests.repoWorktreeNewRandomSkipsThePrompt`, `DeeplinkClientTests.repoWorktreeNewWithRandom`.

- `fork/email-drafts`: **Stacked under `fork/activity-log`.** The Claude panel's Drafts section (Mac inspector and Remote), so a Gmail draft an agent made is one tap from review (#81, QA #82).
  - The claude-mods sidebar mod detects and fetches (`gog … gmail drafts create` or the Gmail connector's `create_draft`), writes `drafts` to the panel JSON and flips rows to Sent (thread check, then Sent by subject; polled every minute while idle). Supacode only renders `SidePanel.drafts` in the shared `SidePanelContent`.
  - Mac: `EmailDraftMacOpener` opens Gmail's own compose link in the Chrome profile signed in to that account, remembered per account; right-click → Open In.
  - iPhone/iPad: Gmail has no link to one draft on a phone (the app ignores `googlegmail:///cv=`, mobile web drops the compose fragment), so Safari (default) and the in-app browser open mobile Gmail's `#tl/Drafts`; the Gmail app opens its inbox. Settings › Email Drafts picks the target.
  - Tests: `SidePanelDraftsTests`, `EmailDraftMacOpenerTests`, `EmailDraftOpeningTests`, `FakeMacUITests.testDraftsShowAndOpenInTheChosenPlace`, `testDraftOpensInTheInAppBrowserOverThePanel`.

- `fork/activity-log`: **Stacked on `fork/email-drafts`** (it instruments Remote code). A local activity trail and a daily digest, so problems surface without anyone remembering to raise them.
  - Shared: `SupacodeRemoteKit/Activity/` (`ActivityEvent`, one JSON line; `ActivityLogWriter`, one file per UTC day, burst and size caps; `ActivityDigest`). The CLI links `SupacodeRemoteKit` for this alone.
  - Mac: `ActivityLog` (`SupacodeSettingsShared/Support/`) writes `~/Library/Logs/Supacode/activity-YYYY-MM-DD.jsonl`, 14 days, Release builds only (`SUPACODE_ACTIVITY_LOG_DIR` turns it on anywhere, for QA). Every `AnalyticsClient.capture` and every `SupaLogger` warning/error lands there, whatever the analytics setting. Added events: worktree create/archive/delete failures, `script_failed`, `pull_request_merged`, `agent_session_started/ended`, `agent_error`.
  - iOS: `DiagnosticsStore.log` mirrors breadcrumbs into `Diagnostics/activity/`; reducers record through the `activityRecorder` dependency (connect, quick worktree, chat send, choices, uploads, push taps, expired opens). The shipper sends today's and yesterday's files to `~/Library/Logs/SupacodeRemote/<device>/`.
  - Privacy: events carry names and outcomes, never terminal output, prompts or file contents. SSH command failures log only the command words (`RemoteConnection.commandSummary`).
  - `supacode logs digest --since 24h` prints problems (masked signatures with stable `[sig:…]` ids, NEW when unseen in the prior 14 days), crashes and unclean exits, slow actions, quick repeats and features gone quiet.
  - Daily review: `.fork/activity-review.sh` (this branch, `fork/tooling`), launchd `com.breynol01.supacode-activity-review` at 08:30. It saves the digest to `~/Library/Logs/Supacode/digests/<day>.md`; on a non-quiet day headless Claude files or updates `ai-task` issues keyed by `sig:` (public repo: no paths, names or prompt text) and writes `<day>-review.md`. Log: `~/Library/Logs/supacode-activity-review.log`.
  - Tests: `supacodeTests/ActivityLogTests.swift`, `LogsDigestCLITests.swift`, `supacode-iosTests/ActivityEventTests.swift`.

- `fork/browser-agent-access`: **Stacked on `fork/obsidian-open`** (so it carries `fork/browser-pane`). `supacode browser …` and `supacode mcp` let the agent in a worktree's terminal read and drive that worktree's browser panes (#3); see ARCHITECTURE.md. Its query case and CLI subcommands sit away from the lines the remote-companion stack edits, so `personal` merges clean.
- `fork/sidebar-roles`: **Stacked on `fork/activity-log`.** A short role label on a pinned worktree (#1), shown after the row title and in the ⌘P subtitle. It rides `SidebarRowPresentation.role`, so Supacode Remote draws it too.
- `fork/remote-prompt-actions`: **Stacked on `fork/sidebar-roles`.** Actionable awaiting-input pushes (#74 phase 1): answer a Claude prompt from the notification on the iPhone or a paired Apple Watch; see ARCHITECTURE.md.

### Linear stack
Since 2026-12-05 these branches form one chain, each containing the one before it: `fork/background-work` → `fork/context-dial` → `fork/sidebar-folders` → `fork/sidebar-groups` → `fork/remote-companion` → `fork/shared-sidebar` → `fork/remote-pager` → `fork/remote-send` → `fork/shared-claude-panel` → `fork/langgraph-runs` → `fork/remote-quick-worktree` → `fork/email-drafts` → `fork/activity-log` → `fork/sidebar-roles` → `fork/remote-prompt-actions`. The shared sidebar presentation needs fields from all of them, so they can no longer be offered upstream on their own. Keep them consecutive and in this order in `.fork/branches.txt`. To change a lower branch, commit there, then rebase each branch above it with `git rebase --onto <new lower> <old lower> <branch>`. When branches above are checked out in other sessions' worktrees (rebasing would force-push under them), merge forward instead: merge the lower branch into the next one up, that into the next, and so on, then push. Each push is a fast-forward and the stack still nests. Done this way on 2026-12-07 when `fork/remote-companion` gained a commit under `fork/remote-send`.

## Syncing to a new upstream release
- Automatic: a launchd agent (`com.breynol01.supacode-fork-check`, Mondays 09:00) runs `.fork/check.sh`. When a new `v*` tag exists, it starts headless Claude with the `supacode-fork-sync` skill and posts a macOS notification with the result. The log is at `~/Library/Logs/supacode-fork-sync.log`.
- Manual: `bash .fork/sync.sh` (`--target <ref>`, `--rebuild`, `--no-install`, `--no-push`). From a branch without `.fork/`: `git show fork/tooling:.fork/sync.sh > /tmp/fork-sync.sh && FORK_REPO=$PWD bash /tmp/fork-sync.sh`.
- Exit codes:
  - 0: synced and installed, or already up to date.
  - 2: rebase conflict (the rebase is left paused), or a `fork/*` merge into `personal` with unresolved conflicts (the files are listed and the merge is aborted). A conflict that rerere resolves completely is committed and the sync continues, in both the rebase and the `personal` merge.
  - 3: build, lint or test failure.
  - 1: preflight problem, including a fork branch whose origin copy has commits the local one lacks (reconcile it first).
  - 4: push rejected because a branch changed on origin during the sync. Nothing was overwritten, and the build is installed; re-run to pick up the change.
- Preflight fetches `origin`, fast-forwards any local `fork/*` (and `fork/tooling` before reading the branch list) that's behind, and records each branch's origin SHA. The push is atomic and forces each ref only if origin still holds that SHA (`--force-with-lease`), so another session's pushes are never reverted.
- Every install (`.fork/install-release.sh`, any path) posts a "quit and reopen Supacode" notification when Supacode is running. The running copy keeps the replaced binary and fails macOS privacy checks: Screen Recording captures come back black with the toggle on. Signing is stable (Apple Development cert), so a relaunch is all it needs; the grant survives rebuilds.
- `bash .fork/test-sync.sh` exercises that, the build checkout and the lock, against throwaway repos (no build); run it after changing `sync.sh`.
- Build, lint, test and the Release install run in a private checkout of `personal` at `.build/fork-sync-checkout` (override with `FORK_SYNC_BUILD_DIR`), not in the main checkout (#27). Other sessions and editors build in the main checkout, and each regenerates or deletes the shared workspace and `.build/DerivedData`. It's a `git clone --shared` (no new `git worktree` entry, so nothing appears in Supacode's sidebar), with submodules borrowed from the main checkout via `--reference`. It is kept between syncs so builds stay incremental; delete it to force a cold build. Logs stay at `/tmp/fork-sync-<repo>-<step>.log`, plus `-checkout.log`.
- One sync at a time: `sync.sh` holds `.git/fork-sync.lock` (its pid inside). A second sync exits 1 while the holder is alive; a lock left by a dead process is taken over.
- The installed app is a **Release** build (`.fork/install-release.sh`, #13); `make build-app` (Debug) is only for lint/test. The script fails the sync if the built app has a `*.debug.dylib`, a non-blank `PostHogAPIKey`/`SentryDSN`, or `SUEnableAutomaticChecks` not `false`, or if `SupacodeReleaseDay` isn't stamped. The script stamps it with the UTC day of the upstream `v*` tag the tree is based on, as upstream's release CI does. Without it the license reads "Updates expired" and each new worktree spends a free creation. Run it alone with `bash .fork/install-release.sh [--no-install]` from the repo root.
- Release enforces the license: after the first Release install, activate it once in Settings › License. A license's `updatesThrough` date gates upstream releases published after it until renewal.
- `git rerere` is on, so a conflict resolved once is re-applied automatically next time.
- To record a `personal` merge resolution: on a scratch branch at the earlier `fork/*` branch, merge the later one, resolve, commit, delete the scratch branch. The next sync replays it.

## Resolving conflicts
- Keep upstream's behavior and re-apply the fork's intent on top of it (see "Fork changes").
- `AGENTS.md` conflicts (it lives on `fork/tooling`): take upstream's new `AGENTS.md` body and re-append our `## Fork (breynol01/supacode)` section at the end. rerere usually replays this.
- `CLAUDE.md` is upstream's **symlink** to `AGENTS.md`. Never write a "See AGENTS.md" pointer into it: that writes through the link and replaces `AGENTS.md` (which is how upstream's body was lost before 2026-12-05). The symlink already satisfies "CLAUDE.md only points at AGENTS.md".
- If upstream now does what a fork change did, shrink or drop that branch, and remove it from `.fork/branches.txt` when it's empty.
- After `git rebase --continue`, re-run `bash .fork/sync.sh`. Finished branches rebase as no-ops.
- Stacks: `sync.sh` rebases a branch whose parent in `.fork/branches.txt` was its ancestor with `--onto <new parent>`, so the stack stays linear. Never merge a parent into a child to carry a fix forward: `git rebase` flattens the merge and replays the whole stack (2026-12-14). Fix the owning branch, then cherry-pick the child's own commits onto it.
- Build gotcha: clear `.build/.tuist-generated-stamps/development` before `make test` (and after switching branches). `make build-app` followed by `make test` otherwise hangs with "test runner hung before establishing connection". The sync script clears it before every step.

## Starting new fork work
1. `git checkout -b fork/<name> $(git tag -l 'v*' --sort=-v:refname | head -1)` (or the current base).
2. Commit, and add the branch to `.fork/branches.txt` (on `fork/tooling`).
3. `bash .fork/sync.sh --rebuild` to regenerate `personal`, build, test and install.
