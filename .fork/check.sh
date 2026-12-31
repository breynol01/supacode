#!/bin/bash
# Weekly check (launchd): if upstream shipped a new release, hand the sync to
# headless Claude and notify with the outcome.
set -uo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
REPO="${FORK_REPO:-$(git -C "$(dirname "$0")" rev-parse --show-toplevel)}" || exit 1
cd "$REPO" || exit 1

notify() { osascript -e "display notification \"$2\" with title \"Supacode fork\" subtitle \"$1\"" >/dev/null 2>&1; }
log() { echo "$(date '+%F %T') $*"; }

# land.sh lands approved harness PRs daily. What it holds needs a person: list
# each with the reason it gave (FORK.md, Overnight harness work).
held="$(gh pr list --repo breynol01/supacode --state open --label landing-held --json number,comments \
  --jq '.[] | "#\(.number): " + ([.comments[].body | select(startswith("The daily landing is holding this PR: "))] | last // "no reason recorded" | sub("^The daily landing is holding this PR: "; "") | sub("\\. Land it by hand.*$"; ""))' 2>/dev/null)"
if [ -n "$held" ]; then
  count="$(wc -l <<<"$held" | tr -d ' ')"
  log "$count harness PR(s) held:"; echo "$held"
  notify "$count fix(es) held" "Ask Claude to look at the held supacode harness PRs. Reasons: ~/Library/Logs/supacode-fork-sync.log"
fi

# --force: upstream moves its `tip` tag, and a plain fetch then fails.
git fetch -q --force upstream --tags || { log "fetch failed"; exit 1; }
latest="$(git tag -l 'v*' --sort=-v:refname | head -1)"
if git merge-base --is-ancestor "$latest" personal; then
  log "up to date ($latest)"; exit 0
fi

log "new upstream release $latest; starting Claude sync"
notify "Syncing to $latest" "Upstream released $latest. Merging, testing, installing."
claude -p "Sync the Supacode fork to upstream release $latest. Use the supacode-fork-sync skill and follow FORK.md. Finish with a bullet summary." \
  --permission-mode bypassPermissions 2>&1
log "claude exited $?"

if git merge-base --is-ancestor "$latest" personal; then
  notify "Updated to $latest" "Fork rebuilt and installed. Relaunch Supacode to load it."
else
  notify "Sync needs you" "Couldn't finish syncing to $latest. See ~/Library/Logs/supacode-fork-sync.log"
fi
