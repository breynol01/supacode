# Supacode Remote: setup

Supacode Remote is the fork's iPhone/iPad companion. It connects to your Mac over SSH and drives the `supacode` CLI that ships inside the app. From the phone you can:
- see repositories, worktrees, tabs and agent status;
- create worktrees and open tabs;
- type into the same live terminal the Mac shows;
- get a push when an agent needs you.

There is no server of ours and no relay. The phone talks to the Mac's `sshd`, and the Mac talks to Apple's push service directly. How it fits together: `ARCHITECTURE.md` → "Remote companion".

## 1. Reach the Mac from anywhere (Tailscale)
1. Install Tailscale on the Mac (Mac App Store), the iPhone and the iPad. Sign in to the same tailnet on all three.
2. Turn on MagicDNS in the Tailscale admin console. The Mac becomes `<machine-name>.<tailnet>.ts.net`.
3. On iOS, in the Tailscale app, turn on **VPN On Demand** so the tunnel comes up by itself.

Cloudflare works only through **WARP plus a private-network route**. That is raw TCP, so the app connects unchanged. A public hostname behind Access for SSH does **not** work: it needs `cloudflared` as a ProxyCommand, which an iOS app can't run.

## 2. Turn on SSH on the Mac
1. System Settings → General → Sharing → **Remote Login**: on. Limit it to your user. (Supacode → Settings → Remote Access has a button that opens this pane.)
2. Allow key auth only. Create `/etc/ssh/sshd_config.d/100-keys-only.conf` (it needs sudo) containing:
   ```
   PasswordAuthentication no
   KbdInteractiveAuthentication no
   ```
3. Restart sshd: turn Remote Login off and back on.

## 3. Keep the MacBook awake
A sleeping Mac can't be reached and can't send pushes. Nothing wakes a MacBook remotely, over Tailscale or anything else.
- **On power, lid closed:** `sudo pmset -c sleep 0 disablesleep 1`. Undo with `sudo pmset -c disablesleep 0`. An app like Amphetamine does the same on a schedule.
- **On battery, lid closed:** it sleeps. Plan for that.

## 4. Build and install the iOS app
1. Copy `Configurations/RemoteLocal.xcconfig.example` to `Configurations/RemoteLocal.xcconfig`. That file is git-ignored, because the repo is public. Set:
   - `SUPACODE_REMOTE_BUNDLE_ID`: a bundle ID in your own namespace.
   - `DEVELOPMENT_TEAM`: your Team ID.
2. In the Apple Developer portal, register that bundle ID with the **Push Notifications** capability.
   - The Share Extension ("Share → Supacode Remote") adds a second bundle ID, `<bundle id>.share`, and both use the App Group `group.<bundle id>`. Automatic signing registers them on a device build. For `make testflight`, create the group, enable it on both IDs, and make an App Store profile for the extension (`SUPACODE_REMOTE_SHARE_PROFILE`).
   - **Free (Personal) team:** it can't sign push, so also set `SUPACODE_REMOTE_ENTITLEMENTS = $(SRCROOT)/supacode-ios/SupacodeRemote-NoPush.entitlements` and skip step 6. Free-team builds expire after 7 days, and a device holds at most 3 free-team apps.
3. Build and test from the command line:
   ```
   make build-ios
   make test-ios
   ```
4. For a cable-connected device without Xcode's UI: `xcodebuild ... -destination id=<udid> -allowProvisioningUpdates build`, then `xcrun devicectl device install app --device <udid> <SupacodeRemote.app>`. The app writes its public key to `Documents/device-public-key.txt`; `xcrun devicectl device copy from --domain-type appDataContainer --domain-identifier <bundle id> --source Documents/device-public-key.txt ...` pairs without the clipboard.
5. For a device: open `supacode.xcworkspace`, pick the `supacode-ios` scheme and run it. Xcode asks once to trust SwiftTerm's build plugin; allow it. For TestFlight: Product → Archive, then Distribute App → TestFlight (Internal Only).
   - Keep it on **internal** testing. FSL-1.1 allows internal use but not a competing product.
   - App Store Connect asks about export compliance on each upload. The app uses standard SSH encryption only.

## 5. Pair the phone with the Mac
1. Open Supacode Remote. Settings opens on first launch. Enter:
   - **Mac address**: the MagicDNS name.
   - **User name**: your macOS short user name.
   - **CLI path**: copy it from Supacode → Settings → Remote Access on the Mac.
2. Under **This Device's SSH Key**, choose **Share Public Key**. It's a P-256 key generated in the Secure Enclave; the private half never leaves the phone.
3. On the Mac, append that line to `~/.ssh/authorized_keys`.
4. Tap **Test Connection**. The Mac's host key is pinned on first connect. If it ever changes, the app refuses to connect until you choose **Forget Pinned Host Key**.
5. Repeat on the iPad. Each device has its own key.

