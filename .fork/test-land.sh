#!/bin/bash
# Exercises land.sh against throwaway repos, with stubs for gh and claude and a
# stub Makefile for the build. Usage: bash .fork/test-land.sh [case]
# With no case, all of them run side by side, each in its own folder.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
if [ $# -eq 0 ]; then
  out="$(mktemp -d -t fork-land-tests)"; trap 'rm -rf "$out"' EXIT
  cases="$(sed -nE 's/^case_([0-9]+)\(\).*/\1/p' "$0")"
  for c in $cases; do (bash "$0" "$c" >"$out/$c" 2>&1; echo $? >"$out/$c.code") & done; wait
  bad=0
  for c in $cases; do cat "$out/$c"; [ "$(cat "$out/$c.code")" = 0 ] || bad=$((bad + 1)); done
  [ $bad -eq 0 ] && echo "all passed" || echo "$bad case(s) failed"
  exit $((bad > 0))
fi
root="$(mktemp -d -t fork-land-test)"
trap 'rm -rf "$root"' EXIT
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid
export XCODEBUILD_FLAGS=unused  # skip sync.sh's signing probe
export LAND_QUIET=1 STUB="$root/stub" LAND_PATH_PREFIX="$root/bin" LAND_DIR="$root/land" LAND_OFF_FILE="$root/off"
export FORK_REPO="$root/a" FORK_SYNC_BUILD_DIR="$root/build" FORK_SYNC_DERIVED_DATA="$root/DerivedData" CLAUDE_BIN="$root/bin/claude"
failures=0

check() { if "${@:2}"; then echo "  ok   $1"; else echo "  FAIL $1"; failures=$((failures + 1)); fi; }
not() { ! "$@"; }
origin() { git -C "$root/origin.git" "$@"; }
in_origin() { origin show "$1:$2" 2>/dev/null | grep -qF "$3"; } # branch file text
said() { grep -qF -- "$1" "$root/land.log"; }
called() { grep -qF -- "$1" "$STUB/calls" 2>/dev/null; }

setup() {
  rm -rf "${root:?}"/*
  mkdir -p "$STUB" "$root/bin"
  local up="$root/upstream" a="$root/a"
  # The app "fails its tests" while any file holds the word BROKEN.
  git init -q -b main "$up"
  printf 'build-app lint build-ios test-ios test-ios-ui:\n\t@echo $@ >>"$(STUB)/steps"\ntest:\n\t@if grep -rl BROKEN --include=*.swift . ; then echo "error: BROKEN"; exit 1; fi\n' >"$up/Makefile"
  echo base >"$up/app.swift"
  git -C "$up" add . && git -C "$up" commit -qm base && git -C "$up" tag v1.0.0
  git init -q --bare -b main "$root/origin.git"
  git clone -q "$root/origin.git" "$a" 2>/dev/null
  git -C "$a" remote add upstream "$up" && git -C "$a" fetch -q upstream --tags && git -C "$a" config fork.lastSynced v1.0.0
  git -C "$a" checkout -q -b fork/tooling v1.0.0
  mkdir -p "$a/.fork" && cp "$here/sync.sh" "$here/land.sh" "$a/.fork/"
  printf 'fork/tooling\nfork/harness-fixes\n' >"$a/.fork/branches.txt"
  printf 'one\ntwo\nthree\n' >"$a/FORK.md"
  git -C "$a" add . && git -C "$a" commit -qm tooling
  git -C "$a" checkout -q -b fork/harness-fixes v1.0.0
  echo stack >"$a/stack.swift" && git -C "$a" add . && git -C "$a" commit -qm stack
  git -C "$a" checkout -q -b personal v1.0.0 && git -C "$a" merge -q --no-ff --no-edit fork/tooling && git -C "$a" merge -q --no-ff --no-edit fork/harness-fixes
  git -C "$a" push -q origin fork/tooling fork/harness-fixes personal 2>/dev/null
  git clone -q -b personal "$root/origin.git" "$root/harness" 2>/dev/null
  : >"$STUB/prs"
  cat >"$root/bin/gh" <<'GH'
#!/bin/bash
echo "$*" >>"$STUB/calls"
case "$1 $2" in
  "pr list") cat "$STUB/prs" ;;
  "api --paginate") n="${3%/comments}"; cat "$STUB/verdicts-${n##*/}" 2>/dev/null ;;
esac
exit 0
GH
  cat >"$root/bin/claude" <<'CL'
#!/bin/bash
cat >"$STUB/prompt"; echo "claude $*" >>"$STUB/calls"
[ ! -f "$STUB/claude-does" ] || . "$STUB/claude-does"
CL
  chmod +x "$root/bin/gh" "$root/bin/claude"
}

