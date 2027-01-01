#!/bin/bash
# Sync the fork to an upstream release: rebase each fork/* branch onto the
# target, regenerate `personal`, build + lint + test, install, push.
# Exit codes: 0 ok/up to date, 1 preflight, 2 rebase or personal-merge conflict, 3 build/lint/test failure,
# 4 push rejected (a branch changed on origin during the sync).
set -uo pipefail

# Branch switches rewrite this file, so run from a private copy.
if [ -z "${FORK_SYNC_REEXEC:-}" ]; then
  FORK_REPO="${FORK_REPO:-$(git -C "$(dirname "$0")" rev-parse --show-toplevel)}" || exit 1
  tmp="$(mktemp -t fork-sync).sh"
  cp "$0" "$tmp"
  FORK_SYNC_REEXEC=1 FORK_REPO="$FORK_REPO" exec bash "$tmp" "$@"
fi
cd "$FORK_REPO" || exit 1

target="" rebuild=0 install=1 push=1
while [ $# -gt 0 ]; do
  case "$1" in
    --target) target="$2"; shift ;;
    --rebuild) rebuild=1 ;;
    --no-install) install=0 ;;
    --no-push) push=0 ;;
    *) echo "unknown flag: $1"; exit 1 ;;
  esac
  shift
done

log() { echo "[fork-sync] $*"; }
logfile() { echo "${FORK_SYNC_LOG_DIR:-/tmp}/fork-sync-$(basename "$FORK_REPO")-$1.log"; }

# Sign with the local Apple Development identity when present. An ad-hoc
# signature changes on every rebuild, so macOS forgets privacy grants (the
# Documents-folder prompt) after each sync; a certificate signature is stable.
# The team ID is read from the local cert so it never lands in this repo.
# One-time setup: the key's access list must allow codesign (see FORK.md).
if [ -z "${XCODEBUILD_FLAGS:-}" ] && security find-identity -v -p codesigning 2>/dev/null | grep -q '"Apple Development:'; then
  team="$(security find-certificate -c "Apple Development:" -p 2>/dev/null \
    | openssl x509 -noout -subject -nameopt multiline 2>/dev/null \
    | awk -F' = ' '/organizationalUnitName/{print $2; exit}')"
  probe="$(mktemp -t fork-sign-probe)"; cp /usr/bin/true "$probe"
  if [ -z "$team" ]; then
    log "WARNING: no team ID in the Apple Development cert; building ad-hoc"
  elif ! codesign --force --sign "Apple Development" "$probe" >/dev/null 2>&1; then
    log "WARNING: codesign can't use the Apple Development key (see FORK.md); building ad-hoc"
  else
    export XCODEBUILD_FLAGS="CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=\"Apple Development\" DEVELOPMENT_TEAM=$team"
    log "signing with Apple Development identity"
  fi
  rm -f "$probe"
fi

# One sync at a time: a second one would rebase and build under the first.
lock="$(cd "$(git rev-parse --git-common-dir)" && pwd)/fork-sync.lock"
if ! mkdir "$lock" 2>/dev/null; then
  holder="$(cat "$lock/pid" 2>/dev/null)"
  if [ -n "$holder" ] && kill -0 "$holder" 2>/dev/null; then
    log "another sync is running (pid $holder); wait for it, then re-run"; exit 1
  fi
  log "taking over a stale sync lock (pid ${holder:-unknown})"
  rm -rf "$lock" && mkdir "$lock" || { log "could not take the sync lock: $lock"; exit 1; }
fi
echo $$ >"$lock/pid"
trap 'rm -rf "$lock"' EXIT

# Preflight.
# A Homebrew cask install of upstream Supacode gets upgraded by `brew upgrade`
# and overwrites the fork build in /Applications (2026-12-09).
if command -v brew >/dev/null && brew list --cask supacode >/dev/null 2>&1; then
  log "Homebrew's supacode cask is installed; 'brew upgrade' will overwrite the fork build. Remove it: brew uninstall --cask supacode"; exit 1
