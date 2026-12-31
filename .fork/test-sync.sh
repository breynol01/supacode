#!/bin/bash
# Exercises sync.sh's origin handling against throwaway repos: an upstream with
# v* tags, a bare origin, the syncing clone (A) and a second session's clone (B).
# A stub Makefile replaces build/lint/test. Usage: bash .fork/test-sync.sh
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
sync="$here/sync.sh"
root="$(mktemp -d -t fork-sync-test)"
trap 'rm -rf "$root"' EXIT
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid
export XCODEBUILD_FLAGS=unused  # skip sync.sh's signing probe
failures=0

commit() { # repo file text
  echo "$3" >>"$1/$2" && git -C "$1" add "$2" && git -C "$1" commit -qm "$3"
}

setup() {
  rm -rf "$root"/*
  local up="$root/upstream" a="$root/a"
  git init -q -b main "$up"
  printf 'build-app lint install-dev-build:\n\t@true\ntest:\n\t@if [ -n "$$SYNC_TEST_HOOK" ]; then sh -c "$$SYNC_TEST_HOOK"; fi\n' >"$up/Makefile"
  git -C "$up" add Makefile && git -C "$up" commit -qm base && git -C "$up" tag v1.0.0
  git init -q --bare -b main "$root/origin.git"
  git clone -q "$root/origin.git" "$a" 2>/dev/null
  git -C "$a" remote add upstream "$up" && git -C "$a" fetch -q upstream --tags
  git -C "$a" checkout -q -b fork/tooling v1.0.0
  mkdir -p "$a/.fork" && printf 'fork/tooling\nfork/a\n' >"$a/.fork/branches.txt"
  git -C "$a" add .fork && git -C "$a" commit -qm "branch list"
  git -C "$a" checkout -q -b fork/a v1.0.0 && commit "$a" a.txt a1
  git -C "$a" checkout -q -b personal v1.0.0
  git -C "$a" merge -q --no-ff --no-edit fork/tooling fork/a
  git -C "$a" push -q origin fork/tooling fork/a personal 2>/dev/null
  git clone -q "$root/origin.git" "$root/b" 2>/dev/null
}

run_sync() { # args...; prints the log, returns sync's exit code
  FORK_REPO="$root/a" FORK_SYNC_BUILD_DIR="$root/a/.build/fork-sync-checkout" \
    FORK_SYNC_DERIVED_DATA="$root/DerivedData" bash "$sync" --no-install "$@" >"$root/sync.log" 2>&1
  local code=$?
  sed 's/^/    | /' "$root/sync.log"
  return $code
}

check() { # description command...
  if "${@:2}"; then echo "  ok   $1"; else echo "  FAIL $1"; failures=$((failures + 1)); fi
}
origin_has() { git -C "$root/origin.git" merge-base --is-ancestor "$1" "$2" 2>/dev/null; }
b_push() { # branch file text
  git -C "$root/b" fetch -q origin && git -C "$root/b" checkout -q -B "$1" "origin/$1" \
    && commit "$root/b" "$2" "$3" && git -C "$root/b" push -q origin "$1" 2>/dev/null
  git -C "$root/b" rev-parse HEAD
}

echo "1. a branch another session pushed is fast-forwarded, not reverted"
setup
pushed="$(b_push fork/a a.txt a2)"
run_sync --rebuild; code=$?
check "exit 0" [ "$code" -eq 0 ]
check "origin fork/a keeps the pushed commit" origin_has "$pushed" fork/a
check "personal includes it" origin_has "$pushed" personal

echo "2. a branch newly listed on origin's fork/tooling is merged"
setup
git -C "$root/b" checkout -q -b fork/b origin/fork/tooling~1 && commit "$root/b" b.txt b1
newb="$(git -C "$root/b" rev-parse HEAD)"
git -C "$root/b" push -q origin fork/b 2>/dev/null
git -C "$root/b" checkout -q -B fork/tooling origin/fork/tooling
echo fork/b >>"$root/b/.fork/branches.txt" && git -C "$root/b" commit -qam "list fork/b"
git -C "$root/b" push -q origin fork/tooling 2>/dev/null
run_sync --rebuild; code=$?
check "exit 0" [ "$code" -eq 0 ]
check "personal includes fork/b" origin_has "$newb" personal
check "origin fork/tooling still lists fork/b" sh -c "git -C '$root/origin.git' show fork/tooling:.fork/branches.txt | grep -qx fork/b"

echo "3. a push during the sync rejects the sync's push (exit 4) and survives"
setup
git -C "$root/b" checkout -q -B fork/a origin/fork/a
hook="echo a3 >> '$root/b/a.txt' && git -C '$root/b' commit -qam a3 && git -C '$root/b' push -q origin fork/a 2>/dev/null"
SYNC_TEST_HOOK="$hook" run_sync --rebuild; code=$?
check "exit 4" [ "$code" -eq 4 ]
check "origin fork/a keeps the concurrent commit" origin_has "$(git -C "$root/b" rev-parse HEAD)" fork/a
check "origin personal not updated either (atomic push)" sh -c "! git -C '$root/origin.git' merge-base --is-ancestor '$(git -C "$root/a" rev-parse personal 2>/dev/null)' personal"

echo "4. origin commits local lacks, plus local-only commits, stop the sync (exit 1)"
setup
pushed="$(b_push fork/a a.txt a4)"
git -C "$root/a" checkout -q fork/a && commit "$root/a" local.txt a5 && git -C "$root/a" checkout -q personal
run_sync --rebuild; code=$?
check "exit 1" [ "$code" -eq 1 ]
check "origin fork/a untouched" sh -c "[ \"\$(git -C '$root/origin.git' rev-parse fork/a)\" = '$pushed' ]"

echo "5. branches rebased by an earlier --no-push sync push cleanly"
setup
commit "$root/upstream" up.txt "upstream change" && git -C "$root/upstream" tag v1.1.0
run_sync --no-push; code=$?
check "--no-push sync exit 0" [ "$code" -eq 0 ]
run_sync --rebuild; code=$?
check "next sync exit 0" [ "$code" -eq 0 ]
check "origin personal is on v1.1.0" origin_has "$(git -C "$root/upstream" rev-parse v1.1.0)" personal

echo "6. build steps run in the private build checkout, untouched by the main checkout (#27)"
setup
hook="pwd -P > '$root/test-cwd' && rm -f '$root/a/Makefile'"
SYNC_TEST_HOOK="$hook" run_sync --rebuild; code=$?
check "exit 0" [ "$code" -eq 0 ]
check "make test ran in the build checkout" sh -c "[ \"\$(cat '$root/test-cwd')\" = \"\$(cd '$root/a/.build/fork-sync-checkout' && pwd -P)\" ]"
check "build checkout is not a registered worktree" sh -c "[ \$(git -C '$root/a' worktree list | wc -l) -eq 1 ]"
check "origin personal matches local personal" sh -c "[ \"\$(git -C '$root/origin.git' rev-parse personal)\" = \"\$(git -C '$root/a' rev-parse personal)\" ]"
git -C "$root/a" checkout -q -- Makefile
SYNC_TEST_HOOK="pwd -P > '$root/test-cwd2'" run_sync --rebuild; code=$?
check "a second sync reuses the build checkout" [ "$code" -eq 0 ]

echo "7. a live lock stops a second sync (exit 1); a stale one is taken over"
setup
lock="$root/a/.git/fork-sync.lock"
mkdir "$lock" && echo $$ >"$lock/pid"
before="$(git -C "$root/origin.git" rev-parse personal)"
run_sync --rebuild; code=$?
check "exit 1 while the lock holder is alive" [ "$code" -eq 1 ]
check "origin personal untouched" sh -c "[ \"\$(git -C '$root/origin.git' rev-parse personal)\" = '$before' ]"
check "live lock left in place" [ -d "$lock" ]
echo 999999 >"$lock/pid"
run_sync --rebuild; code=$?
check "stale lock: exit 0" [ "$code" -eq 0 ]
check "lock released after the sync" [ ! -d "$lock" ]

echo "8. a --rebuild leaves branches already on the target alone, even if another worktree holds one"
setup
git -C "$root/a" worktree add -q "$root/held" fork/a
before="$(git -C "$root/a" rev-parse fork/a)"
run_sync --rebuild; code=$?
check "exit 0" [ "$code" -eq 0 ]
check "fork/a not rewritten" sh -c "[ \"\$(git -C '$root/a' rev-parse fork/a)\" = '$before' ]"
check "main checkout back on personal" sh -c "[ \"\$(git -C '$root/a' symbolic-ref --short HEAD)\" = personal ]"

echo "9. a commit re-applied with a conflict fix (new patch id) doesn't block the re-run"
setup
commit "$root/upstream" up.txt "upstream change" && git -C "$root/upstream" tag v1.1.0
git -C "$root/a" fetch -q upstream --tags
git -C "$root/a" checkout -q fork/a && git -C "$root/a" rebase -q v1.1.0
echo resolved >>"$root/a/a.txt" && git -C "$root/a" commit -qa --amend --no-edit
git -C "$root/a" checkout -q personal
run_sync --rebuild; code=$?
check "exit 0" [ "$code" -eq 0 ]
check "origin fork/a holds the resolved commit" origin_has "$(git -C "$root/a" rev-parse fork/a)" fork/a

overlap_setup() { # fork/b and fork/c each add a line at the same spot of one file
  setup
  local a="$root/a"
  git -C "$a" checkout -q -b fork/b v1.0.0 && commit "$a" shared.txt "from b"
  git -C "$a" checkout -q -b fork/c v1.0.0 && commit "$a" shared.txt "from c"
  git -C "$a" checkout -q fork/tooling
  printf 'fork/b\nfork/c\n' >>"$a/.fork/branches.txt" && git -C "$a" commit -qam "list fork/b, fork/c"
  git -C "$a" push -q origin fork/tooling fork/b fork/c 2>/dev/null
  git -C "$a" checkout -q personal
}

echo "10. a personal merge that conflicts with no recorded resolution stops (exit 2), aborted"
overlap_setup
run_sync --rebuild; code=$?
check "exit 2" [ "$code" -eq 2 ]
check "conflicted file listed" grep -q "conflicted: shared.txt" "$root/sync.log"
check "no merge left in progress" sh -c "! git -C '$root/a' rev-parse -q --verify MERGE_HEAD >/dev/null"
check "working tree clean" sh -c "[ -z \"\$(git -C '$root/a' status --porcelain --untracked-files=no)\" ]"

echo "11. a personal merge that rerere fully resolves is committed and the sync continues (#50)"
overlap_setup
git -C "$root/a" config rerere.enabled true
git -C "$root/a" checkout -q -b scratch fork/b
git -C "$root/a" merge -q --no-edit fork/c >/dev/null 2>&1
printf 'from b\nfrom c\n' >"$root/a/shared.txt"
git -C "$root/a" commit -qam "resolve once" 2>/dev/null
git -C "$root/a" checkout -q personal && git -C "$root/a" branch -qD scratch
SYNC_TEST_HOOK="touch '$root/built'" run_sync --rebuild; code=$?
check "exit 0" [ "$code" -eq 0 ]
check "sync reached the build" [ -f "$root/built" ]
check "personal includes fork/b and fork/c" sh -c "git -C '$root/a' merge-base --is-ancestor fork/b personal && git -C '$root/a' merge-base --is-ancestor fork/c personal"
check "recorded resolution applied, no conflict markers" sh -c "[ \"\$(git -C '$root/a' show personal:shared.txt)\" = \"\$(printf 'from b\nfrom c')\" ]"
check "origin personal matches local personal" sh -c "[ \"\$(git -C '$root/origin.git' rev-parse personal)\" = \"\$(git -C '$root/a' rev-parse personal)\" ]"

echo "12. fork/harness-fixes follows the branch below it, and an upstream sync replays only its own fixes"
setup
git -C "$root/a" checkout -q -b fork/harness-fixes fork/a && commit "$root/a" fix.txt fix1
git -C "$root/a" checkout -q fork/tooling && echo fork/harness-fixes >>"$root/a/.fork/branches.txt" && git -C "$root/a" commit -qam "list fixes"
git -C "$root/a" push -q origin fork/tooling fork/harness-fixes 2>/dev/null
git -C "$root/a" checkout -q personal
pushed="$(b_push fork/a a.txt a2)"
run_sync --rebuild; code=$?
check "exit 0" [ "$code" -eq 0 ]
check "origin fork/harness-fixes contains the new parent commit" origin_has "$pushed" fork/harness-fixes
pushed="$(b_push fork/a a.txt a3)"
commit "$root/upstream" up.txt "upstream change" && git -C "$root/upstream" tag v1.1.0
run_sync; code=$?
check "upstream sync: exit 0" [ "$code" -eq 0 ]
check "still stacked" origin_has fork/a fork/harness-fixes
check "only its own fix sits above fork/a" sh -c "[ \"\$(git -C '$root/origin.git' log --format=%s fork/a..fork/harness-fixes)\" = fix1 ]"

echo
[ $failures -eq 0 ] && echo "all passed" || echo "$failures failed"
exit $((failures > 0))