# pr <issue> <file> <text>: a harness PR numbered 100+issue, approved unless VERDICT says otherwise.
pr() {
  local h="$root/harness" n=$((100 + $1)) sha
  git -C "$h" checkout -q -B "harness/issue-$1" origin/personal
  mkdir -p "$h/$(dirname "$2")"; printf '%b\n' "$3" >>"$h/$2"
  if [ -n "${DOC:-}" ]; then sed -i '' "s/two/$DOC/" "$h/FORK.md"; fi
  git -C "$h" add -A && GIT_COMMITTER_DATE="${WHEN:-$(date +%s)} +0000" GIT_AUTHOR_EMAIL=harness@breynol01.local GIT_COMMITTER_EMAIL=harness@breynol01.local git -C "$h" commit -qm "fix: issue $1 (#$1)"
  git -C "$h" push -q -f origin "harness/issue-$1" 2>/dev/null
  sha="$(git -C "$h" rev-parse HEAD)"
  printf '%s\tharness/issue-%s\t%s\t%s\n' "$n" "$1" "$sha" "${LABELED:-false}" >>"$STUB/prs"
  [ "${VERDICT:-APPROVED}" = none ] || echo "$(($(date +%s) - ${AGE:-0})) ${VERDICT:-APPROVED}" >"$STUB/verdicts-$n"
}
land() { bash "$here/land.sh" "$@" >"$root/land.log" 2>&1; local code=$?; [ -z "${VERBOSE:-}" ] || sed 's/^/    | /' "$root/land.log"; return $code; }

case_1() {
echo "1. an approved PR lands, its docs go to fork/tooling, PR and issue close"
setup; DOC=documented pr 1 app.swift fixed
land --no-install; code=$?
check "exit 0" [ $code -eq 0 ]
check "fix on fork/harness-fixes" in_origin fork/harness-fixes app.swift fixed
check "fix in personal" in_origin personal app.swift fixed
check "docs on fork/tooling" in_origin fork/tooling FORK.md documented
check "no docs on fork/harness-fixes" not in_origin fork/harness-fixes FORK.md documented
check "PR closed" called "pr close 101"
check "issue closed" called "issue close 1 "
check "no iOS steps for a Mac-only fix" not grep -q ios "$STUB/steps"
check "lock released" [ ! -d "$root/a/.git/fork-sync.lock" ]
}

case_2() {
echo "2. what is held, and what waits"
setup
WHEN="$(($(date +%s) - 9999))" AGE=9000 VERDICT="CHANGES REQUESTED" pr 1 a.swift x
VERDICT="CHANGES REQUESTED" pr 2 b.swift x
VERDICT=none pr 3 c.swift x
AGE=99999 pr 4 d.swift x
pr 5 e.swift "$(yes 'x\n' | head -700 | tr -d '\n')"
pr 6 Project.swift x
pr 7 .fork/sync.sh x
pr 8 App.entitlements x
LABELED=true pr 9 g.swift x
land --no-install; code=$?
check "exit 0" [ $code -eq 0 ]
check "old rejection held" said "hold #101: its latest review asks for changes"
check "fresh rejection waits" said "wait #102: the harness may still"
check "unreviewed waits" said "wait #103: it has no review"
check "commit after the review waits" said "wait #104: its latest commit has no review"
check "too large held" said "hold #105: it changes"
check "Project.swift held" said "hold #106: it changes Project.swift"
check ".fork held" said "hold #107: it changes .fork/sync.sh"
check "entitlements held" said "hold #108: it changes App.entitlements"
check "labeled PR skipped" said "skip #109"
check "a hold is labeled and explained" called "pr edit 105 --repo breynol01/supacode --add-label landing-held"
check "a labeled PR gets no second comment" not called "pr comment 109"
check "nothing closed" not called "pr close"
}

case_3() {
echo "3. five at most, oldest first; a dry run changes nothing"
setup; for i in 1 2 3 4 5 6; do pr $i "f$i.swift" x; done
before="$(origin for-each-ref)"
land --dry-run; code=$?
check "exit 0" [ $code -eq 0 ]
check "picks the oldest five" said "would land 101 102 103 104 105"
check "sixth is left for later" said "later #106"
check "origin untouched" [ "$(origin for-each-ref)" = "$before" ]
check "no comment, label or close" not grep -qE '^(pr (comment|edit|close)|issue|label)' "$STUB/calls"
}

case_4() {
echo "4. a failure no repair fixes: only the bad PR is held, the good one lands"
setup; pr 1 good.swift fine; pr 2 bad.swift BROKEN
land --no-install; code=$?
check "exit 0" [ $code -eq 0 ]
check "good fix landed" in_origin personal good.swift fine
check "bad fix absent" not in_origin personal bad.swift BROKEN
check "bad PR held" said "hold #102: it fails the build or tests"
check "good PR closed, bad one not" sh -c "grep -q 'pr close 101' '$STUB/calls' && ! grep -q 'pr close 102' '$STUB/calls'"
}

