#!/bin/bash
# Build the checked-out tree as Release and install it to /Applications (#13).
# The test step keeps using `make build-app` (Debug); only the installed app is
# Release, so it runs optimized and carries no DEBUG-only menus or palette items.
# Release enforces the license (LicenseBuild.isEnforced): activate it once in
# Settings > License after the first Release install.
# Usage: bash .fork/install-release.sh [--no-install]   (run from the repo root)
# Honors XCODEBUILD_FLAGS (sync.sh sets it to sign with Apple Development).
# Stamps SupacodeReleaseDay like upstream's release CI does. Without it the
# license reads "Updates expired" and every new worktree spends a free creation.
set -euo pipefail
install=1
[ "${1:-}" = "--no-install" ] && install=0

log() { echo "[install-release] $*"; }
export DEVELOPER_DIR="$(./scripts/select-developer-dir.sh)"
workspace="$PWD/supacode.xcworkspace"
derived="$PWD/.build/DerivedData"

# Generate the workspace for Release; Makefile's archive target uses the same
# stamp. Clear the others so a stale Debug generation can't be reused.
rm -f .build/.tuist-generated-stamps/development .build/.tuist-generated-stamps/development-release
make "$PWD/.build/.tuist-generated-stamps/development-release"

# Release day = the UTC day upstream tagged the release this tree is based on,
# which is the day upstream's CI stamps into its own build of that version.
release_tag="$(git describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null || true)"
if [ -n "$release_tag" ]; then
  release_day="$(TZ=UTC git log -1 --date=format-local:%Y-%m-%d --format=%cd "$release_tag^{commit}")"
else
  release_day="$(date -u +%Y-%m-%d)"
fi
log "SupacodeReleaseDay=$release_day (${release_tag:-no release tag; using today})"

# shellcheck disable=SC2086  # XCODEBUILD_FLAGS is a flag list by design
eval xcodebuild -workspace "\"$workspace\"" -scheme supacode -configuration Release \
  -derivedDataPath "\"$derived\"" build -skipMacroValidation \
  SUPACODE_RELEASE_DAY="$release_day" ${XCODEBUILD_FLAGS:-}

settings="$(xcodebuild -workspace "$workspace" -scheme supacode -configuration Release \
  -derivedDataPath "$derived" -showBuildSettings -json 2>/dev/null)"
build_dir="$(echo "$settings" | jq -r '.[0].buildSettings.BUILT_PRODUCTS_DIR')"
product="$(echo "$settings" | jq -r '.[0].buildSettings.FULL_PRODUCT_NAME')"
app="$build_dir/$product"
[ -d "$app" ] || { log "app not found: $app"; exit 1; }

# Guards: a Release app with no debug dylib, inert telemetry, Sparkle off.
plist="$app/Contents/Info.plist"
pb() { /usr/libexec/PlistBuddy -c "Print :$1" "$plist" 2>/dev/null || true; }
fail=0
if find "$app" -name '*.debug.dylib' | grep -q .; then log "FAIL: debug dylib present"; fail=1; fi
for key in PostHogAPIKey SentryDSN; do
  [ -z "$(pb "$key")" ] || { log "FAIL: $key is set in $plist; telemetry must stay blank"; fail=1; }
done
[ "$(pb SUEnableAutomaticChecks)" = "false" ] || { log "FAIL: SUEnableAutomaticChecks is not false"; fail=1; }
[ "$(pb SupacodeReleaseDay)" = "$release_day" ] || { log "FAIL: SupacodeReleaseDay is '$(pb SupacodeReleaseDay)', expected $release_day"; fail=1; }
[ $fail -eq 0 ] || exit 1
log "Release build OK: $app"

if [ $install -eq 1 ]; then
  dst="/Applications/$product"
  rm -rf "$dst"
  ditto "$app" "$dst"
  log "installed $dst"
  # Fork: a launch by bundle id or URL scheme can pick any registered copy, and
  # a build product won once (2026-12-10): a second instance made the CLI and
  # Remote fail with "multiple Supacode instances". Keep only /Applications.
  lsr=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
  "$lsr" -dump 2>/dev/null | sed -nE 's/^path: +(.*\/supacode\.app) \(0x[0-9a-f]+\)$/\1/p' | sort -u \
    | grep -vx "$dst" | while IFS= read -r stray; do "$lsr" -u "$stray" 2>/dev/null || true; done || true
  "$lsr" -f "$dst" 2>/dev/null || true
  # A running Supacode keeps the replaced binary. macOS then fails its privacy
  # checks: Screen Recording captures come back black even with the toggle on.
  # Every install path (manual sync, --rebuild, agents) lands here, so warn here.
  if pgrep -xq supacode; then
    log "Supacode is running the old build; quit and reopen it"
    osascript -e 'display notification "Quit and reopen Supacode. Until then the running copy is stale and loses Screen Recording and other permissions." with title "Supacode fork" subtitle "New build installed"' >/dev/null 2>&1 || true
  fi
fi
