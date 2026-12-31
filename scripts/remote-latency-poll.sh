#!/usr/bin/env bash
# Fork (remote hardening): the display-off experiment for #106. Polls
# `supacode remote snapshot` on the Mac over SSH from another machine and logs
# one CSV row per poll, to see whether query latency climbs while the display
# is off (App Nap / occlusion throttling).
#
# `stale` is 1 when the Mac answered from its snapshot cache (the main actor
# did not pick the query up within 3 s): a stalled app still answers fast, so
# read it alongside latency_ms.
#
# Baseline run: lock the Mac, display off, Mac awake, 30+ min. To test the
# hypothesis without a code change, repeat with App Nap off for the app
# (`defaults write <bundle id> NSAppSleepDisabled -bool YES`, relaunch) and
# compare the two files.
set -uo pipefail

usage() {
  cat <<'USAGE'
Usage: scripts/remote-latency-poll.sh [--interval SECONDS] [--count N] [--out FILE] [--cli PATH] SSH_HOST

  --interval SECONDS  Time between polls. Defaults to 60.
  --count N           Stop after N polls. Defaults to 0 (until interrupted).
  --out FILE          CSV to append to. Defaults to remote-latency-<start time>.csv.
  --cli PATH          CLI path on the Mac. Defaults to the installed app's bundled CLI.
USAGE
}

interval=60
count=0
out=""
cli="/Applications/Supacode.app/Contents/Resources/bin/supacode"
host=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --interval) interval="${2:?}"; shift 2 ;;
    --count) count="${2:?}"; shift 2 ;;
    --out) out="${2:?}"; shift 2 ;;
    --cli) cli="${2:?}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    -*) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    *) host="$1"; shift ;;
  esac
done

if [[ -z "${host}" ]]; then
  usage >&2
  exit 2
fi

out="${out:-remote-latency-$(date -u +%Y%m%dT%H%M%SZ).csv}"
[[ -s "${out}" ]] || echo "timestamp,latency_ms,exit_status,stale" >"${out}"

# Portable milliseconds: BSD `date` has no %N.
now_ms() { perl -MTime::HiRes=time -e 'printf "%d\n", time * 1000'; }

polls=0
while :; do
  stamp="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  started="$(now_ms)"
  reply="$(ssh -o BatchMode=yes -o ConnectTimeout=10 "${host}" "'${cli}' remote snapshot --timeout 30" 2>/dev/null)"
  status=$?
  latency=$(($(now_ms) - started))
  stale=0
  [[ "${reply}" == *'"staleSince"'* ]] && stale=1
  echo "${stamp},${latency},${status},${stale}" | tee -a "${out}"
  polls=$((polls + 1))
  if [[ "${count}" -gt 0 && "${polls}" -ge "${count}" ]]; then break; fi
  sleep "${interval}"
done
