# GitHub integration audit (fork)

Audit for #5, taken 2026-12-05 against `personal`. It covers the eight upstream workflows named in the issue, what the app needs from GitHub, and what to turn back on. Rechecked 2026-12-17: a ninth workflow, `website`, arrived with a later upstream sync and is covered below.

## Summary

- Actions is **on** since 2026-12-31, for one workflow: the fork-owned `fork-pr` check (#44). None of the nine upstream workflows does useful work on this fork: each one either never triggers, cannot find its runner, fails on missing secrets, or enforces upstream's contribution policy against the fork's own rules. They are disabled in repo settings.
- The in-app GitHub integration does not depend on Actions. It shells out to the local `gh` CLI.
- `fork-pr` runs on every pull request into `personal` or `fork/*`. Without it the harness parked every PR as `reason:ci-never-triggered`. See [The fork PR check](#the-fork-pr-check).
- Do not delete or edit upstream's workflow files. Disable them per workflow in repo settings instead (see [Decision](#decision)), so syncs never conflict on them.

## State before the change

Live signals on 2026-12-05:

- `GET /repos/breynol01/supacode/actions/permissions` returns 403 for the harness token, so the setting itself was not read. `MEMORY.md` records Actions as disabled.
- Behavior is consistent with disabled. Opening #44 to #47 created no `issues`-triggered runs. The only two runs in the repo's history are `workflow_dispatch` stubs of `Pull request policy` on `harness/issue-1` and `harness/issue-3`; both sit `queued` with zero jobs.
- All nine workflows report `state: active` (`gh workflow list --all`, 2026-12-17), so nothing is disabled per workflow. Flipping the repo switch today would arm all of them at once.
- The repo is public. GitHub's billing docs say standard GitHub-hosted runners (which includes `macos-26` and `ubuntu-latest`) are not charged for public repositories. The 10x macOS multiplier only applies to private repos. Billing data was not readable from here; confirm the real figure under Settings > Billing > Usage.

## Workflow audit

No run on this fork has ever executed a job, so durations come from upstream (`supabitapp/supacode`), measured 2026-12-05. `ci`: 48 successful runs, median 14.2 min, range 8.7 to 51.9. `main`: six recent successful runs, median per job: `warm` 3.5 and 3.8, `test` 16.4, `build` 12.6, all other jobs under 1.

"Minutes" below are raw runner minutes per month on this fork if Actions were switched on with the files as they are. On a public repo the billed amount for standard runners is zero; if the repo ever went private, multiply macOS minutes by 10.

| Workflow | Trigger | Runner | Minutes/month on the fork | Recommendation | Why |
|---|---|---|---|---|---|
| `ci` | PR into `main` | `macos-26` | 0. No fork PR targets `main`. | Disable. Replace with #44. | Wrong base branch for the fork. Retargeted as is, it would run about 14 min per push with a warm cache, and the fork's 23 PRs opened from 2026-12-01 to 2026-12-05 suggest 400 to 1,500 macOS min a month. It also runs `tuist auth login` against upstream's Tuist project, which the fork cannot authenticate to. |
| `main` | Push to `main`, manual | `macos-26` x4, `depot-ubuntu-24.04` x5 | About 25 to 30 macOS min per push to `main`, always red. Roughly 0 to 1 push a month now. | Disable. | Upstream's release pipeline. `warm` (x2) and `test` run, then `build` stops at `secret SENTRY_DSN is not set`; signing, notarization, Sparkle and release publishing all need upstream secrets. `main` is an upstream mirror, last moved 2026-11-07, and `.fork/sync.sh` does not push it. If `main` had tracked upstream push for push (about 24 a month), this is about 700 macOS min a month of failed runs, and the likely source of the original burn. |
| `pr-policy` | `pull_request_target`, review events, daily cron, manual | `depot-ubuntu-24.04` | 0. Jobs never start. About 30 stuck runs a month from the cron alone. | Disable. | The Depot runner label belongs to upstream's org, so jobs queue until GitHub cancels them. The policy also contradicts the fork: it flags commits with an AI co-author trailer, which the fork requires, and its sweep closes PRs labeled `invalid`. |
| `issue-received` | Issue opened | `depot-ubuntu-24.04` | 0. Never starts. | Disable. | Would post upstream's "wait for a maintainer to add `ready`" comment on every harness issue. |
| `issue-ready` | Issue opened or labeled | `depot-ubuntu-24.04` | 0. Never starts. | Disable. | The fork has no `ready` label or triage step. Fires on every label change, and the harness relabels constantly. |
| `issue-normalize` | Issue opened or edited | `depot-ubuntu-24.04` | 0. Never starts. | Disable. | Strips `[Bug]`-style title tags from upstream's issue forms. Not used here. |
| `labels` | Push to `main` touching the file, manual | `depot-ubuntu-24.04` | 0. | Disable. | Upserts upstream's five policy labels. Four already exist; `ready` and the policy meaning of `invalid` are unwanted. |
| `pullfrog` | Manual only | `ubuntu-latest` | 0 unless dispatched. | Disable. | Third-party agent action that needs provider API keys as repo secrets. The harness already fills this role. |
| `website` | PR into `main` or push to `main` touching `apps/supacode.sh/**` or the workflow file, manual | `ubuntu-latest` x2 | 0. No fork PR targets `main` and `.fork/sync.sh` does not push it. About 1 Linux min per run if triggered. | Disable. | Builds and deploys upstream's marketing site to Cloudflare Pages. Upstream's seven runs to 2026-11-26 took 0.5 to 1.4 min. The `deploy` job is gated on repo variables the fork does not set, so it would skip; the check job would pass and prove nothing about the fork. Not in the issue's list of eight: it reached the fork after the issue was filed, which is the standing caveat below in practice. |

Moving upstream's Linux jobs to `ubuntu-latest` or a self-hosted runner was considered and rejected: the runner is not what is wrong with them, the behavior is.

## In-app integration is free

The PR popover, merge-queue state and availability polling run on the Mac through `gh`. Nothing in the path needs Actions to be enabled, and nothing consumes Actions minutes.

- Every GitHub call goes through `runGh` in `supacode/Clients/Forge/GitHub/GithubCLIClient.swift`, which resolves the `gh` executable and runs it in a login shell (`shell.runLogin`). There is no `URLSession` or `api.github.com` use under `supacode/Clients/Forge` or `supacode/Features/Repositories`.
- Pull requests, checks and merge-queue position: `batchPullRequests` runs `gh api graphql` with the query built by `makeBatchPullRequestsQuery`, which selects `statusCheckRollup` and, when the server supports it, `mergeQueueEntry { position estimatedTimeToMerge state }`. Views: `PullRequestChecksPopoverView.swift`, `PullRequestBadgeView.swift`.
- Availability: `GithubIntegrationClient.swift` probes `gh --version` (`isAvailableFetcher`) behind a 30-second cache. `RepositoriesFeature.githubIntegrationReducer` gates every refresh on `githubIntegrationAvailability == .available` and retries with backoff when the probe fails.
- Actions: merge, close, mark ready, re-run failed jobs and fetch logs are `gh pr merge|close|ready` and `gh run rerun|view`.

The cost is GitHub API rate limit on the signed-in `gh` account (5,000 REST and 5,000 GraphQL points an hour), not Actions minutes.

What was degraded while Actions was off:

- The checks list in the PR popover is empty for this repo, because no check runs exist for `statusCheckRollup` to return. Statuses from other sources (GitHub Apps, commit statuses) still show.
- `latestRun`, "re-run failed jobs" and the run-log actions have nothing to act on.
- Merge-queue state never appears for `breynol01/*` regardless of Actions: GitHub only offers merge queues on organization-owned repos.
- PR state, review decision, mergeability, additions and deletions, and merge/close/ready are unaffected.

## Decision

**Actions is on with an allowlist, and only `fork-pr` is enabled** (done 2026-12-31). To redo it, disable the upstream workflows (step 2) before enabling (step 1), so none of them is ever armed. These are repo settings; the harness token cannot read or write them.

1. Enable Actions with an allowlist. GitHub-owned actions cover `actions/checkout`, `actions/cache` and `actions/upload-artifact`; `jdx/mise-action` is the only third-party action the macOS setup needs.

   ```sh
   gh api -X PUT repos/breynol01/supacode/actions/permissions \
     -F enabled=true -f allowed_actions=selected
   gh api -X PUT repos/breynol01/supacode/actions/permissions/selected-actions \
     -F github_owned_allowed=true -F verified_allowed=false \
     -f 'patterns_allowed[]=jdx/mise-action@*'
   ```

2. Disable the nine upstream workflows. The state lives in repo settings, not the tree, so it survives every sync and touches no upstream file.

   ```sh
   for wf in ci main pullfrog issue-normalize issue-ready issue-received labels pr-policy website; do
     gh workflow disable "$wf.yml" --repo breynol01/supacode
   done
   gh workflow list --all --repo breynol01/supacode
   ```

3. Require approval before an outside contributor's pull request runs:

   ```sh
   gh api -X PUT repos/breynol01/supacode/actions/permissions/fork-pr-contributor-approval \
     -f approval_policy=all_external_contributors
   ```

Standing caveat: a workflow file that upstream adds in a later release arrives enabled. After each sync, run `gh workflow list --all` and disable anything new. With `allowed_actions=selected`, a new workflow that uses an unlisted third-party action fails at startup instead of running.

### Why not delete the files

Each fork change is a `fork/*` branch rebased onto every upstream release. Deleting or editing upstream's workflow files turns each upstream edit to them into a rebase conflict. A per-workflow disable has the same effect with no diff.

### The fork PR check

`.github/workflows/fork-pr.yml`, with its setup in `.github/actions/setup-fork-macos` (upstream's `setup-macos` minus the Tuist login).

- `changes` sorts the diff. Docs, `apps/`, `assets/` and `.fork/` changes skip the Mac jobs and still get a passing `fork-pr`.
- `mac`: `make lint`, `make build-app`, `make test`.
- `ios`: `make build-ios`, `make test-ios`, only when iOS, shared-package or project files change and the branch carries the iOS app.
- `fork-pr` always reports; read this one.
- `warm-caches` runs when `personal` is pushed. A pull request can only read caches from its base or the default branch, so this keeps the Ghostty and zmx builds warm.
- Runner: hosted `xcode-27`, free on a public repo, pinned to Xcode 27.3. `macos-26` stops at Xcode 26.6 and the Siri intents need the iOS 27.3 SDK. When the fork moves to a newer Xcode, change the default in the setup action.
- GitHub runs no `pull_request` workflow on a pull request with merge conflicts, so a conflicting harness PR still shows no check.
- First run: @@DURATION@@

### Self-hosted runner (not used)

The hosted runner is the first choice: it is free on a public repo and needs no upkeep. Use a self-hosted runner on the Mac only if hosted cold builds prove too slow without upstream's Tuist cache.

- Register under Settings > Actions > Runners > New self-hosted runner, with labels `self-hosted, macOS, ARM64, supacode-fork`, and target it with `runs-on: [self-hosted, supacode-fork]`.
- Give the job its own checkout and derived-data path. Other sessions build in the main checkout, which is the reason `.fork/sync.sh` already builds in a private one.
- Security: this repo is public, and GitHub advises against self-hosted runners on public repos because a pull request from any fork can run code on the machine. If used, trigger only when `github.event.pull_request.head.repo.full_name == github.repository`, and set Settings > Actions > General to require approval for all outside contributors.

## Follow-up issues

All four carry `needs-discussion`, a harness skip label, so nothing starts until it is chosen. Remove the label and add `ai-task` to hand one to the harness.

- #44: fork PR check on `personal` and `fork/*`. Shipped 2026-12-31.
- #45: cross-repo view of open PRs and issues for the signed-in account.
- #46: harness-label awareness (`ai-task`, `harness-blocked`, `reason:*`) on PRs and issues.
- #47: sidebar quick actions for pull requests.
