# A tour of this fork

This is a personal, unofficial fork of [Supacode](https://github.com/supabitapp/supacode), the macOS app for running coding agents in parallel worktrees. It follows upstream's releases and adds things I wanted while running Claude Code all day.

The theme is reach: see what every agent is doing, and answer it, without sitting at the Mac.

## What's different

- **Supacode Remote for iPhone and iPad.** See every worktree and agent, chat with a session, or type into the same live terminal the Mac shows. It connects over SSH, so there's no server or relay in the middle. [`fork/remote-companion`](https://github.com/breynol01/supacode/tree/fork/remote-companion)
- **Answer an agent from the notification.** A push shows the plan, question or permission request with buttons to reply. It checks that the same prompt is still on screen before it presses anything. [`fork/remote-prompt-actions`](https://github.com/breynol01/supacode/tree/fork/remote-prompt-actions)
- **A widget and voice.** The Home Screen widget lists the sessions that need you first. You can also say a project and a task, and it starts a plan-mode session in a new worktree. [`fork/remote-widget`](https://github.com/breynol01/supacode/tree/fork/remote-widget), [`fork/remote-voice`](https://github.com/breynol01/supacode/tree/fork/remote-voice)
- **Browser panes the agent can use.** Open a browser in a split beside the terminal. The agent in that worktree can read the page, navigate it and take screenshots, through the CLI or MCP. [`fork/browser-pane`](https://github.com/breynol01/supacode/tree/fork/browser-pane), [`fork/browser-agent-access`](https://github.com/breynol01/supacode/tree/fork/browser-agent-access)
- **More signal in the sidebar.** A dial shows how full Claude's context window is, and an hourglass marks an idle session that still has background commands running. [`fork/context-dial`](https://github.com/breynol01/supacode/tree/fork/context-dial), [`fork/background-work`](https://github.com/breynol01/supacode/tree/fork/background-work)
- **A Claude panel.** The session's plan, tasks and the steps waiting on you, in a native pane on the Mac and the phone. [`fork/shared-claude-panel`](https://github.com/breynol01/supacode/tree/fork/shared-claude-panel)

Voice is the newest piece and the least tested.

## How it's put together

- Each change has its own `fork/*` branch. [`.fork/branches.txt`](.fork/branches.txt) lists them in merge order, and [`FORK.md`](FORK.md) describes each one.
- `personal` is the build I run: the latest upstream release plus every branch. A script regenerates it on each sync, so read it but don't base work on it.
- The browser branches are fairly self-contained. Everything from `fork/background-work` down the list is one stack, where each branch contains the ones before it. To borrow something from there, compare a branch with the one listed above it.

## If you want to try it

It's set up for my machine, so expect some work:

- **Mac app:** builds from source like upstream, and release builds still need your own Supacode license.
- **Remote:** you build and sign the iOS app with your own Apple developer team and bundle ID, turn on SSH on the Mac, and use something like Tailscale to reach it away from home. Pushes need your own APNs key. The [setup guide](https://github.com/breynol01/supacode/blob/fork/remote-voice/docs/remote-setup.md) covers all of it.
- **Claude panel:** its data comes from a separate Claude Code plugin that isn't in this repo.

## License

Supacode is made by Supabit, LLC. This fork is under the same [FSL-1.1-ALv2 license](LICENSE), which doesn't allow using it in a competing commercial product. It isn't affiliated with or endorsed by Supabit.
