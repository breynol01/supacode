#!/bin/bash
# Build the checked-out tree as Release and install it to /Applications (#13).
# The test step keeps using `make build-app` (Debug); only the installed app is
# Release, so it runs optimized and carries no DEBUG-only menus or palette items.
# Release enforces the license (LicenseBuild.isEnforced): activate it once in
# Settings > License after the first Release install.
# Usage: bash .fork/install-release.sh [--no-install]   (run from the repo root)
# Honors XCODEBUILD_FLAGS (sync.sh sets it to sign with Apple Development).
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

# shellcheck disable=SC2086  # XCODEBUILD_FLAGS is a flag list by design
eval xcodebuild -workspace "\"$workspace\"" -scheme supacode -configuration Release \
  -derivedDataPath "\"$derived\"" build -skipMacroValidation ${XCODEBUILD_FLAGS:-}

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
[ $fail -eq 0 ] || exit 1
log "Release build OK: $app"

if [ $install -eq 1 ]; then
  dst="/Applications/$product"
  rm -rf "$dst"
  ditto "$app" "$dst"
  log "installed $dst"
fi