case_5() {
echo "5. a lone failing PR leaves origin untouched"
setup; pr 1 bad.swift BROKEN
before="$(origin for-each-ref)"
land --no-install; code=$?
check "exit 3" [ $code -eq 3 ]
check "origin untouched" [ "$(origin for-each-ref)" = "$before" ]
check "PR held" said "hold #101"
}

case_6() {
echo "6. Claude's repair lands with the fix; a repair to protected files is dropped"
setup; pr 1 bad.swift BROKEN; echo "sed -i '' s/BROKEN/repaired/ bad.swift" >"$STUB/claude-does"
land --no-install; code=$?
check "exit 0" [ $code -eq 0 ]
check "repaired code landed" in_origin personal bad.swift repaired
setup; pr 1 bad.swift BROKEN; echo "sed -i '' s/BROKEN/repaired/ bad.swift; echo x >Makefile" >"$STUB/claude-does"
land --no-install; code=$?
check "exit 3" [ $code -eq 3 ]
check "nothing landed" not in_origin personal bad.swift repaired
}

case_7() {
echo "7. origin already failing holds nobody"
setup
git -C "$root/a" checkout -q fork/harness-fixes && echo BROKEN >"$root/a/old.swift" && git -C "$root/a" add . && git -C "$root/a" commit -qm broken
git -C "$root/a" push -q origin fork/harness-fixes 2>/dev/null; git -C "$root/a" checkout -q personal
pr 1 good.swift fine
land --no-install; code=$?
check "exit 3" [ $code -eq 3 ]
check "no PR held" not called "pr edit"
}

case_8() {
echo "8. a conflict Claude resolves lands; one it leaves is held"
conflict() {
  setup; pr 1 stack.swift "from the PR"
  git -C "$root/a" checkout -q fork/harness-fixes && echo "from the stack" >>"$root/a/stack.swift" && git -C "$root/a" commit -qam newer
  git -C "$root/a" push -q origin fork/harness-fixes 2>/dev/null; git -C "$root/a" checkout -q personal
}
conflict; echo "printf 'stack\nfrom the stack\nfrom the PR\n' >stack.swift" >"$STUB/claude-does"
land --no-install; code=$?
check "exit 0" [ $code -eq 0 ]
check "both sides landed" sh -c "git -C '$root/origin.git' show personal:stack.swift | grep -q 'from the stack' && git -C '$root/origin.git' show personal:stack.swift | grep -q 'from the PR'"
conflict; land --no-install; code=$?
check "unresolved: exit 3" [ $code -eq 3 ]
check "unresolved: held" said "hold #101: it conflicts"
}

case_9() {
echo "9. iOS code adds the iOS steps"
setup; pr 1 supacode-ios/x.swift fine
land --no-install
check "build-ios, test-ios and test-ios-ui ran" [ "$(grep -c ios "$STUB/steps")" -eq 3 ]
}

case_10() {
echo "10. the off switch and a running sync stop the landing"
setup; pr 1 good.swift fine; touch "$LAND_OFF_FILE"
land --no-install; code=$?
check "off: exit 0" [ $code -eq 0 ]
check "off: nothing asked of GitHub" [ ! -f "$STUB/calls" ]
rm "$LAND_OFF_FILE"; mkdir "$root/a/.git/fork-sync.lock"; echo $$ >"$root/a/.git/fork-sync.lock/pid"
land --no-install; code=$?
check "locked: exit 1" [ $code -eq 1 ]
check "locked: nothing landed" not in_origin personal good.swift fine
check "locked: the holder's lock stays" [ -d "$root/a/.git/fork-sync.lock" ]
}

case_11() {
echo "11. files a launchd job may not read: the clone's copies serve, a live lock stays"
setup; pr 1 good.swift fine
mkdir -p "$root/a/.git/hooks"; printf '#!/bin/sh\nexit 0\n' >"$root/a/.git/hooks/pre-push"; chmod 755 "$root/a/.git/hooks/pre-push"
land --dry-run
chmod 000 "$root/a/.git/hooks/pre-push"
land --no-install; code=$?
check "unreadable push check: exit 0" [ $code -eq 0 ]
check "unreadable push check: landed" in_origin personal good.swift fine
rm -rf "$LAND_DIR"; land --no-install; code=$?
check "no push check in the clone either: exit 1" [ $code -eq 1 ]
chmod 755 "$root/a/.git/hooks/pre-push"
mkdir "$root/a/.git/fork-sync.lock"; echo $$ >"$root/a/.git/fork-sync.lock/pid"; chmod 000 "$root/a/.git/fork-sync.lock/pid"
land --no-install; code=$?
check "unreadable lock: exit 1" [ $code -eq 1 ]
check "unreadable lock: it stays" [ -e "$root/a/.git/fork-sync.lock/pid" ]
}

"case_$1"
exit $((failures > 0))