## 6. Push notifications
1. Apple Developer → Certificates, Identifiers & Profiles → **Keys** → create a key with **Apple Push Notifications service (APNs)** enabled. Download `AuthKey_<KEYID>.p8`. You can only download it once.
2. In Supacode → Settings → Remote Access, fill in:
   - **Team ID**.
   - **Key ID**. It fills itself in when you import a file named `AuthKey_<KEYID>.p8`.
   - **Companion bundle ID**: the same as `SUPACODE_REMOTE_BUNDLE_ID`.
3. Import the `.p8`. It goes into the login Keychain, never into a file.
4. Turn on **Send push notifications**.
5. Open the app on each device once while it's connected. It registers its push token, and the device appears under **Registered Devices**.
6. Tap **Send Test Push**.

What triggers a push:
- an agent waiting for input (time-sensitive);
- an agent finishing its turn;
- an agent erroring;
- terminal notifications.

By default pushes go out only when you're away from the Mac: the screen is locked, or there's been no input for 2 minutes. Each tab gets at most one push every 20 seconds. Tapping a push opens that tab's terminal.

### Actionable notifications (iPhone and Apple Watch)
With **Actionable notifications** on (Settings → Remote Access → Notify Me When; on by default), the push for a waiting Claude Code tab shows the prompt itself and carries buttons. A paired Apple Watch mirrors the iPhone's notification and runs the same buttons; there is no watch app.

| Prompt | The push shows | Buttons |
|---|---|---|
| Plan approval | The start of the plan | **Approve** (or **Approve 1**, **Approve 2**… when the plan offers several ways to approve, numbered as in the body), **Reject with feedback** |
| Question with 2 to 4 options | The question and "1) Foo · 2) Bar" | **1** to **4**, **Other…** (typed or dictated) |
| Permission request | The request and its options | **Allow**, **Deny** |
| Multi-select, more than 4 options, sign-in (`auth`) | The prompt, when there is one | None. Tap to open the chat. |

- **A button never types blind.** The phone connects over SSH, reads the tab's live screen and presses a key only while the same prompt is still up. If you already answered on the Mac, or a different prompt took its place, it presses nothing and posts "Prompt changed". If the Mac can't be reached within 20 seconds it posts "Couldn't answer from here". Tapping either opens the tab.
- **Buttons need an unlocked device.** On a locked iPhone, iOS asks for Face ID or the passcode first. A watch on your wrist is already unlocked.
- **Answered elsewhere:** the next time the app is open and refreshes, it removes the notifications of prompts whose tab is no longer waiting.
- **Mac asleep:** pushes come from the Mac, so none arrive while it sleeps, and a button tapped after it fell asleep ends in "Couldn't answer from here". See step 2.
- **Timing:** each SSH round trip of a button is written to the phone's diagnostics log as `[prompt-action] round trip took …`. iOS gives a notification button about 30 seconds in the background.
- An older companion build ignores the new fields and shows the push without buttons.

### Home Screen widget
Hold an empty spot on the Home Screen → Edit → Add Widget → Supacode Remote. Sizes: medium, large, extra-large portrait (iOS 27 and later) and extra-large landscape (iPad).

- **What it shows:** one row per agent tab: waiting on a prompt or stopped by an error, then "Your turn" (finished, newest first), then working, then pinned worktrees with no agent. Tap a row to open that tab; tap anywhere else for the list.
- **How fresh it is:** iOS decides. The widget refreshes itself every 15 minutes while something is running (hourly when quiet), and the Mac sends a silent push when a tab starts waiting, fails, finishes or is answered. iOS budgets both, so it can lag by minutes. It always shows the time of its data, and ↻ refreshes it now.
- **"Can't reach Mac":** the rows are the last ones it got, dimmed.
- **Setup:** none beyond the app. Open the app once after installing, so the widget gets its key and your Mac's pinned host key. The widget never trusts a new Mac by itself.
- **Pushes:** needs steps 1 to 4 above. **Only when I'm away** and the per-event switches don't apply to it, since it makes no sound.

### Start a session by voice
Say what to work on, and it becomes the first message of a new Claude Code session: a new worktree in the project you name, in plan mode.

- **Siri (iOS 27.3 and later, a preview of Siri AI):** "In Supacode, start a session in Billing. Let's fix the retry…" Siri answers "Started in billing-api" without opening the app. It asks which project when several fit. The phone must be unlocked, and the request must name the app unless the app is already open. Siri AI must be on (**Settings → Siri → Upgrade to Siri AI (Beta)**).
- **Voice screen, for long messages:** tap the microphone in the list, say "Talk to Supacode" to Siri, or put the **Talk to Claude** shortcut on the Action button. It opens listening and keeps going through pauses until you tap Stop or Send. Speech is transcribed on the device.
- **Which project:** it comes from your words. Send stays off until one is clear; tap a suggestion or **Start in** to choose.
- **If it doesn't start:** your words stay on the phone. After Siri, a notification opens the voice screen with them.
- **Start command:** uses **Settings → New Worktree** when it starts `claude`, otherwise `claude --permission-mode plan`.