fi
if [ -n "$(git status --porcelain --untracked-files=no)" ]; then log "working tree has changes; commit or stash first"; exit 1; fi
if [ -d .git/rebase-merge ] || [ -d .git/rebase-apply ] || [ -d "$(git rev-parse --git-dir)/rebase-merge" ]; then
  log "a rebase is in progress; finish it (git rebase --continue) then re-run"; exit 1
fi
git config rerere.enabled true; git config rerere.autoupdate true

# The push at the end forces every fork branch, so local refs must first hold
# everything origin has: another session may have pushed since this checkout
# last fetched. Fast-forward what's behind; stop on anything diverged.
git fetch -q origin || { log "fetch origin failed"; exit 1; }
current="$(git symbolic-ref -q --short HEAD)"
leases=()
sync_with_origin() {
  local b="$1" remote="refs/remotes/origin/$1" local_sha remote_sha
  if ! remote_sha="$(git rev-parse -q --verify "$remote")"; then
    leases+=("--force-with-lease=$b:")  # must still be absent when we push
    return 0
  fi
  leases+=("--force-with-lease=$b:$remote_sha")
  if ! local_sha="$(git rev-parse -q --verify "refs/heads/$b")"; then
    git branch -q "$b" "$remote_sha"; log "created $b from origin"; return 0
  fi
  [ "$local_sha" = "$remote_sha" ] && return 0
  # personal is regenerated every sync; only the lease matters.
  [ "$b" = personal ] && return 0
  if ! git merge-base --is-ancestor "$local_sha" "$remote_sha"; then
    # Ahead, or rebased (an earlier --no-push sync): fine while origin holds no
    # commit that local lacks by patch.
    # A commit re-applied with a conflict fix has a new patch id, so also
    # accept one whose author date and subject local already has (rebase
    # keeps both).
    local missing="" c
    for c in $(git cherry "$local_sha" "$remote_sha" | sed -n 's/^+ //p'); do
      # Not grep -q: an early exit SIGPIPEs git log, and pipefail reads that as a miss.
      git log --format='%at %s' "$local_sha" | grep -xF "$(git log -1 --format='%at %s' "$c")" >/dev/null || missing+="$c "
    done
    [ -z "$missing" ] && return 0
    log "$b has commits on origin that local lacks; reconcile it, then re-run"
    for c in $missing; do echo "  origin only: $(git log -1 --format='%H %s' "$c")"; done
    return 1
  fi
  if [ "$b" = "$current" ]; then
    git merge -q --ff-only "$remote_sha" || return 1
  elif ! git fetch -q origin "$b:$b" 2>/dev/null; then
    log "$b is behind origin/$b but checked out in another worktree; update it there, then re-run"
    return 1
  fi
  log "fast-forwarded $b to origin ($(git rev-parse --short "$remote_sha"))"
}

