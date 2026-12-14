#!/usr/bin/env bash
# Fork (remote companion): build Supacode Remote for TestFlight, refuse to ship
# a build that would crash or lose push, then upload it.
#
# Checks, in order:
#   1. A Release simulator build survives `-supacode-self-test` (the SSH connect path).
#   2. The device archive kept swift-atomics' `Bool: AtomicValue` conformance. The
#      static linker drops them without -ObjC, and the app then crashes on its
#      first SSH connection (tuist/tuist#5794). Only the device link shows it.
#   3. The archive is signed with aps-environment, so push works.
# Then it exports with manual App Store signing and uploads.
#
# Needs, from the environment (nothing secret lives in this repo):
#   ASC_KEY_ID, ASC_ISSUER_ID   App Store Connect API key (App Manager or above)
#   ASC_KEY_PATH                its .p8 (default ~/.appstoreconnect/private_keys/AuthKey_$ASC_KEY_ID.p8)
#   SUPACODE_REMOTE_PROFILE     App Store provisioning profile name (default "Supacode Remote App Store")
#   SUPACODE_REMOTE_SHARE_PROFILE  the Share Extension's, for <bundle id>.share (default "Supacode Remote Share App Store")
# and Configurations/RemoteLocal.xcconfig for the team and bundle id.
#
#   SKIP_UPLOAD=1               stop after the checks (exports to the work folder instead)
#   SIMULATOR_ID=<udid>         simulator for the self-test (default: first available iPhone)
set -euo pipefail

cd "$(dirname "$0")/.."
work="${WORK_DIR:-$(mktemp -d -t supacode-testflight)}"
mkdir -p "$work"
mkdir -p "$work"
derived="$work/DerivedData"
archive="$work/SupacodeRemote.xcarchive"
config="Configurations/RemoteLocal.xcconfig"
profile="${SUPACODE_REMOTE_PROFILE:-Supacode Remote App Store}"
share_profile="${SUPACODE_REMOTE_SHARE_PROFILE:-Supacode Remote Share App Store}"

fail() { echo "✗ $*" >&2; exit 1; }
pass() { echo "✓ $*"; }

[ -f "$config" ] || fail "$config is missing; copy the .example next to it."
team=$(sed -n 's/^DEVELOPMENT_TEAM *= *//p' "$config" | tr -d '[:space:]')
bundle=$(sed -n 's/^SUPACODE_REMOTE_BUNDLE_ID *= *//p' "$config" | tr -d '[:space:]')
[ -n "$team" ] && [ -n "$bundle" ] || fail "$config needs DEVELOPMENT_TEAM and SUPACODE_REMOTE_BUNDLE_ID."
if [ -z "${SKIP_UPLOAD:-}" ]; then
  : "${ASC_KEY_ID:?set ASC_KEY_ID}" "${ASC_ISSUER_ID:?set ASC_ISSUER_ID}"
  key_path="${ASC_KEY_PATH:-$HOME/.appstoreconnect/private_keys/AuthKey_$ASC_KEY_ID.p8}"
  [ -f "$key_path" ] || fail "No API key at $key_path."
fi
echo "Work folder: $work"

xcb() {
  xcodebuild -workspace supacode.xcworkspace -scheme supacode-ios -derivedDataPath "$derived" \
    -skipMacroValidation -skipPackagePluginValidation "$@" >"$work/xcodebuild.log" 2>&1 \
    || { grep -E 'error:' "$work/xcodebuild.log" | sort -u | head -20 >&2; fail "xcodebuild $1 failed; log: $work/xcodebuild.log"; }
}

# 1. Release self-test on a simulator.
sim="${SIMULATOR_ID:-$(xcrun simctl list devices available -j \
  | python3 -c 'import json,sys; d=json.load(sys.stdin)["devices"]; print(next(x["udid"] for r in d for x in d[r] if x["name"].startswith("iPhone")))')}"
xcb build -configuration Release -destination "generic/platform=iOS Simulator" CODE_SIGNING_ALLOWED=NO
xcrun simctl boot "$sim" 2>/dev/null || true
xcrun simctl install "$sim" "$derived/Build/Products/Release-iphonesimulator/SupacodeRemote.app"
xcrun simctl launch --console-pty --terminate-running-process "$sim" "$bundle" -supacode-self-test >"$work/self-test.log" 2>&1 &
launcher=$!
for _ in $(seq 1 30); do kill -0 "$launcher" 2>/dev/null || break; sleep 1; done
kill "$launcher" 2>/dev/null || true
grep -q 'SUPACODE-SELF-TEST OK' "$work/self-test.log" || fail "Release self-test did not finish; see $work/self-test.log"
pass "Release build survives the SSH connect path on the simulator."

# 2. Archive and check the link.
xcb archive -configuration Release -destination "generic/platform=iOS" -archivePath "$archive" -allowProvisioningUpdates
# The shipped binary is stripped; the dSYM keeps the symbol table. NIO's
# ManagedAtomic<Bool> needs Bool's conformance; the crashing build lacked it.
dsym="$archive/dSYMs/SupacodeRemote.app.dSYM/Contents/Resources/DWARF/SupacodeRemote"
[ -f "$dsym" ] || fail "The archive has no dSYM at $dsym."
# awk reads all of nm's output; grep -q would exit early and trip pipefail.
nm "$dsym" | awk '$NF == "_$sSb7Atomics11AtomicValueAAMc" { found = 1 } END { exit !found }' \
  || fail "The archive dropped Bool's swift-atomics AtomicValue conformance; it would crash on connect. Is -ObjC still in OTHER_LDFLAGS?"
pass "Archive keeps the swift-atomics conformances NIO needs."

# 3. Push entitlement.
codesign -d --entitlements :- "$archive/Products/Applications/SupacodeRemote.app" 2>/dev/null \
  | grep -q aps-environment || fail "The archive has no aps-environment entitlement; push would be off. Point $config at SupacodeRemote.entitlements."
pass "Archive is signed with aps-environment."

# Export (and upload).
# Check-only runs export locally and leave the build number alone (bumping it
# asks App Store Connect, which needs the API key).
destination=$([ -n "${SKIP_UPLOAD:-}" ] && echo export || echo upload)
manage_build=$([ -n "${SKIP_UPLOAD:-}" ] && echo false || echo true)
cat >"$work/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>app-store-connect</string>
<key>destination</key><string>$destination</string>
<key>signingStyle</key><string>manual</string>
<key>signingCertificate</key><string>Apple Distribution</string>
<key>teamID</key><string>$team</string>
<key>provisioningProfiles</key><dict><key>$bundle</key><string>$profile</string><key>$bundle.share</key><string>$share_profile</string></dict>
<key>testFlightInternalTestingOnly</key><true/>
<key>manageAppVersionAndBuildNumber</key><$manage_build/>
<key>uploadSymbols</key><true/>
</dict></plist>
PLIST
auth=()
[ -z "${SKIP_UPLOAD:-}" ] && auth=(-authenticationKeyPath "$key_path" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
xcodebuild -exportArchive -archivePath "$archive" -exportPath "$work/export" \
  -exportOptionsPlist "$work/ExportOptions.plist" ${auth[@]+"${auth[@]}"} >"$work/export.log" 2>&1 \
  || { tail -20 "$work/export.log" >&2; fail "Export failed; log: $work/export.log"; }
if [ -n "${SKIP_UPLOAD:-}" ]; then
  pass "Exported to $work/export (upload skipped)."
else
  pass "Uploaded. TestFlight shows the build after Apple processes it (about 5 to 15 minutes)."
fi