## 7. Let remote commands through
Remote tab commands (`tab new` with input, `tab send`) arrive as CLI commands. If **Developer → Allow dangerous actions** doesn't cover the CLI, Supacode shows a confirmation dialog on the Mac and the remote command waits until it times out. Choose an option that includes the CLI.

## Using the terminal
- Tapping a tab attaches to the tab's zmx session, the same one the Mac pane shows.
- **Done** detaches. The session and the Mac pane keep running.
- The bar above the keyboard has Esc, Ctrl, Tab and arrow keys. On iPad, a hardware keyboard works directly.
- **Size follows whoever typed last.** zmx makes the client that last sent keyboard input the "leader", and the leader sets the terminal size. Type on the phone and the session reflows to the phone's width, including the Mac pane. Type on the Mac and it takes the size back. Until you type, the phone only watches, and long lines may wrap oddly.
- Browser tabs can't be opened remotely.

## Testing
- `make test-ios`: reducer and terminal-filter unit tests.
- `make test-ios-ui`: XCUITest against an in-memory fake Mac (`-supacode-uitest-fake`, see `supacode-ios/App/UITestSupport.swift`). No SSH and no side effects, so it's safe to run anytime. It covers the list, New Worktree, Send a Line, New Tab with the terminal plus Done, and Archive.
- `make test-ios-live IOS_SIMULATOR_ID=<udid> SUPACODE_LIVE_REPO=<repo>`: an end-to-end smoke test against this Mac over localhost SSH. It creates a `uitest-*` worktree, sends a line, attaches, detaches, then archives the worktree.
  - Needs Remote Login, the simulator's key in `authorized_keys`, and the app's host set to `127.0.0.1`.
  - The archived `uitest-*` worktrees stay in the repository's archive.
- `make test-ios-push IOS_SIMULATOR_ID=<udid>`: notification tap routing without APNs. It sends local pushes with `xcrun simctl push` (`supacode-iosUITests/Fixtures/awaiting-input.apns`) while a fake-Mac UI test taps the banner and expects the tab's terminal to open. Real delivery through Apple needs the `.p8` key setup in step 6.
- `make test-ios-widget IOS_SIMULATOR_ID=<udid>`: adds the widget to the simulator's Home Screen and taps a row, against the fake Mac. `WIDGET_SHOTS=<folder>` saves a picture of each size.
- `make test-ios-live-voice IOS_SIMULATOR_ID=<udid> LIVE_SPEECH="In the <project> project, …"`: starts a real Claude session on this Mac from scripted words. It leaves the worktree, so delete it afterwards.
- `make test-ios-siri IOS_DEVICE_ID=<udid>`: speaks scripted requests to Siri on an unlocked iPhone and reports what Siri passed to the app. The app rehearses with made-up projects, so no session starts.
- The Simulator suites run headless: they never use the Mac's mouse or keyboard.

## Troubleshooting
| Symptom | Check |
|---|---|
| "Can't Reach Your Mac" | Mac awake? Tailscale connected on both ends? Does `ssh <user>@<mac>.ts.net` work from another machine? |
| "The Mac rejected this device's key" | Public key in `~/.ssh/authorized_keys`, file mode 600, `~/.ssh` 700. |
| "Host key changed" | Expected after reinstalling macOS; otherwise investigate before forgetting the pin. |
| Commands hang, then time out | A confirmation dialog is open on the Mac. See step 7. |
| No pushes | Settings → Remote Access → Send Test Push shows the APNs error. `BadDeviceToken` usually means a sandbox build's token sent to production, or the reverse. Reopen the app to re-register. |
| The widget says "Open Supacode Remote to connect" | Open the app while it can reach the Mac, then tap ↻. |
| The widget never updates by itself | Open the app once with the widget added: the first refresh registers it with the Mac. The Mac app must be new enough (remote protocol revision 5). |
| "That terminal is no longer open on the Mac" | The tab was closed on the Mac. Pull to refresh. |
| `make test-ios`: "test runner hung before establishing connection" | Run it again; if it repeats, reboot the simulator (`xcrun simctl shutdown all`). |
| "The Mac rejected this device's key" with the key present | sshd's StrictModes ignores `authorized_keys` when your home folder or `~/.ssh` is writable by others. `chmod 755 ~`. |
| "Personal development teams ... do not support the Push Notifications capability" | Free team. Use the no-push entitlements (step 4.2). |
| Install fails: "maximum number of installed apps using a free developer profile" | Free teams get 3 sideloaded apps per device. Remove one, or use a paid team. |
| Can't reach the Mac on Wi-Fi, no SSH attempt arrives | iOS Settings → Privacy & Security → Local Network → Supacode Remote on. |
| `tailscale`: "client version != tailscaled server version" | Two installs. Keep one: with Homebrew, `sudo $(brew --prefix tailscale)/bin/tailscaled install-system-daemon` replaces the old daemon and keeps your login. |
