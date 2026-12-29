# Design: agent-aware browser pane

Issue: https://github.com/breynol01/supacode/issues/3

The agent running in a worktree's terminal can list, read and drive the browser panes of that same worktree.

## Decision: CLI and MCP, one implementation

- **The CLI is the API** (same call as the remote companion). `supacode browser …` sends socket queries to the running app. Nothing new listens anywhere.
- **MCP is a thin wrapper.** `supacode mcp` is a stdio MCP server inside the same binary. Each tool makes the same socket call as its CLI command, so there is no second control path to keep in sync.
- Why both: the CLI works for any agent or script with a shell. MCP gives Claude Code and others typed tools without teaching them the CLI, and returns screenshots as images.

## Commands and tools

| CLI | MCP tool | Does |
|---|---|---|
| `browser list` | `browser_list` | Browser panes in the worktree: id, URL, title |
| `browser info` | `browser_info` | URL, title, loading state |
| `browser text` | `browser_read_text` | The page's visible text (`document.body.innerText`) |
| `browser snapshot` | `browser_snapshot` | Outline of headings, links with targets, buttons and form fields |
| `browser navigate <url>` | `browser_navigate` | Load a URL, wait for the page (up to 15s), report where it landed |
| `browser screenshot [-o file]` | `browser_screenshot` | PNG of the visible page |
| `browser eval <script>` | `browser_evaluate` | Run JavaScript in the page (opt-in, see below) |

- `-p <id>` (MCP: `pane`) picks a pane by the id `browser list` prints. It is optional when the worktree has exactly one browser pane; with several, the app refuses and asks for an id.
- `eval` takes the body of an async function, so `return` the value: `supacode browser eval 'return document.title'`. The result prints as JSON.

## Security scope

- **Own worktree by default.** The CLI sends the caller's `SUPACODE_SURFACE_ID`. The app finds the worktree whose layout holds that terminal and resolves panes only inside it. A pane id from another worktree answers "No browser pane … in this worktree".
- **Explicit override.** `-w <worktree-id>` targets another worktree on purpose (CLI and `supacode mcp -w`). MCP tools take no worktree argument, so an agent cannot widen its own scope mid-session.
- **JavaScript is opt-in.** `eval` is refused until the user runs `defaults write app.supabit.supacode browserAutomationAllowEvaluate -bool true`. Every browser pane shares one signed-in profile, so arbitrary script in a page can act as the user on that site.
- **What the scope is not.** The app socket is a same-user Unix socket, and any process of that user can already send it commands. The scope keeps an agent from touching other worktrees by accident. It is not a sandbox against a hostile local process.
- Reading text, snapshots and screenshots exposes whatever the signed-in page shows. That is the point of the feature; keep it in mind before opening sensitive pages next to an agent.

## Wire shapes

Socket queries, string parameters, like the existing `query` resources.

- Request: `{"query": "<name>", "surfaceID" | "worktreeID": …, "pane"?: …, "url"?: …, "script"?: …}`
- Names: `browserPanes`, `browserInfo`, `browserText`, `browserSnapshot`, `browserNavigate`, `browserScreenshot`, `browserEvaluate`.
- `browserPanes` replies `{"ok": true, "data": [{id, tabID, paneID, url, title, loading?, focused?}]}`.
- The others reply `{"ok": true, "data": {id, tabID, paneID, url, title, …}}` plus one of `text`, `snapshot`, `png` (base64) or `result` (JSON text).
- Failures reply `{"ok": false, "error": "<message>"}`.

## Where it lives

- App: `supacode/Features/Browser/BrowserAutomation.swift`.
  - `BrowserAutomation` is pure: names, scope and target resolution over `PaneLayout`, the eval gate, the page scripts.
  - `BrowserQueryHandler` performs requests on the pane's `WKWebView`, reached through `ContentRuntime` and `BrowserContent.automationWebView`. No browser state is added to `LayoutFeature`.
  - Hooked into `supacodeApp.handleQuery`, next to the remote companion's queries.
- CLI: `supacode-cli/Commands/BrowserCommand.swift`, `MCPCommand.swift`, `Transport/BrowserClient.swift`.
- Tests: `BrowserAutomationTests` (scope, targets, gating) and `BrowserCommandCLITests` (the real binary against a fixture socket, including the MCP server).

## Use from Claude Code

```sh
claude mcp add supacode-browser -- supacode mcp
```

Start Claude in a Supacode terminal. The server inherits that terminal's surface id and is scoped to its worktree.

## Not in this version

- Click and type tools. With eval enabled an agent can do both in script; dedicated tools with element refs can follow.
- A settings toggle for eval (today: `defaults write`).
- Waiting for a pane that was never loaded. A browser pane in a worktree not yet selected since launch has no web view; the app says so.
- Daemon-hosted Claude sessions carry a stale `SUPACODE_SURFACE_ID` (see `ARCHITECTURE.md`, background work). They need `-w`.
