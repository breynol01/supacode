# MEMORY: fork decisions and history

Durable facts and records of completed work. Historical; for current policy, `AGENTS.md` wins.

## 2026-11-11: fork created
- Forked supabitapp/supacode at upstream `main` (2026-11-07). Built the browser pane, the background-work indicator, and turned off auto-update.
- Policy: follow upstream **releases only** (`v*`). The fork stays public, guarded by a local pre-push hook. GitHub Actions is disabled on the fork.
- Release sync is automated (`FORK.md`). The full pipeline (3842 tests) and the rerere conflict replay were both verified.

## 2026-11-17: sidebar repository groups
- Added `fork/sidebar-groups`: repos can be tagged with a group (e.g. Work / Personal / Music) and render under collapsible headers. Design: `docs/superpowers/specs/2026-11-17-sidebar-project-groups-design.md` on that branch.
- Called "Group" in code and UI because "folder" already means two things: a non-git directory opened as a project (`SidebarStructure.Section.folder`) and the worktree folders from `fork/sidebar-folders`.
- Groups sort A-Z with ungrouped repos last; there is no manual group order. A group is a tag on each repo, not a container, so the persisted repo order and `.repositoriesMoved` are unchanged. `SidebarStructure.repositoryMove` only rejects drops that cross a group boundary.
- Collapsed-group members are dropped from `expandedRepositoryIDs`, so hotkeys and arrow navigation skip them the same way they skip a collapsed repo.

