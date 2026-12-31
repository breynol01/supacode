#!/bin/bash
# Daily review (launchd): print the last day's activity digest, then let
# headless Claude file GitHub issues for new problems and leave a short
# summary. Digests and summaries land in ~/Library/Logs/Supacode/digests/.
set -uo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
REPO="${FORK_REPO:-$(git -C "$(dirname "$0")" rev-parse --show-toplevel)}" || exit 1
cd "$REPO" || exit 1

notify() { osascript -e "display notification \"$2\" with title \"Supacode activity\" subtitle \"$1\"" >/dev/null 2>&1; }
log() { echo "$(date '+%F %T') $*"; }

CLI="$(command -v supacode || echo /Applications/supacode.app/Contents/Resources/bin/supacode)"
OUT="$HOME/Library/Logs/Supacode/digests"
DAY="$(date +%F)"
DIGEST="$OUT/$DAY.md"
SUMMARY="$OUT/$DAY-review.md"
mkdir -p "$OUT"

if ! "$CLI" logs digest --since "${REVIEW_WINDOW:-24h}" > "$DIGEST" 2>>"$OUT/errors.log"; then
  log "digest failed (is the installed CLI older than fork/activity-log?)"
  notify "Digest failed" "supacode logs digest failed. See $OUT/errors.log"
  exit 1
fi
# Keep 30 days of digests.
find "$OUT" -name '20*.md' -mtime +30 -delete 2>/dev/null

if grep -q '^- Nothing needs a look.' "$DIGEST"; then
  log "quiet day"
  printf -- '- Quiet day: nothing in the activity log needs a look.\n' > "$SUMMARY"
  exit 0
fi

log "reviewing $DIGEST"
# A heredoc inside $(...) breaks on apostrophes, so read it into a variable.
read -r -d '' PROMPT <<PROMPT_END
You are reviewing yesterday's Supacode activity digest at $DIGEST (the Mac app and the Supacode Remote iOS/iPad app). The repository is $REPO, Benjamin's private-use fork; FORK.md there maps code to fork/* branches.

1. Read the digest. Decide which entries are real defects or friction worth fixing: NEW problems, crashes and unclean exits, slow actions, and actions repeated quickly. Known (not NEW) problems and one-off network blips usually are not.
2. For each one worth fixing, check for an existing issue first: gh issue list --repo breynol01/supacode --state all --search "sig:<id>" (or the event name for entries without a sig). If an open issue exists, add a short comment with today's count instead of filing a new one. If that open issue already has an open pull request (harness/issue-<number>) and what you see today shows its fix would miss part of the problem, say so in a comment on the pull request too: it lands automatically the next morning. If a closed one exists, first check whether today's events came from a build older than the fix (app_build_stale, or the app not relaunched since); if so, skip it. Otherwise file a new issue only if it is clearly a regression, and link the old one.
3. File new issues with gh issue create --repo breynol01/supacode, labels ai-task plus bug or enhancement. Title: a short description ending in [sig:<id>] when there is one. Body: what was seen (counts, times, which app), the likely code (search the repo; name files), the owning fork/* branch from FORK.md in a "Where" section, and a suggested fix. Read the code before guessing at causes.
4. The repository is PUBLIC. Issues must never contain home directory paths, usernames, hostnames, repository or worktree or branch names from the digest, client or company names, email addresses, or prompt text. Describe them generically ("a worktree", "a repository path").
5. Do not change any code, branches or files except writing the summary below. File at most 5 issues.
6. Write a bullet-only summary to $SUMMARY: one bullet per issue filed or commented (with its full URL), then one bullet per item you chose to skip and why. No narrative.
PROMPT_END
claude -p "$PROMPT" --permission-mode bypassPermissions 2>&1
log "claude exited $?"

if [ -s "$SUMMARY" ]; then
  filed="$(grep -c 'github.com/breynol01/supacode/issues' "$SUMMARY" || true)"
  notify "Daily review done" "$filed issue update(s). Summary: $SUMMARY"
else
  notify "Review needs you" "No summary written. See ~/Library/Logs/supacode-activity-review.log"
fi