# fork/tooling first: it holds the branch list.
sync_with_origin fork/tooling || exit 1
branches=()
while IFS= read -r line; do branches+=("$line"); done < <(git show fork/tooling:.fork/branches.txt | sed 's/#.*//' | awk 'NF')
[ ${#branches[@]} -gt 0 ] || { log "no branches in .fork/branches.txt"; exit 1; }
leases=()
for b in "${branches[@]}" personal; do sync_with_origin "$b" || exit 1; done

# --force: upstream rewrites its rolling `tip` tag; we only follow v* tags.
git fetch -q --force upstream --tags || { log "fetch upstream failed"; exit 1; }
[ -n "$target" ] || target="$(git tag -l 'v*' --sort=-v:refname | head -1)"
git rev-parse -q --verify "$target^{commit}" >/dev/null || { log "unknown target: $target"; exit 1; }

if [ $rebuild -eq 0 ] && git merge-base --is-ancestor "$target" personal 2>/dev/null; then
  log "up to date: personal already contains $target"; exit 0
fi
log "target: $target ($(git rev-parse --short "$target"))"

backup="backup/personal-$(date +%Y%m%d)"
git rev-parse -q --verify "refs/tags/$backup" >/dev/null || git tag "$backup" personal
log "backup tag: $backup"

# fork/harness-fixes sits on whichever branch is listed before it, and other
# sessions push that branch without touching this one. Merge it forward, or the
# next rebase would replay the whole stack instead of the fixes alone. Only
# when they share fork commits: a neighbor it isn't stacked on stays out.
below=""
for b in "${branches[@]}"; do
  if [ "$b" = fork/harness-fixes ] && git rev-parse -q --verify "refs/remotes/origin/$below" >/dev/null \
    && ! git merge-base --is-ancestor "$(git merge-base "refs/remotes/origin/$below" "$b")" "$target" \
    && ! git merge-base --is-ancestor "refs/remotes/origin/$below" "$b" && ! git merge-base --is-ancestor "$below" "$b"; then
    if ! tree="$(git merge-tree --write-tree "$b" "refs/remotes/origin/$below" 2>/dev/null)"; then
      log "CONFLICT merging $below into $b. Merge it by hand, then re-run this script."; exit 2
    fi
    merged="$(git commit-tree "$tree" -p "$b" -p "refs/remotes/origin/$below" -m "Merge $below into $b")" \
      && git update-ref "refs/heads/$b" "$merged" || exit 1
    log "merged $below forward into $b"
  fi
  below="$b"
done

prev=""
for b in "${branches[@]}"; do
  # A stacked branch (its parent in the list was an ancestor before this sync)
  # is rebased onto the parent's new commits, replaying only its own. Rebasing
  # each branch onto the target alone gives the parent's commits new SHAs in
  # every branch, so the stack stops being linear and personal's merges
  # conflict wherever a child edits its parent's lines (v0.11.11, 2026-12-14).
  # origin still holds the pre-sync parent until the push at the end, so this
  # also works on a re-run after a conflict.
  base="$target"; old_parent=""
  if [ -n "$prev" ] && old_parent="$(git rev-parse -q --verify "refs/remotes/origin/$prev")" \
    && { git merge-base --is-ancestor "$old_parent" "refs/remotes/origin/$b" 2>/dev/null \
      || { [ "$b" = fork/harness-fixes ] && git merge-base --is-ancestor "$old_parent" "$b"; }; }; then
    base="$prev"
  else
    old_parent=""
  fi
  prev="$b"
  # Already on its base (a --rebuild, or a re-run after a conflict): skip the
  # checkout. `git rebase` would check out the branch, which fails when another
  # session's worktree holds it and churns this checkout's files for nothing.
  if git merge-base --is-ancestor "$target" "$b" && git merge-base --is-ancestor "$base" "$b"; then
    log "$b already contains $target"; continue
  fi
  # git refuses to rebase a branch another worktree has checked out, and the
  # failure used to fall through to the next branch (2026-12-14).
  holder="$(git worktree list --porcelain | awk -v ref="branch refs/heads/$b" '/^worktree /{wt=substr($0,10)} $0==ref{print wt}')"
  if [ -n "$holder" ] && [ "$holder" != "$(git rev-parse --show-toplevel)" ]; then
    log "$b is checked out in $holder; detach it there (git -C <path> checkout --detach), then re-run"; exit 1
  fi
  if [ -n "$old_parent" ] && git merge-base --is-ancestor "$old_parent" "$b"; then
    log "rebasing $b onto $base (stacked)"
    rebase_args=(--onto "$base" "$old_parent" "$b")
  elif [ -n "$old_parent" ]; then
    # Already rebased onto the target by itself (an older sync.sh): its copies
    # of the parent's commits match the parent's patches, so rebase drops them.
    log "restacking $b onto $base"
    rebase_args=("$base" "$b")
  else
    log "rebasing $b onto $target"
    rebase_args=("$target" "$b")
  fi
  if ! git rebase -q "${rebase_args[@]}"; then
    if git diff --name-only --diff-filter=U | grep -q . ; then
      log "CONFLICT in $b. Resolve, 'git add', 'git rebase --continue', then re-run this script."
      git diff --name-only --diff-filter=U | sed 's/^/  conflicted: /'
      exit 2
    fi
    # rerere resolved everything; finish the rebase.
    GIT_EDITOR=true git rebase --continue || { log "rebase of $b could not continue"; exit 2; }
  fi
done

# Fork (shared sidebar): Supacode Remote draws rows from SidebarRowPresentation,
# so upstream row changes need a look even when the rebase was clean.
previous_base="$(git merge-base "$backup" "$target" 2>/dev/null || true)"
if [ -n "$previous_base" ]; then
  row_changes="$(git diff --name-only "$previous_base" "$target" -- \
    supacode/Features/Repositories/Views/SidebarItemView.swift \
    supacode/Features/Repositories/Reducer/SidebarItemFeature.swift)"
  if [ -n "$row_changes" ]; then
    log "WARNING: upstream changed the sidebar row. Map any new row UI into SidebarRowPresentation"
    log "  (SharedSidebarPresentationTests flags new fields) so Supacode Remote shows it too:"
    printf '%s\n' "$row_changes" | sed 's/^/  changed: /'
  fi
fi

log "regenerating personal"
# git refuses while another worktree holds personal (a sync started from a
# feature worktree). Going on would merge every branch into whatever is checked
# out here, and the push below would force it to origin (2026-12-30).
git checkout -q -B personal "$target" || { log "can't switch to personal; run the sync from the checkout that has it (FORK_REPO=<path>)"; exit 1; }
# A merge that fails without starting (no MERGE_HEAD, nothing unmerged) is a
# transient git error, such as "fatal: stash failed" or a lock held by the
# running app, not an overlap. Say what git said and retry it once (#94).
merge_branch() {
  local err
  err="$(git merge -q --no-ff --no-edit "$1" 2>&1 >/dev/null)" && return 0
  if ! git rev-parse -q --verify MERGE_HEAD >/dev/null && [ -z "$(git diff --name-only --diff-filter=U)" ]; then
    log "merge of $1 failed before starting; retrying once"
    printf '%s\n' "$err" | sed 's/^/  git: /'
    git merge --abort 2>/dev/null
    sleep 2
    git merge -q --no-ff --no-edit "$1" && return 0
  else
    printf '%s\n' "$err" >&2
  fi
  return 1
}

for b in "${branches[@]}"; do
  merge_branch "$b" && continue
  # rerere (autoupdate) stages what it resolved; anything still unmerged, or a
  # staged file that kept conflict markers, needs a person.
  unresolved="$(git diff --name-only --diff-filter=U)"
  # Files both sides changed are the ones a replayed resolution can have written.
  [ -n "$unresolved" ] || unresolved="$(LC_ALL=C comm -12 <(git diff --cached --name-only HEAD) <(git diff --cached --name-only MERGE_HEAD 2>/dev/null) \
    | while IFS= read -r f; do grep -lE '^(<<<<<<<|>>>>>>>)( |$)' -- "$f" 2>/dev/null; done)"
  if [ -n "$unresolved" ] || ! git rev-parse -q --verify MERGE_HEAD >/dev/null; then
    if git rev-parse -q --verify MERGE_HEAD >/dev/null; then
      log "merge of $b into personal conflicted (branches overlap)"
    else
      log "merge of $b into personal failed twice without a conflict (see git: above)"
    fi
    [ -z "$unresolved" ] || printf '%s\n' "$unresolved" | sed 's/^/  conflicted: /'
    git merge --abort 2>/dev/null
    exit 2
  fi
  git commit -q --no-edit || { log "merge of $b into personal could not be committed"; git merge --abort 2>/dev/null; exit 2; }
  log "merge of $b into personal: rerere resolved the conflicts"
done

# Build, test and install from a private checkout of `personal` (#27). Other
# sessions and editors build in this checkout too, and each regenerates or
# deletes the shared workspace and .build/DerivedData mid-build. A shared clone
# (not `git worktree add`, which would show up in Supacode's own sidebar)
# borrows this repo's objects; it is kept between syncs so builds stay warm.
# Outside ~/Documents: tests run an unsigned Debug app and CLI from here, and
# anything they touch under ~/Documents waits on a Documents-access prompt that
# nobody answers on a locked Mac (tests time out at 3 minutes; 2026-12-10).
build_dir="${FORK_SYNC_BUILD_DIR:-$HOME/Library/Caches/supacode-fork-sync/checkout}"
legacy_build_dir="$FORK_REPO/.build/fork-sync-checkout"
if [ -z "${FORK_SYNC_BUILD_DIR:-}" ] && [ -d "$legacy_build_dir/.git" ] && [ ! -e "$build_dir" ]; then
  mkdir -p "$(dirname "$build_dir")" && mv "$legacy_build_dir" "$build_dir"  # keeps the warm caches
fi
prepare_build_checkout() {
  if [ ! -d "$build_dir/.git" ]; then
    rm -rf "$build_dir"; mkdir -p "$(dirname "$build_dir")"
    git clone -q --shared --no-checkout "$FORK_REPO" "$build_dir" || return 1
  fi
  git -C "$build_dir" fetch -q --force --tags "$FORK_REPO" personal || return 1
  git -C "$build_dir" checkout -q --force --detach FETCH_HEAD || return 1
  git -C "$build_dir" clean -fdq || return 1  # ignored build caches stay
  # Git-ignored local signing (team, bundle id) for Supacode Remote builds.
  if [ -f "$FORK_REPO/Configurations/RemoteLocal.xcconfig" ]; then
    cp "$FORK_REPO/Configurations/RemoteLocal.xcconfig" "$build_dir/Configurations/" || return 1
  fi
  [ -f "$build_dir/.gitmodules" ] || return 0
  local path
  while IFS= read -r path; do
    git -C "$build_dir" submodule update -q --init --reference "$FORK_REPO/$path" -- "$path" 2>/dev/null \
      || git -C "$build_dir" submodule update -q --init -- "$path" || return 1
  done < <(git -C "$build_dir" config -f .gitmodules --get-regexp '\.path$' | awk '{print $2}')
  git -C "$build_dir" submodule update -q --init --recursive
}
log "preparing build checkout: $build_dir"
prepare_build_checkout > "$(logfile checkout)" 2>&1 || { log "build checkout failed; see $(logfile checkout)"; exit 3; }

# DerivedData lives outside ~/Documents for the same reason as the checkout:
# a test host launched from under it hangs on the Documents prompt ("test
# runner hung before establishing connection").
derived_data="${FORK_SYNC_DERIVED_DATA:-$HOME/Library/Caches/supacode-fork-sync/DerivedData}"
# land.sh adds the iOS steps here when a landing touches Supacode Remote.
# shellcheck disable=SC2086  # a list by design
for step in build-app lint test ${FORK_SYNC_EXTRA_STEPS:-}; do
  # A project generated for one step leaves `make test` hanging ("test runner
  # hung before establishing connection"); regenerate before each step.
  rm -f "$build_dir/.build/.tuist-generated-stamps/development"
  log "make $step"
  # Simulator builds sign themselves; the Mac app's manual signing breaks them.
  flags="${XCODEBUILD_FLAGS:-}"; case "$step" in *-ios*) flags="" ;; esac
  (cd "$build_dir" && XCODEBUILD_FLAGS="$flags" make "$step" DERIVED_DATA_PATH="$derived_data") > "$(logfile "$step")" 2>&1 \
    || { log "make $step failed; see $(logfile "$step")"; exit 3; }
done

if [ $install -eq 1 ]; then
  # Installs a Release build; the Debug build above is only for lint/test (#13).
  log "building Release and installing to /Applications"
  (cd "$build_dir" && bash .fork/install-release.sh) > "$(logfile install)" 2>&1 || { log "install failed; see $(logfile install)"; exit 3; }
fi
if [ $push -eq 1 ]; then
  # Each ref is forced only if origin still holds what preflight saw.
  if ! git push -q --atomic origin "${leases[@]}" "${branches[@]}" personal; then
    log "push rejected: a branch changed on origin during the sync; nothing was overwritten. Re-run to pick it up."
    exit 4
  fi
  git push -q origin "refs/tags/$backup" 2>/dev/null
  log "pushed branches, personal, $backup"
fi
git config fork.lastSynced "$target"
log "done: personal = $target + ${#branches[@]} fork branches"