## 2026-11-25: passkeys in browser panes (Chrome sign-in bridge)
- Passkeys and 1Password can't work inside a `WKWebView` without Apple's restricted browser entitlement. Benjamin declined to request it.
- The first fallback (an "Open in Browser" hand-off) was rejected: the session has to end up inside the pane.
- Shipped a Chrome popup plus cookie import on `fork/browser-pane` (see `ARCHITECTURE.md` › Browser pane). QA'd on GitHub and on a HubSpot record list: the pane stayed signed in across navigation and a relaunch.
- Not yet QA'd: a fresh passkey sign-in through 1Password in the popup. Chrome was already signed in on both runs.
- Follow-up: the bridge only reads the last-used Chrome profile (https://github.com/breynol01/supacode/issues/9).

## 2026-12-02: remote companion (iOS)
- Built Supacode Remote on `fork/remote-companion` (cut from v0.11.9). A first pass in a cloud session was lost: its commits never reached GitHub (no push access there) and didn't survive the teleport. It was rebuilt locally from the transcript and compiled for the first time here.
- **Transport is SSH over Tailscale, no server of our own.** A custom listener plus relay was rejected: too much to secure and host for one user. Cloudflare works only through WARP plus a private-network route; Access-for-SSH needs `cloudflared` as a ProxyCommand, which an iOS app can't run.
- **The CLI is the API.** The phone runs `supacode remote …` and existing commands over SSH exec channels, so there is no second control path to keep in sync with deeplinks.
- **Terminal is SwiftTerm, not Ghostty.** The pinned Ghostty refuses the full iOS build; only libghostty-vt builds there. The phone attaches to the tab's existing zmx session.
- **Size follows the last typist.** zmx already makes the client that last sent keyboard input the size leader and ignores terminal replies and mouse events. No zmx patch.
- **APNs pushes go straight from the Mac** (ES256 token, `.p8` in the Keychain). No pushes while the Mac sleeps, which is also when it can't be reached.
- Dependencies pinned exact: Citadel 0.12.1 (pulls its own swift-nio-ssh fork, `Wellz26/swift-nio-ssh` 0.3.x) and SwiftTerm v1.99.3 (v1.99.4 skipped as under two weeks old).

## 2026-12-03: backlog session (Obsidian, Chrome profiles, audit, sync safety)
- **Obsidian notes** (https://github.com/breynol01/supacode/pull/7, which targeted `main`) promoted to `fork/obsidian-open`. Decided: vault notes open in Obsidian from the inspector *and* terminal cmd-click.
- **Stale work closed:**
  - https://github.com/breynol01/supacode/pull/6: superseded by `fork/sidebar-folders`.
  - https://github.com/breynol01/supacode/issues/2: the browser pane already ships through `personal`.
  - Both asked for fork work to land on `main`.
- **Chrome profile picker** (https://github.com/breynol01/supacode/issues/9): profile chosen from a menu and remembered per site. "Done" now imports from the profile the popup used. Live two-profile QA is still Benjamin's step.
- **Fork audit** (https://github.com/breynol01/supacode/issues/4): strip nothing.
  - PostHog and Sentry are inert (blank keys, plus DEBUG).
  - Sparkle is off, and Actions are disabled.
  - The installed build was Debug, the only reason license enforcement was off. The owner holds a paid license, so the plan is Release builds: https://github.com/breynol01/supacode/issues/13.
- **Sync safety** (https://github.com/breynol01/supacode/issues/12): `sync.sh` force-pushed stale local refs. It reverted another session's `fork/remote-companion` commits once (restored by a re-push). Fixed with a preflight fast-forward plus an atomic `--force-with-lease` push.

## 2026-12-04: remote companion, native Claude chat
- **Decision:** Claude Code tabs open on the phone as a native chat, not a mirrored terminal ([#18](https://github.com/breynol01/supacode/pull/18)). The Mac pane is zmx's size leader, so mirroring either garbles the phone or resizes the Mac. Benjamin rejected every size compromise. Shell tabs keep the terminal.
- **No Mac app code:** the bundled CLI does it all. `remote claude` finds the session through `SUPACODE_SURFACE_ID` in the Claude process environment (sysctl `KERN_PROCARGS2`), never by rebuilding Claude's project folder name. `remote input` writes through `zmx send`, which doesn't take size leadership.
- **The screen, not the transcript, is the live source** for mode, busy and choice prompts. The transcript's `permission-mode` only updates on the next message. Mode switching presses Shift-Tab until the footer matches; it never assumes the cycle order, which depends on the session's settings.
- **Prompts** go in as a bracketed paste, then a separate `\r` about 150 ms later. A single write drops the Return.
- **Streaming** ([#19](https://github.com/breynol01/supacode/issues/19)): the chat reads one long-lived `remote claude --follow` exec channel (a JSON frame per change, blank-line heartbeat every 10 s) instead of an exec every 1.5 s. The follower still samples the screen with `zmx history --screen` (4/s while it changes, 1/s idle); zmx has no push. It exits after 5 minutes and the phone starts another, in case a channel the phone dropped never closes on the Mac. Polling stays as the fallback: a failed or silent (30 s) stream polls, and retries streaming every 20 polls.
- Follow-ups: background tabs closing on their own ([#20](https://github.com/breynol01/supacode/issues/20)).

## 2026-12-04: Supacode Remote on TestFlight, diagnostics suite
- **Headless TestFlight:** an App Store Connect API key (App Manager) plus manual App Store signing; no Xcode GUI. `make testflight` checks a build and uploads it. Keys come from the environment, team and bundle from the gitignored `Configurations/RemoteLocal.xcconfig`. Build 2 shipped.
- **Build 1 crashed on its first SSH connect** (null metadata in NIO's `ManagedAtomic`). Tuist links packages statically, and the linker dropped `Bool`'s swift-atomics `AtomicValue` conformance, which nothing references by symbol (tuist/tuist#5794). Fixed with `-ObjC` on the iOS target ([#28](https://github.com/breynol01/supacode/pull/28)).
- **Diagnostics suite** ([#30](https://github.com/breynol01/supacode/pull/30)): the phone keeps breadcrumbs, an unclean-exit marker and MetricKit reports, and sends them to the Mac after each connection (`supacode remote diagnostics upload`, into `~/Library/Logs/SupacodeRemote/<device>/`). Settings → Diagnostics runs a step-by-step connection check that includes the Mac's `supacode remote doctor`. Failures stay on screen while retrying.
- **`make testflight` guards:** a Release simulator self-test (`-supacode-self-test`), Bool's conformance in the archive dSYM, and `aps-environment`. `ITSAppUsesNonExemptEncryption=NO` skips export compliance.
- **Concurrent connects share one dial** ([#36](https://github.com/breynol01/supacode/pull/36), fixes [#34](https://github.com/breynol01/supacode/issues/34)), found in the first phone breadcrumbs. `RemoteConnection.client(for:)` re-entered across its dial `await`, so the poll, push registration and diagnostics each dialed and dropped each other's client. `SingleFlight` coalesces them.
- **Local first:** the everyday loop is `make install-ios-device` (Debug onto the cabled device, about 2 min; [#37](https://github.com/breynol01/supacode/pull/37)). TestFlight takes about 20 min per change (archive, upload, Apple processing) and is only for shipping a tested batch.

## 2026-12-04: license "Updates expired" + isolated sync builds
- **License:** fork Release builds left `SUPACODE_RELEASE_DAY` blank. An active license then read "Updates expired" and every new worktree spent a free creation. `install-release.sh` now stamps the UTC day of the upstream `v*` tag the tree is based on and fails the install if it's missing (79832e29).
- **Sync isolation** (https://github.com/breynol01/supacode/issues/27):
  - `sync.sh` builds, tests and installs in a private shared clone at `.build/fork-sync-checkout`, with a pid lock (https://github.com/breynol01/supacode/pull/31).
  - A `--rebuild` skips fork branches already on the target, so another session's worktree holding one no longer stops the sync (https://github.com/breynol01/supacode/pull/32).

## 2026-12-05: context dial on sidebar rows
- Added `fork/context-dial`: a ring plus percentage on each worktree row showing how much of Claude Code's context window the deepest session there has used.
- **Source is Claude Code's status line JSON** (`context_window.used_percentage`, measured against the auto-compact window). Hooks carry no token data. The Claude integration installs a `statusLine` command that writes `OSC 3008 kind=context;used=<n>` to the agent's tty.
- **The dial fills when a row's terminal attaches.** Rows not opened since launch stay blank until clicked. A 30s `refreshInterval` was tried and reverted at Benjamin's call; filling unopened rows isn't wanted.
- PR https://github.com/breynol01/supacode/pull/48 was merged into `main` by mistake (a stale memory note said fork PRs target `main`). `main` was reset to 3fe6257d and the work moved to the fork branch.

## 2026-12-05: remote pager and native /side
- Added `fork/remote-pager` on top of `fork/shared-sidebar`: one tap to a worktree's only Claude tab, swipe across its tabs, `/side` drawn natively, push taps land on their tab. QA passed on Benjamin's iPhone.
- **The push already carried the surface.** The "wrong spot" bug was two fighting covers and a pending open that never expired, not the Mac payload.
- **Native over reflow:** `/side` is structured JSON behind the scenes, so the mod publishes a descriptor and the phone reads the JSON. Reflowing the ANSI box art was rejected.
- **"Updated N sec ago"** shows on the worktree list and each worktree's tab list, not inside the pager (Benjamin's call).
- Next: make the chat page copy the Claude iOS chat UX, https://github.com/breynol01/supacode/issues/52.

## 2026-12-06: unarchive from Remote, question card fits its options
- Supacode Remote can unarchive worktrees: swipe or long-press an archived row (Show Archived on), or the detail view's button. It runs the existing `supacode worktree unarchive -w <id> --background`, with no confirm, the same as the Mac's one-click Unarchive. In TestFlight build 2.
- The multiselect question card sizes to its options (capped at 40% of the screen) instead of keeping its tall height on the two-row review step, https://github.com/breynol01/supacode/pull/40. Not in TestFlight yet.
- Multiselect answering no longer flickers, https://github.com/breynol01/supacode/pull/57: taps are kept locally until the screen agrees, and Submit keeps the card (disabled, with a spinner) until the review page arrives. Verified on the iPad. Long questions drawn with a `│ ` bar parse cleanly since https://github.com/breynol01/supacode/pull/39.
- Hands-on QA still open lives in https://github.com/breynol01/supacode/issues/56 (Benjamin's call: remaining QA steps go in GitHub, not only the sidebar).

## 2026-12-07: shared Claude panel (native /side on Mac and phone)
- `fork/shared-claude-panel` (top of the linear stack) replaces the `/side` terminal split with a native Claude inspector pane on the Mac (toolbar checklist button with an orange pending dot, ⌥⌘P) and a Panel sheet on the phone's chat page. QA passed on Benjamin's Mac and iPhone. Needs claude-mods sidebar ≥ 0.11.0, https://github.com/breynol01/claude-mods/pull/42.
- Benjamin's calls: replace the split (it stays only as a fallback for builds without the pane), auto-open on the first goal/plan/task/Your move item, and only Your move items are clickable (plan steps and tasks stay read-only).
- **Shared first** (Benjamin, 2026-12-06): one `SidePanelFeature` in the new multiplatform `SupacodeFeatures` target and one view in `SupacodeUI`; each app registers only its live client (Mac: bundled CLI; phone: the same command lines over SSH). Rule recorded in `AGENTS.md`.
- The plan renders as block Markdown (`MarkdownBlocksView`: headings, lists, task boxes, code, tables); Files changed is a collapsed drawer; Context is a footer pinned under the list.
- A tick's error (Claude is asking) lives in `humanError`: a successful poll used to clear it within 2s, before it could be read. Caught by the fake-Mac XCUITest `testPanelButtonOpensTheClaudePanelAndTicks`.
- Follow-ups: https://github.com/breynol01/supacode/issues/62 (drop a worktree's .build on archive), https://github.com/breynol01/supacode/issues/63 (phone Panel badge).

## 2026-12-08: attach files from Supacode Remote (phone → Mac), issue #60
- The composer's `+` (Photos, Camera, Files, Paste), drag and drop, and chips above the field. Send uploads the chips first, then types the prompt. A failed upload keeps the draft and its chips, and a retry sends only what's missing.
- Transport: `supacode remote upload --surface --name --offset --total --data <base64>` (`--abort` drops a half-sent file). Files build in `.<name>.partial` and are renamed into `~/.supacode/remote-inbox/<SURFACE>/` on the last chunk, which prints the path. Chunks ride in the command line like `diagnostics upload`, not stdin: 96 KB raw each, because sshd drops packets over 256 KB.
- The prompt lists the paths under an `Attached files:` line (`RemoteUpload.prompt`). The line keeps a lone image path from being the whole paste, which Claude Code would turn into `[Image #1]` and never echo back. The chat parses the same shape back into cards (`RemoteUpload.parse`), drawn with `AttachmentCard` from this device's kept copy.
- Photos become JPEG at most 2048 px unless already a small JPEG, PNG or GIF. 25 MB cap, as `remote send`.
- **Share Extension** (`supacode-ios-share`, "Share → Supacode Remote"): it has no SSH connection, so it only copies. The app saves the Claude tabs of each snapshot into the App Group (`RemoteShareInbox`, `group.<bundle id>`); the extension's picker reads that list, copies the shared files into `ShareInbox/shares/<id>/`, writes the manifest last, and opens the app (`supacode-remote://share`, through the responder chain). The app finds the share on foreground, opens the tab like a push tap, and hands the files to the chat as chips once that chat is live; links and text land in the draft. A share whose tab is gone waits a day, then is dropped.
- Signing: the App Group must exist on the team and be enabled on both App IDs (automatic signing does it on a device build). TestFlight needs a second profile for `<bundle id>.share` (`SUPACODE_REMOTE_SHARE_PROFILE`) and a regenerated app profile.
- **Unverified:** all the iOS code in this change, the extension included, was written in the Linux harness without a compiler or Tuist. CI builds only the Mac app and CLI, so run `make build-ios` and `make test-ios` before trusting it. The share sheet and drag and drop on real devices are left for Benjamin.

## 2026-12-10: harness carriers landed, paste a screenshot from the phone

- Harness PRs #69 (#60 attachments) and #70 (#61 send-folder prune) were carriers only: their commits were cherry-picked onto `fork/remote-send` and shipped via `sync.sh` (see FORK.md, "Overnight harness work").
- A screenshot copied on the phone now pastes straight into the chat's text box (long-press → Paste, or ⌘V) as an attachment (be27d217). Covered by `FakeMacUITests.testPastingAnImageIntoTheComposerAttachesIt`.
- The Share Extension's App Group can only be provisioned with an Apple ID signed into Xcode; the App Store Connect API key (App Manager) fails with "Authentication failed".
- `sync.sh` now builds outside `~/Documents` (`~/Library/Caches/supacode-fork-sync/`), copies `RemoteLocal.xcconfig` into its checkout, and `install-release.sh` unregisters stray `supacode.app` copies from LaunchServices.

## 2026-12-05: role labels on pinned worktrees
- https://github.com/breynol01/supacode/issues/1 asked for faster returns to "home base" worktrees. Chosen: a short role label on a pinned worktree (badge on the row, `repo · role` subtitle in the ⌘P switcher). Set in the Customize Appearance sheet.
- A role belongs to the pin: it is stored as `role` on the `.pinned` item in `sidebar.json` and dropped on unpin or archive.
- Deferred: a Recents section (⌘P is already MRU-ordered, and `worktreeMRU` is not persisted) and a ⌘⌥1–9 pinned jump (⌃1–9 already selects by sidebar slot).
- Written in the harness container, which has no Swift toolchain: the change was not compiled or tested there. Run `make build-app` and `make test` on a Mac before it goes into `personal`.

## 2026-12-05: agent browser access
- Built for https://github.com/breynol01/supacode/issues/3 by the harness on `harness/issue-3`. Design: `docs/design/agent-browser-access.md`.
- **CLI plus MCP, one path.** `supacode mcp` wraps the same socket queries as `supacode browser …`, following "the CLI is the API".
- **Scope comes from the caller's surface id**, resolved to a worktree by the app, not from `SUPACODE_WORKTREE_ID` (upstream has deprecated it).
- **Eval is off by default** because every pane shares one signed-in profile. Enable with `defaults write app.supabit.supacode browserAutomationAllowEvaluate -bool true`.
- Written in the Linux harness with no Swift toolchain: `make build-app` and `make test` have not been run on it yet.
- To ship, the work still has to move to a `fork/*` branch listed in `.fork/branches.txt`; a merge into `personal` alone is lost at the next sync.

## 2026-12-06: Claude chat color and formatting
- **What the Mac shows that the chat dropped** ([#22](https://github.com/breynol01/supacode/issues/22)): Edit/Write diffs, TodoWrite lists, tables, block quotes, nested and numbered lists, rules, colored tool status, and syntax highlighting in code blocks. All now render natively.
- **Diffs:** `remote claude` passes a compact `toolUseResult` (only `structuredPatch`, capped at 400 lines) on the user line that carries the `tool_result`. Until the result lands, and against an older Mac CLI, the phone builds the diff from the call's own `old_string` / `new_string` / `content`, without line numbers.
- **Markdown:** `ChatMarkdown` (`SupacodeRemoteKit`) splits a reply into blocks; inline syntax still goes through `AttributedString(markdown:)`. The plan sheet uses the same renderer.
- **Syntax highlighting (2026-12-25):** `ChatCodeHighlighter` (`SupacodeRemoteKit`) colors keywords, strings, comments and numbers in fenced code. One scanner with a small table per language family instead of a tokenizer per language, so still no highlighter dependency; a fence with no known language stays plain. Written in the Linux harness with no Swift toolchain: not compiled or run yet.

## 2026-12-11: actionable pushes (answer from the iPhone or the watch), issue #74 phase 1
- **No watch target yet.** An iPhone notification with actions mirrors to the paired watch, which runs the actions on the phone. Phase 2 (a watchOS app with real option labels, a "Waiting on you" list, multi-select) is still open in [#74](https://github.com/breynol01/supacode/issues/74).
- **Categories are fixed, so buttons are numbered.** iOS wants categories registered before the push arrives, so a button can't carry an option's label: questions get "1" to "4" plus "Other…", and the body lists "1) Foo · 2) Bar". A plan gets one Approve button per "Yes…" choice on screen (`PLAN_APPROVAL`, `PLAN_APPROVAL_2`…) plus "Reject with feedback".
- **The push is a hint, the screen is the truth.** `promptID` is an FNV-1a hash of surface, question and every choice on screen. The phone re-reads the screen over SSH and presses only on a match; otherwise "Prompt changed". Buttons require an unlocked device (`.authenticationRequired`).
- **Kind comes from the screen, not OSC 7501.** The presence record doesn't keep the `blocked` kind. Plan = `isPlanApproval`; permission = first choice starts with "Yes" and a "No" exists; anything else numbered is a question. An `auth` block draws no numbered prompt, so it gets a plain push.
- **Deny presses Esc; Allow presses the first choice.** "Reject with feedback" and "Other…" press the free-text choice (or the plan's "No, keep planning"), then send the text.
- **The agent's own notification can win the 20s slot**, so terminal-notification pushes carry the prompt too when one is on screen.
- **Unverified:** written in the Linux harness without a compiler, Tuist or a device. Run `make build-app`, `make test`, `make build-ios` and `make test-ios` before trusting it. The background-window timing on a real phone is logged (`[prompt-action] round trip took …`) but not yet measured. Hands-on QA: [#75](https://github.com/breynol01/supacode/issues/75).

## 2026-12-16: eleven parked harness PRs landed
- Eleven `harness/issue-N` PRs had parked against `personal` (PRs 42 to 80). Landed per FORK.md, Overnight harness work:
  - `fork/tooling`: #50 (sync.sh), #5 (Actions audit doc), and the canon notes below.
  - `fork/remote-quick-worktree`: #22, #29, #41. Merged forward into `fork/email-drafts` and `fork/activity-log`, which other sessions' worktrees hold.
  - `fork/activity-log`: #19, #71.
  - New branches: `fork/browser-agent-access` (#3), `fork/sidebar-roles` (#1), `fork/remote-prompt-actions` (#74).
  - Not landed: #11. `fork/shared-sidebar` already draws the Mac's own rows on the phone, so it would have been a second layout.
- None of it had been compiled. Fixes needed before it built and passed:
  - #1 targeted the Mac-only `TitleView`, which `fork/shared-sidebar` replaced. The role now rides `SidebarRowPresentation.role`.
  - Lint: a 3-member tuple (#1) and a 129-column line (#3).
  - #1's tests sent a sheet delegate with no sheet presented.
  - #19 and #22's CLI tests used `/bin/sleep` as the fake agent.
  - #71's lone Stop pill ignored taps on iPad.
- Result on the regenerated `personal`: build-app, lint, test (4,584 cases), build-ios, test-ios (137) and test-ios-ui (23 on iPhone) all pass. On the iPad Air 11-inch simulator #29's focus failure and the image-paste test now pass. `testPanelButtonOpensTheClaudePanelAndTicks` and `testSwipeReachesTheSidePanel` already failed on iPad before this landing.

## Lessons (non-obvious)
- macOS hides an Apple platform binary's environment from `KERN_PROCARGS2` and `ps -E`. A test that fakes a `claude` process with `/bin/sleep` is never found by `SUPACODE_SURFACE_ID`; use an ad-hoc signed copy (`codesign --force --sign -`). (2026-12-16)
- On iPad, `.buttonStyle(.plain)` around an interactive-glass label swallowed XCUITest taps that work on iPhone. Run `make test-ios-ui IOS_SIMULATOR_ID=<ipad>` for layout changes. (2026-12-16)
- **Claude Code presence:** Claude reports status itself via OSC 7501 (it probes the terminal at startup) and sends `state=clear` when a turn ends. An idle Claude therefore has *no* presence record. Supacode's Claude hooks were retired upstream (#939), so "Install" in Settings writes no hooks. That's by design.
- **Daemon-hosted sessions:** resuming can leave a session running under Claude's background daemon. It isn't a child of the tab, its `SUPACODE_SURFACE_ID` is stale, and drag-and-drop images into it fail (they work in a fresh tab).
- **Process probes in tests:** the test host is the live app, so a real system scan leaks actions into unrelated tests ("@Dependency(\.date) … test context"). Probes must be dependencies with an empty `testValue`.
- **"Test runner hung before establishing connection":** caused by a stale Tuist-generated project, not the code. Clear `.build/.tuist-generated-stamps/development` before `make test`.
- **Shortcut hints hide badges:** holding ⌘ shows the sidebar's ⌃N shortcut hints, which make row badges transparent. Screenshots taken with ⌘⇧4 never show badges.
- **Logging:** `SupaLogger` only prints to stdout in Debug builds. For a temporary diagnostic in an installed Debug build, use `os.Logger` and read it with `log show`.
- **Chrome cookie write-back:** Chrome saves cookie changes to its SQLite file in batches (2–30s). Reading right after a sign-in returns stale rows, which made the first bridge QA reload signed out.
- **WKWebView and passkeys:** `isUserVerifyingPlatformAuthenticatorAvailable()` and `isConditionalMediationAvailable()` return `false`, so most sites hide passkey sign-in and never call `navigator.credentials`.
- **The test host writes to the real home directory:** anything a unit test triggers that writes files (like the bridge trace) lands in `~/Library`. Gate it on `XCTestConfigurationFilePath`.
- **Client data in tests:** the fork is public. Use placeholder IDs in tests and fixtures, never a real client's portal or record ID; one had to be scrubbed from history once.
- **Toolchain:** the Metal toolchain installs without sudo: `xcodebuild -downloadComponent MetalToolchain`.
- **Shared state:** the Debug build shares its bundle id and `~/.config/supacode` with the release. Never run both at once.
- **iOS command-line builds:** SwiftTerm's build plugin fails `xcodebuild` with "Validate plug-in" unless `-skipPackagePluginValidation` is passed (Xcode's GUI asks once instead). `xcodebuild test` on an iOS simulator hangs "before establishing connection" with parallel testing on; `-parallel-testing-enabled NO` fixes it. `make build-ios` / `make test-ios` pass both.
- **zsh eats `$REF:path`:** in zsh, `git show $REF:supacode/...` breaks because `:s`, `:h` and friends are history modifiers. Write `${REF}:path`.
- **Fork sync and concurrent sessions:** before the 2026-12-03 fix, `sync.sh` force-pushed whatever the local refs held. Never push a `fork/tooling` change from another ref name, and treat exit 4 as "someone pushed; re-run".
- **`#expect` can't wrap a mutating call** ("cannot use mutating member on immutable value"). Assign the result to a `let` first.
- **Release-only link bugs need the device archive:** a simulator Release build kept the swift-atomics conformance even without `-ObjC`, so only the device archive reproduces the TestFlight crash. Check the archive's dSYM: the shipped binary is stripped, and `nm` on it finds nothing either way.
- **`grep -q` under `pipefail`:** `nm … | grep -q` fails when grep exits early and `nm` gets SIGPIPE. Use `awk … END { exit !found }`.
- **`xcodebuild -exportArchive` with `manageAppVersionAndBuildNumber`** asks App Store Connect for the next build number and hangs without the API key. Check-only exports turn it off.
- **Don't build installs in the main checkout:** other sessions build there too (`make test-ios-live`), and editors run `sourcekit-lsp`. Each regenerates or deletes the shared workspace and `.build/DerivedData` mid-build, which shows up as missing files, a missing SDK stat cache, or "no scheme named supacode". Let `sync.sh` build in its private checkout.
- **Overlapping fork branches must stack:** `sync.sh` aborts when a merge into `personal` conflicts, even if rerere already resolved it (only rebases auto-continue). Two branches that touch the same hunk need the later one rebased onto the earlier, noted in `FORK.md`.
- **Claude status line delivery:** Claude reloads `settings.json` mid-session and runs a new status line at once. That one report is dropped for a row whose terminal isn't attached yet, so an idle session reports only on its next turn.
- **Shared sidebar (2026-12-05):** the iOS companion drifted from the Mac (no Pinned section, its own Active rule, none of the Mac-only badges) because it rebuilt rows from a cut-down DTO. Rows now come from one `SidebarRowPresentation` the Mac computes and sends, drawn by shared `SupacodeUI` views. A Mirror-based coverage test forces every new `SidebarItemFeature.State` field to be classified, which is what makes Mac row features reach iOS automatically.
- **`CLAUDE.md` is a symlink to `AGENTS.md`:** upstream ships it that way. Writing "See AGENTS.md" into `CLAUDE.md` overwrote upstream's AGENTS.md body once (restored 2026-12-05). Edit `AGENTS.md` only.
- **Simulator "Application failed preflight checks":** a leftover install of the app under the other bundle ID wedges the iOS test launch. Uninstall both bundle IDs from the simulator and reboot it. Also move the gitignored `RemoteLocal.xcconfig` aside for simulator tests; it's only for device builds.
- **Screen polling races taps:** a `zmx history --screen` read already in flight when a key is sent returns the old screen. Applying it undoes an optimistic update (the multiselect flicker). Keep pending local edits until a read agrees, with a read budget so a lost key can't stick forever.
- **SwiftUI height caps:** `ViewThatFits` inside `.frame(maxHeight:)` stretches short content to the cap. Measure the content with `onGeometryChange` and set `.frame(height: min(measured, cap))`. A `safeAreaInset` bottom bar never scrolls, so anything tall in it must cap and scroll itself.
- **iPhone installs need `RemoteLocal.xcconfig`:** `make install-ios-device` only signs in a checkout that has the gitignored `Configurations/RemoteLocal.xcconfig` (team and bundle ID). The sync's `.build/fork-sync-checkout` and fresh clones lack it and fail with "requires a development team" or wildcard-profile push errors. Install from the main checkout right after a sync, when nothing else is building there.
- **"Multiple Supacode instances found" (2026-12-10):** a build product registered with LaunchServices (here the sync cache's Release app) got launched by bundle id and ran beside `/Applications/supacode.app`; two sockets in `/tmp/supacode-<uid>/` break the CLI and Remote. `install-release.sh` now unregisters every other `supacode.app` after install. To diagnose: `ls /tmp/supacode-$(id -u)` and `ps -o command -p <pid>`.
- **iOS `TextField` can't paste images:** SwiftUI's text field offers Paste only when the clipboard has text. The Remote composer is a `UITextView` (`ComposerTextView`) that overrides `canPerformAction`/`paste(_:)` and checks `UIPasteboard.hasImages`, which asks no paste permission.
- **Supersedes the `RemoteLocal.xcconfig` lesson above (2026-12-10):** `sync.sh` copies the file into its checkout, now at `~/Library/Caches/supacode-fork-sync/checkout`, so `make install-ios-device` from there signs.

## 2026-12-11: Jira issues in the Claude panel
- claude-mods sidebar 0.12.0 (https://github.com/breynol01/claude-mods/pull/45) detects Jira keys (typed prompts, worktree/branch name, Jira tool inputs, `/jira pin|unpin`) and writes `jira` to the snapshot with live status, summary, priority, due date and assignee.
- `fork/shared-claude-panel` renders it as the panel's first section (`SidePanel.JiraIssue`, `JiraRow`), on the Mac inspector and the phone alike. The app makes no Jira calls.
- Tests: `SupacodeFeaturesTests/SidePanelJiraTests.swift`; the FakeMac UI tests' panel fixture carries a Jira issue.
- QA passed on Mac, pin/unpin and iPhone (https://github.com/breynol01/supacode/issues/77).
- The sync's first `make test` crashed in `WorktreeTerminalManager.deinit` (`assumeIsolated` off main), and a re-run passed. Tracked in https://github.com/breynol01/supacode/issues/78.

## 2026-12-14: one-tap + on Supacode Remote
- `fork/remote-quick-worktree` (new top of the stack): with Settings › New Worktree › "Quick create on +" on (the default), a tap on a repository's "+" runs `repo worktree-new --random --fetch`. It then types the start command (default `claude --permission-mode plan`) into the new worktree's first tab and opens the chat with the keyboard up. Press and hold "+" for the sheet.
- `--random` exists because a blank branch from the phone went to `createRandomWorktreeInRepository`. With `promptForWorktreeCreation` on (the default), that showed the branch-name sheet on the Mac and stranded the phone's command.
- The command goes into the first tab with `tab send`, not a new tab. The first tab already exists when worktree-new returns, so it runs after the setup script and leaves no empty shell beside Claude. That avoided threading an initial command through `ensureInitialTab`.
- The "+" is a `Menu` with a `primaryAction`. A `.contextMenu` on the List section-header button never opened under XCUITest.
- Lesson: `sync.sh --rebuild` without `--target` syncs to the newest upstream tag. On 2026-12-14 that started a v0.11.11 sync, which conflicted in `fork/link-routing`. For a feature-only rebuild, pass `--target <current base tag>`.
- QA passed on the iPhone (https://github.com/breynol01/supacode/issues/56#issuecomment-7709656245).

## 2026-12-28: Home Screen widget for Supacode Remote
- `fork/remote-widget` (new top of the stack): medium, large and extra-large widgets that list sessions and open the tapped tab. Decision: widget only, nudged by a silent push from the Mac; no Live Activity, no answering prompts from the widget. How it works is in `ARCHITECTURE.md`.
- Same-day fix, "All quiet" while finished sessions waited: a finished agent reports `.idle`, which the widget first treated as nothing to do. It now shows as "Your turn", newest finished first. The Mac keeps state times across relaunches, so a session that finished before that change has no time until it next finishes.
- Same-day fix, ↻ looked dead: it worked but gave no sign. The rows now pulse and the arrow spins on tap, and a tap always fetches instead of reusing a cache under 10 s old.
- Lesson: WidgetKit draws every timeline entry before it shows the first. 37 entries took about 3 s in the simulator; 15 took about 1.6 s. Keep entries few.
- Lesson: a widget UI test run doesn't update a widget that is already installed. Run `xcrun simctl install` first, or the test exercises the old build.
- Lesson: an iOS-only change can land with `sync.sh --no-install`, so the Mac app needs no relaunch.
- QA passed on the iPhone for tap-through, ↻, "Your turn" and the large size (https://github.com/breynol01/supacode/issues/56). Not tested: extra-large on a device, the tinted style with real sessions, iPad, and the exact delay from a Mac change to the widget.

## 2026-12-30: a reader's tour of the fork
- `TOUR.md` (on `fork/tooling`) introduces the fork to someone who has never seen it: what's different, how the branches fit together, and what it takes to run. `FORK.md` stays the maintenance runbook. Update the tour when a headline feature lands or goes away.
- Links in the tour point at `fork/*` branches, so renaming or dropping a branch breaks them.
- Lesson: the `pre-push` hook checks commits only. Issue, PR and comment text is just as public and nothing scans it; a repro link in an issue carried a private name. Use a generic URL (`https://<site>.example/...`) in repro steps.
- Lesson: editing an issue leaves the old text in its public edit history. Refile a clean copy, repoint any PR that closes the old one, then delete the old issue.

## 2026-12-31: start a session by voice (Siri and a voice screen)
- `fork/remote-voice` (new top of the stack, https://github.com/breynol01/supacode/issues/154): name a project and a task, and the words become the first message of a plan-mode session in a new worktree. How it works is in `ARCHITECTURE.md`.
- Decisions: Siri first, then a voice screen for long messages; Siri stays hands-free and never opens the app; the phone must be unlocked; a clear project starts, an unclear one asks. A name that is also part of a longer one counts as unclear.
- Lesson: Siri AI can't be trusted to ask. It finds names in the enumerable list, not through `entities(matching:)`, and sometimes guesses at a vague one. The check belongs in the action.
- Lesson: `requestDisambiguation` doesn't resume a Siri tool call. Siri runs the action again from the start with the answer, so an action that asks must remember that it did, or it asks forever.
- Lesson: Siri's choices vary between runs. One pass proves little: repeat a case (`make test-ios-siri SIRI_ONLY="orion|synth" SIRI_REPEAT=5`). The phone needs Siri AI on, Auto-Lock on Never, and someone to approve the automation prompt within about 40 s.
- Lesson: `devicectl device info lockState` tells from the Mac whether the phone is locked. It showed that a session "started while locked" only started after Face ID had unlocked the phone.
- Fixed in `sync.sh`: started from a worktree that doesn't have `personal`, it merged every fork branch into the branch checked out there and would have pushed it. It now stops with exit 1.
- QA passed on the iPhone (https://github.com/breynol01/supacode/issues/156). Not tested: the notification after a failed Siri start on a real phone, and the iPad.
## 2026-12-21: agent presence survives an inherited agent environment (#107)

- Root cause: the app launched by `open` from inside a Claude Code session inherits `CLAUDE_CODE_DISABLE_TERMINAL_TITLE=1`, Ghostty passes it to every tab, and a `claude` that sees it skips its OSC 7501 probe. No report means no presence record, so no badge and no Claude inspector.
- `AgentEnvironmentScrub` unsets the leaked variables first thing in `SupacodeApp.init()`. Ghostty's `env =` can override a key but can't unset one.
- The liveness sweep seeds an idle, pid-bearing Claude record for a live `claude` (found by `SUPACODE_SURFACE_ID`) on a surface with no Claude record. A root `clear` idles a pid-bearing record instead of removing it; otherwise the sweep would seed it straight back and log a session end and start each time.
- Agent-run relaunches use `env -i HOME="$HOME" USER="$USER" open -a supacode` (FORK.md).

## 2026-12-22: long main-thread stalls always carry a sample, issue #114

- Five stalls of 7–19 s on Dec 18 were blocked in WindowServer surface allocation (`RB::SharedSurfaceGroup::add_subsurface`), with no Supacode frame on the stack; only the first had a sample. The watchdog now samples any stall that started unsampled and passes 10 s, outside the one-per-10-min limit (`main_thread_stall_sampled`, which the digest attaches to the open stall).
- Not changed, on purpose: the animated views (ping dots, shimmer, badges) and `ghostty_surface_free` on the main queue. The trigger is unconfirmed, `ShimmerHost` already animates in Core Animation, and the free was moved off the reducer turn but kept on main by upstream. Change them only after a reproduction (iOS UI tests looping in a simulator, Mac app visible with active agents) shows which one it is.

## 2026-12-31: parked harness fixes landed; landing is automatic
- 29 harness PRs had parked since 2026-12-17 because landing needed an agent session started by hand. The fixes now live on `fork/harness-fixes`, on top of the stack, and `.fork/land.sh` lands new ones daily (FORK.md, Overnight harness work). This replaces the 2026-12-10 rule that an agent session lands them.
- None of it had been compiled. Several fixes were written against the same code without knowing of each other; the SSH connection (#115, #116, #141, #150) had to be merged by hand.
- Two problems only showed up when the fixes met: blocking background dials (#150) would have stopped "start a session with Siri", which runs in the background, and a remembered address (#141) would have kept being dialed after it stopped working.
- When another session moves the branch below `fork/harness-fixes`, `sync.sh` merges it forward first, so the next upstream sync replays the fixes only (test-sync.sh case 12).
- Lesson: the harness records its verdict as a comment ("## Code Review: APPROVED"), not as a GitHub review. `reviewDecision` is always empty.
- Lesson: a worktree create still wastes one reload when it lands during the 30 s background refresh. The replacement is also a full load, so nothing is lost.

## 2027-01-01: one stall is one digest line, logged in order, issue #171

- The Dec 30 digest listed one 9 s stall twice, the second as "no recovery logged": the watchdog launched `sample` before logging `main_thread_stall`, so the recovery, logged from another queue, got in first. Stall events now carry the time they were detected and go through one serial queue, enqueued under the detector's lock; the stall is logged before `sample` launches, and the capture folder always arrives in `main_thread_stall_sampled` (no `capture` on `main_thread_stall` any more). The queue lives in `StallEventLog`, which takes its log sink and sampler as closures so `MainThreadWatchdogTests` can hold the sampler open and check the order.
- `findStalls` also joins a recovery logged up to 10 s before a stall whose `started_at` falls inside the recovery's span, which repairs logs already written, and attaches a sample logged up to 10 s after a recovery.
- The watchdog thread runs at `.userInitiated`: that stall was noticed at 8.4 s, not 5 s.
- A stale build with equal version strings reads "same version, rebuilt at <installed_at>"; fork rebuilds keep upstream's version.
