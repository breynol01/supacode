# Sensible defaults
.ONESHELL:
SHELL := bash
.SHELLFLAGS := -e -u -c -o pipefail
.DELETE_ON_ERROR:
MAKEFLAGS += --warn-undefined-variables
MAKEFLAGS += --no-builtin-rules

# Derived values (DO NOT TOUCH).
CURRENT_MAKEFILE_PATH := $(abspath $(lastword $(MAKEFILE_LIST)))
CURRENT_MAKEFILE_DIR := $(patsubst %/,%,$(dir $(CURRENT_MAKEFILE_PATH)))
PROJECT_WORKSPACE := $(CURRENT_MAKEFILE_DIR)/supacode.xcworkspace
DERIVED_DATA_PATH := $(CURRENT_MAKEFILE_DIR)/.build/DerivedData
DEBUG_APP_BUNDLE := $(DERIVED_DATA_PATH)/Build/Products/Debug/supacode.app
APP_SCHEME := supacode
PROJECT_CONFIG_PATH := Configurations/Project.xcconfig
TUIST_GENERATION_STAMP_DIR := $(CURRENT_MAKEFILE_DIR)/.build/.tuist-generated-stamps
TUIST_INSTALL_STAMP := $(TUIST_GENERATION_STAMP_DIR)/.installed
TUIST_DEVELOPMENT_GENERATION_STAMP := $(TUIST_GENERATION_STAMP_DIR)/development
TUIST_SOURCE_GENERATION_STAMP := $(TUIST_GENERATION_STAMP_DIR)/none
TUIST_RELEASE_GENERATION_STAMP := $(TUIST_GENERATION_STAMP_DIR)/development-release
# Test targets use explicit source globs expanded at generation time, so a new
# test file must trigger a regen or it would silently run in no bundle.
TUIST_GENERATION_INPUTS := Project.swift Workspace.swift Tuist.swift Tuist/Package.swift $(wildcard Tuist/Package.resolved) $(PROJECT_CONFIG_PATH) mise.toml scripts/build-ghostty.sh scripts/build-zmx.sh $(wildcard supacodeTests/*.swift)
TUIST_GENERATE_CACHE_PROFILE ?= development
TUIST_CACHE_CONFIGURATION ?= Debug
VERSION ?=
BUILD ?=
TITLE ?=
BODY ?=
# Export so headline markdown reaches the script without a shell re-parse of quotes/backticks.
export VERSION BUILD TITLE BODY
XCODEBUILD_FLAGS ?=
SUPACODE_SKIP_PREFLIGHT ?=
# Parallel test execution (Swift Testing in-process + one process per test bundle).
# Escape hatch: make test TEST_PARALLEL=NO.
TEST_PARALLEL ?= YES
# The explicit workspace scheme carries every test bundle; the auto-generated
# app scheme only tests supacodeTests.
TEST_SCHEME := supacode-tests
# xcodebuild's streamed log reduces a parallel-bundle failure to "Test case ... failed"; the assertion
# text only lives in the result bundle, which `make test` dumps on failure.
TEST_RESULT_BUNDLE := build/supacode-tests.xcresult

# Export the selected Xcode per build recipe (no global xcode-select -s). Plain
# assignment so a missing Xcode aborts the recipe under -e.
SELECT_DEVELOPER_DIR = DEVELOPER_DIR="$$(./scripts/select-developer-dir.sh)"; export DEVELOPER_DIR

.DEFAULT_GOAL := help
.PHONY: doctor preflight build-ghostty-xcframework build-zmx generate-project generate-project-sources inspect-dependencies warm-cache build-app run-app install-dev-build archive export-archive format lint check test bump-version bump-and-release log-stream testflight install-ios-device test-ios-live-human test-ios-live-review test-ios-live-attach test-ios-widget test-ios-siri test-ios-live-voice

ifdef CI
TUIST_INSTALL_FLAGS := --force-resolved-versions
SUPACODE_SKIP_PREFLIGHT := 1
else
TUIST_INSTALL_FLAGS :=
endif

help:  # Display this help.
	@-+echo "Run make with one of the following targets:"
	@-+echo
	@-+grep -Eh "^[a-z-]+:.*#" "$(CURRENT_MAKEFILE_PATH)" | sed -E 's/^(.*:)(.*#+)(.*)/  \1 @@@ \3 /' | column -t -s "@@@"

generate-project: $(TUIST_GENERATION_STAMP_DIR)/$(TUIST_GENERATE_CACHE_PROFILE) # Resolve packages and generate Xcode workspace

generate-project-sources: $(TUIST_SOURCE_GENERATION_STAMP) # Resolve packages and generate a source-only Xcode workspace

$(TUIST_INSTALL_STAMP): $(TUIST_GENERATION_INPUTS) | preflight
	mkdir -p "$(TUIST_GENERATION_STAMP_DIR)"
	mise exec -- tuist install $(TUIST_INSTALL_FLAGS)
	touch "$@"

$(TUIST_GENERATION_STAMP_DIR)/%: $(TUIST_GENERATION_INPUTS) $(TUIST_INSTALL_STAMP)
	mkdir -p "$(TUIST_GENERATION_STAMP_DIR)"
	find "$(TUIST_GENERATION_STAMP_DIR)" -mindepth 1 -maxdepth 1 ! -name '.installed' -delete
	rm -rf supacode.xcodeproj supacode.xcworkspace
	rm -rf "$(DERIVED_DATA_PATH)"
	$(SELECT_DEVELOPER_DIR); mise exec -- tuist generate --no-open --cache-profile "$*"
	touch "$@"

# Consumes the warmed Release binary cache, so archive compiles only the app shell.
$(TUIST_RELEASE_GENERATION_STAMP): $(TUIST_GENERATION_INPUTS) $(TUIST_INSTALL_STAMP)
	mkdir -p "$(TUIST_GENERATION_STAMP_DIR)"
	find "$(TUIST_GENERATION_STAMP_DIR)" -mindepth 1 -maxdepth 1 ! -name '.installed' -delete
	rm -rf supacode.xcodeproj supacode.xcworkspace
	rm -rf "$(DERIVED_DATA_PATH)"
	$(SELECT_DEVELOPER_DIR); mise exec -- tuist generate --no-open --cache-profile development --configuration Release
	touch "$@"

doctor: # Diagnose build prerequisites and print the fix for each failure
	@./scripts/doctor.sh

# Order-only preflight on the install stamp, so every build flow fails fast with
# doctor's actionable message before tuist / xcodebuild / zig run. Never forces a
# rebuild. Skipped when SUPACODE_SKIP_PREFLIGHT is set (CI sets it above).
preflight:
	@[ -n "$(SUPACODE_SKIP_PREFLIGHT)" ] || ./scripts/doctor.sh --quiet

build-ghostty-xcframework: | preflight # Build ghostty framework
	./scripts/build-ghostty.sh

build-zmx: | preflight # Build bundled zmx binary from ThirdParty/zmx submodule
	./scripts/build-zmx.sh

inspect-dependencies: $(TUIST_INSTALL_STAMP) # Check for implicit Tuist dependencies
	mise exec -- tuist inspect dependencies --only implicit

warm-cache: $(TUIST_INSTALL_STAMP) # Warm the full Tuist cacheable graph
	mise exec -- tuist cache warm --configuration $(TUIST_CACHE_CONFIGURATION)

build-app: $(TUIST_DEVELOPMENT_GENERATION_STAMP) # Build the macOS app (Debug)
	$(SELECT_DEVELOPER_DIR); \
	bash -o pipefail -c 'xcodebuild -workspace "$(PROJECT_WORKSPACE)" -scheme "$(APP_SCHEME)" -configuration Debug -derivedDataPath "$(DERIVED_DATA_PATH)" build -skipMacroValidation $(XCODEBUILD_FLAGS) 2>&1 | { mise exec -- xcbeautify --disable-logging || cat; }' && \
	./scripts/check-isolated-deinits.sh "$(DEBUG_APP_BUNDLE)"/Contents/MacOS/* "$(DEBUG_APP_BUNDLE)"/Contents/Resources/bin/supacode

# Fork (remote companion): the Supacode Remote iOS app. Signing comes from
# Configurations/RemoteLocal.xcconfig (see the .example next to it). SwiftTerm
# ships a build plugin; Xcode asks once to trust it, the CLI skips the prompt.
IOS_SIMULATOR ?= iPhone 17
build-ios: $(TUIST_DEVELOPMENT_GENERATION_STAMP) # Build Supacode Remote for the iOS Simulator (Debug)
	$(SELECT_DEVELOPER_DIR); \
	bash -o pipefail -c 'xcodebuild -workspace "$(PROJECT_WORKSPACE)" -scheme supacode-ios -configuration Debug -destination "generic/platform=iOS Simulator" -derivedDataPath "$(DERIVED_DATA_PATH)" build -skipMacroValidation -skipPackagePluginValidation $(XCODEBUILD_FLAGS) 2>&1 | { mise exec -- xcbeautify --disable-logging || cat; }'

# Parallel testing clones the simulator and the runner hangs before connecting.
test-ios: $(TUIST_DEVELOPMENT_GENERATION_STAMP) # Run Supacode Remote's reducer tests on a simulator
	$(SELECT_DEVELOPER_DIR); \
	bash -o pipefail -c 'xcodebuild test -workspace "$(PROJECT_WORKSPACE)" -scheme supacode-ios -destination "$(IOS_UI_DESTINATION)" -derivedDataPath "$(DERIVED_DATA_PATH)" -skipMacroValidation -skipPackagePluginValidation -parallel-testing-enabled NO $(XCODEBUILD_FLAGS) 2>&1 | { mise exec -- xcbeautify --disable-logging || cat; }'

# Fork (remote companion): XCUITest. test-ios-ui drives the app against an
# in-memory fake Mac (no SSH, no side effects). test-ios-live is the end-to-end
# smoke test against this Mac over localhost SSH: it creates and archives a
# uitest-* worktree, so it runs only when asked. It needs the simulator whose
# key is in ~/.ssh/authorized_keys: pass IOS_SIMULATOR_ID=<udid>.
# IOS_SIMULATOR_ID also takes a cable-connected device's UDID.
IOS_UI_DESTINATION = $(if $(IOS_SIMULATOR_ID),id=$(IOS_SIMULATOR_ID),platform=iOS Simulator$(comma)name=$(IOS_SIMULATOR))
comma := ,
# Fork (remote companion): build Debug for a cabled iPhone/iPad and install
# and launch it in about two minutes; the everyday loop. TestFlight
# (make testflight) is only for shipping. Replaces a TestFlight install.
# Fork: a cabled device first, else one paired over the network (same Wi-Fi;
# the phone needs "Connect via network" ticked once in Xcode's Devices window).
IOS_DEVICE_ID ?= $(shell xcrun devicectl list devices 2>/dev/null | awk '/physical/ && (/connected/ || /available \(paired\)/) { for (i = 1; i <= NF; i++) if ($$i ~ /^[0-9A-F]{8}-[0-9A-F]{16}$$/) { id = $$i; break }; if (/connected/) { print id; done = 1; exit } else if (!wifi && /iPhone/) wifi = id } END { if (!done && wifi) print wifi }')
install-ios-device: $(TUIST_DEVELOPMENT_GENERATION_STAMP) # Build Supacode Remote (Debug) and install it on the iPhone (cable, else Wi-Fi)
	@test -n "$(IOS_DEVICE_ID)" || { echo "No iPhone found by cable or Wi-Fi; plug one in, join the same Wi-Fi, or pass IOS_DEVICE_ID=<udid>"; exit 1; }
	@$(SELECT_DEVELOPER_DIR); \
	bash -o pipefail -c 'xcodebuild -workspace "$(PROJECT_WORKSPACE)" -scheme supacode-ios -configuration Debug -destination "id=$(IOS_DEVICE_ID)" -derivedDataPath "$(DERIVED_DATA_PATH)" -allowProvisioningUpdates build -skipMacroValidation -skipPackagePluginValidation $(XCODEBUILD_FLAGS) 2>&1 | { mise exec -- xcbeautify --disable-logging || cat; }' && \
	app="$(DERIVED_DATA_PATH)/Build/Products/Debug-iphoneos/SupacodeRemote.app" && \
	xcrun devicectl device install app --device "$(IOS_DEVICE_ID)" "$$app" && \
	bundle=$$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$$app/Info.plist") && \
	{ xcrun devicectl device process launch --device "$(IOS_DEVICE_ID)" --terminate-existing "$$bundle" || echo "Installed; unlock the device and open Supacode Remote."; }

# Fork (remote companion): checks a Release build (self-test, swift-atomics
# link, push entitlement) and uploads it to TestFlight. See the script header
# for the App Store Connect key variables; SKIP_UPLOAD=1 runs the checks only.
testflight: $(TUIST_DEVELOPMENT_GENERATION_STAMP) # Check and upload Supacode Remote to TestFlight
	@$(SELECT_DEVELOPER_DIR); ./scripts/remote-testflight.sh

test-ios-ui: $(TUIST_DEVELOPMENT_GENERATION_STAMP) # Run Supacode Remote's UI tests against a fake Mac
	$(SELECT_DEVELOPER_DIR); \
	bash -o pipefail -c 'xcodebuild test -workspace "$(PROJECT_WORKSPACE)" -scheme supacode-ios-ui -destination "$(IOS_UI_DESTINATION)" -derivedDataPath "$(DERIVED_DATA_PATH)" -skipMacroValidation -skipPackagePluginValidation -parallel-testing-enabled NO -only-testing:supacodeIOSUITests/FakeMacUITests -only-testing:supacodeIOSUITests/FakeMacLegacyUITests -only-testing:supacodeIOSUITests/VoiceSessionUITests $(XCODEBUILD_FLAGS) 2>&1 | { mise exec -- xcbeautify --disable-logging || cat; }'

test-ios-live: $(TUIST_DEVELOPMENT_GENERATION_STAMP) # End-to-end UI smoke test against this Mac over SSH (creates/archives a worktree)
	$(SELECT_DEVELOPER_DIR); \
	marker=/tmp/sc-uitest-$$$$; rm -f $$marker; \
	TEST_RUNNER_SUPACODE_LIVE=1 TEST_RUNNER_SUPACODE_LIVE_REPO="$(SUPACODE_LIVE_REPO)" TEST_RUNNER_SUPACODE_LIVE_MARKER=$$marker bash -o pipefail -c 'xcodebuild test -workspace "$(PROJECT_WORKSPACE)" -scheme supacode-ios-ui -destination "$(IOS_UI_DESTINATION)" -derivedDataPath "$(DERIVED_DATA_PATH)" -allowProvisioningUpdates -skipMacroValidation -skipPackagePluginValidation -parallel-testing-enabled NO -only-testing:supacodeIOSUITests/LiveMacSmokeTests $(XCODEBUILD_FLAGS) 2>&1 | { mise exec -- xcbeautify --disable-logging || cat; }' || exit $$?; \
	test -e $$marker || { echo "Send a Line never reached the Mac ($$marker missing)"; exit 1; }; rm -f $$marker; echo "Send a Line reached the Mac"

# Fork (remote send): taps a throwaway "Your move" item in a live tab's /side
# panel and checks the Mac-side panel file says it's done. The agent creates
# the item first. Needs IOS_SIMULATOR_ID (the authorized simulator),
# LIVE_HUMAN=<item id>, LIVE_WORKTREE=<worktree>, LIVE_PANEL_FILE=<sidebar json>.
test-ios-live-human: $(TUIST_DEVELOPMENT_GENERATION_STAMP) # UI test: a Your move tap on the phone ticks the item on the Mac
	@test -n "$(LIVE_HUMAN)" -a -n "$(LIVE_WORKTREE)" || { echo "set LIVE_HUMAN=<id> LIVE_WORKTREE=<name>"; exit 1; }
	$(SELECT_DEVELOPER_DIR); \
	TEST_RUNNER_SUPACODE_LIVE=1 TEST_RUNNER_SUPACODE_LIVE_HUMAN="$(LIVE_HUMAN)" TEST_RUNNER_SUPACODE_LIVE_WORKTREE="$(LIVE_WORKTREE)" TEST_RUNNER_SUPACODE_LIVE_PANEL_FILE="$(LIVE_PANEL_FILE)" bash -o pipefail -c 'xcodebuild test -workspace "$(PROJECT_WORKSPACE)" -scheme supacode-ios-ui -destination "$(IOS_UI_DESTINATION)" -derivedDataPath "$(DERIVED_DATA_PATH)" -allowProvisioningUpdates -skipMacroValidation -skipPackagePluginValidation -parallel-testing-enabled NO -only-testing:supacodeIOSUITests/LiveMacSmokeTests/testYourMoveTapTicksTheItemOnTheMac $(XCODEBUILD_FLAGS) 2>&1 | { mise exec -- xcbeautify --disable-logging || cat; }'

# Fork: a tall plan keeps Respond on screen and answers the Mac. The agent
# makes a scratch tab sit on a 60-line plan first. Needs IOS_SIMULATOR_ID,
# LIVE_PLAN_TAB=<tab title>, LIVE_WORKTREE=<worktree row>.
test-ios-live-plan: $(TUIST_DEVELOPMENT_GENERATION_STAMP) # UI test: a tall plan keeps Respond on screen
	@test -n "$(LIVE_PLAN_TAB)" -a -n "$(LIVE_WORKTREE)" || { echo "set LIVE_PLAN_TAB=<title> LIVE_WORKTREE=<name>"; exit 1; }
	$(SELECT_DEVELOPER_DIR); \
	TEST_RUNNER_SUPACODE_LIVE=1 TEST_RUNNER_SUPACODE_LIVE_PLAN_TAB="$(LIVE_PLAN_TAB)" TEST_RUNNER_SUPACODE_LIVE_WORKTREE="$(LIVE_WORKTREE)" bash -o pipefail -c 'xcodebuild test -workspace "$(PROJECT_WORKSPACE)" -scheme supacode-ios-ui -destination "$(IOS_UI_DESTINATION)" -derivedDataPath "$(DERIVED_DATA_PATH)" -allowProvisioningUpdates -skipMacroValidation -skipPackagePluginValidation -parallel-testing-enabled NO -only-testing:supacodeIOSUITests/LiveMacSmokeTests/testATallPlanKeepsRespondOnScreenAndAnswers $(XCODEBUILD_FLAGS) 2>&1 | { mise exec -- xcbeautify --disable-logging || cat; }'

# Fork: a tall "Review your answers" page in a scratch tab shows Submit and
# submits. The agent opens the tab and answers its questions first. Needs
# IOS_SIMULATOR_ID, LIVE_REVIEW_TAB=<tab title>, LIVE_WORKTREE=<worktree row>.
test-ios-live-review: $(TUIST_DEVELOPMENT_GENERATION_STAMP) # UI test: a tall review page can be submitted from the phone
	@test -n "$(LIVE_REVIEW_TAB)" -a -n "$(LIVE_WORKTREE)" || { echo "set LIVE_REVIEW_TAB=<title> LIVE_WORKTREE=<name>"; exit 1; }
	$(SELECT_DEVELOPER_DIR); \
	TEST_RUNNER_SUPACODE_LIVE=1 TEST_RUNNER_SUPACODE_LIVE_REVIEW_TAB="$(LIVE_REVIEW_TAB)" TEST_RUNNER_SUPACODE_LIVE_WORKTREE="$(LIVE_WORKTREE)" bash -o pipefail -c 'xcodebuild test -workspace "$(PROJECT_WORKSPACE)" -scheme supacode-ios-ui -destination "$(IOS_UI_DESTINATION)" -derivedDataPath "$(DERIVED_DATA_PATH)" -allowProvisioningUpdates -skipMacroValidation -skipPackagePluginValidation -parallel-testing-enabled NO -only-testing:supacodeIOSUITests/LiveMacSmokeTests/testTallReviewPageCanBeSubmitted $(XCODEBUILD_FLAGS) 2>&1 | { mise exec -- xcbeautify --disable-logging || cat; }'

# UI test against this Mac: a choice tapped after "Type something else" answers
# the question. Needs IOS_SIMULATOR_ID, LIVE_QUESTION_TAB=<tab title> (a scratch
# Claude tab on a Color/Size two-question prompt), LIVE_WORKTREE=<worktree row>.
test-ios-live-question: $(TUIST_DEVELOPMENT_GENERATION_STAMP) # UI test: a choice after Type something else answers the question
	@test -n "$(LIVE_QUESTION_TAB)" -a -n "$(LIVE_WORKTREE)" || { echo "set LIVE_QUESTION_TAB=<title> LIVE_WORKTREE=<name>"; exit 1; }
	$(SELECT_DEVELOPER_DIR); \
	TEST_RUNNER_SUPACODE_LIVE=1 TEST_RUNNER_SUPACODE_LIVE_QUESTION_TAB="$(LIVE_QUESTION_TAB)" TEST_RUNNER_SUPACODE_LIVE_WORKTREE="$(LIVE_WORKTREE)" bash -o pipefail -c 'xcodebuild test -workspace "$(PROJECT_WORKSPACE)" -scheme supacode-ios-ui -destination "$(IOS_UI_DESTINATION)" -derivedDataPath "$(DERIVED_DATA_PATH)" -allowProvisioningUpdates -skipMacroValidation -skipPackagePluginValidation -parallel-testing-enabled NO -only-testing:supacodeIOSUITests/LiveMacSmokeTests/testAChoiceAfterTypeSomethingElseAnswersTheQuestion $(XCODEBUILD_FLAGS) 2>&1 | { mise exec -- xcbeautify --disable-logging || cat; }'

# Fork (remote upload): an image pasted into a scratch Claude tab uploads to
# the tab's inbox on this Mac and goes out as a path under the prompt. The
# agent opens the tab and starts Claude first. Needs IOS_SIMULATOR_ID,
# LIVE_ATTACH_TAB=<tab title>, LIVE_WORKTREE=<worktree row>.
test-ios-live-attach: $(TUIST_DEVELOPMENT_GENERATION_STAMP) # UI test: an attached image reaches the Mac as a readable path
	@test -n "$(LIVE_ATTACH_TAB)" -a -n "$(LIVE_WORKTREE)" || { echo "set LIVE_ATTACH_TAB=<title> LIVE_WORKTREE=<name>"; exit 1; }
	$(SELECT_DEVELOPER_DIR); \
	TEST_RUNNER_SUPACODE_LIVE=1 TEST_RUNNER_SUPACODE_LIVE_ATTACH_TAB="$(LIVE_ATTACH_TAB)" TEST_RUNNER_SUPACODE_LIVE_INBOX="$(HOME)/.supacode/remote-inbox" TEST_RUNNER_SUPACODE_LIVE_WORKTREE="$(LIVE_WORKTREE)" bash -o pipefail -c 'xcodebuild test -workspace "$(PROJECT_WORKSPACE)" -scheme supacode-ios-ui -destination "$(IOS_UI_DESTINATION)" -derivedDataPath "$(DERIVED_DATA_PATH)" -allowProvisioningUpdates -skipMacroValidation -skipPackagePluginValidation -parallel-testing-enabled NO -only-testing:supacodeIOSUITests/LiveMacSmokeTests/testAttachedImageReachesTheMacAsAReadablePath $(XCODEBUILD_FLAGS) 2>&1 | { mise exec -- xcbeautify --disable-logging || cat; }'

# Fork (remote voice): LIVE_SPEECH must name a project. Leaves the worktree it makes.
test-ios-live-voice: export LIVE_SPEECH := $(LIVE_SPEECH)
test-ios-live-voice: $(TUIST_DEVELOPMENT_GENERATION_STAMP) # Start a real Claude session on this Mac from scripted words
	@test -n "$(LIVE_SPEECH)" || { echo "Pass LIVE_SPEECH='In the <project> project, …'"; exit 1; }
	$(SELECT_DEVELOPER_DIR); \
	TEST_RUNNER_SUPACODE_LIVE=1 TEST_RUNNER_SUPACODE_LIVE_SPEECH64="$$(printf %s "$$LIVE_SPEECH" | base64)" bash -o pipefail -c 'xcodebuild test -workspace "$(PROJECT_WORKSPACE)" -scheme supacode-ios-ui -destination "$(IOS_UI_DESTINATION)" -derivedDataPath "$(DERIVED_DATA_PATH)" -skipMacroValidation -skipPackagePluginValidation -parallel-testing-enabled NO -only-testing:supacodeIOSUITests/LiveVoiceSessionTests $(XCODEBUILD_FLAGS) 2>&1 | { mise exec -- xcbeautify --disable-logging || cat; }'

# Fork (remote voice): scripted Siri requests on a real, unlocked iPhone (iOS
# 27.3+). The app rehearses with made-up projects, so no session starts.
test-ios-siri: $(TUIST_DEVELOPMENT_GENERATION_STAMP) # Speak scripted requests to Siri on the iPhone and report what it did
	@test -n "$(IOS_DEVICE_ID)" || { echo "No iPhone found; pass IOS_DEVICE_ID=<udid>"; exit 1; }
	$(SELECT_DEVELOPER_DIR); \
	TEST_RUNNER_SUPACODE_SIRI=1 TEST_RUNNER_SUPACODE_SIRI_ONLY="$(SIRI_ONLY)" TEST_RUNNER_SUPACODE_SIRI_REPEAT="$(or $(SIRI_REPEAT),1)" bash -o pipefail -c 'xcodebuild test -workspace "$(PROJECT_WORKSPACE)" -scheme supacode-ios-ui -destination "id=$(IOS_DEVICE_ID)" -derivedDataPath "$(DERIVED_DATA_PATH)" -allowProvisioningUpdates -skipMacroValidation -skipPackagePluginValidation -parallel-testing-enabled NO -only-testing:supacodeIOSUITests/SiriDeviceTests $(XCODEBUILD_FLAGS) 2>&1'

# Notification tap routing without APNs: local pushes via simctl while the
# fake-Mac UI test waits for the banner. Needs IOS_SIMULATOR_ID.
IOS_BUNDLE_ID ?= com.example.supacode-remote
test-ios-push: $(TUIST_DEVELOPMENT_GENERATION_STAMP) # UI test: tapping a (local) push opens that tab's terminal
	@test -n "$(IOS_SIMULATOR_ID)" || { echo "set IOS_SIMULATOR_ID=<udid>"; exit 1; }
	$(SELECT_DEVELOPER_DIR); \
	( for i in $$(seq 1 40); do sleep 5; xcrun simctl push "$(IOS_SIMULATOR_ID)" "$(IOS_BUNDLE_ID)" supacode-iosUITests/Fixtures/awaiting-input.apns >/dev/null 2>&1; done ) & pusher=$$!; \
	TEST_RUNNER_SUPACODE_PUSH=1 bash -o pipefail -c 'xcodebuild test -workspace "$(PROJECT_WORKSPACE)" -scheme supacode-ios-ui -destination "$(IOS_UI_DESTINATION)" -derivedDataPath "$(DERIVED_DATA_PATH)" -skipMacroValidation -skipPackagePluginValidation -parallel-testing-enabled NO -only-testing:supacodeIOSUITests/PushRoutingUITests $(XCODEBUILD_FLAGS) 2>&1 | { mise exec -- xcbeautify --disable-logging || cat; }'; status=$$?; \
	kill $$pusher 2>/dev/null; exit $$status

# Fork (remote widget): adds the widget to a simulator's Home Screen and taps a
# row. WIDGET_SHOTS=<folder> also saves a picture of every size.
WIDGET_SHOTS ?=
WIDGET_SIZES ?= 3
test-ios-widget: $(TUIST_DEVELOPMENT_GENERATION_STAMP) # UI test: a Home Screen widget row opens its tab
	$(SELECT_DEVELOPER_DIR); \
	TEST_RUNNER_SUPACODE_WIDGET=1 TEST_RUNNER_SUPACODE_WIDGET_SIZES="$(WIDGET_SIZES)" TEST_RUNNER_SUPACODE_WIDGET_SHOTS="$(WIDGET_SHOTS)" bash -o pipefail -c 'xcodebuild test -workspace "$(PROJECT_WORKSPACE)" -scheme supacode-ios-ui -destination "$(IOS_UI_DESTINATION)" -derivedDataPath "$(DERIVED_DATA_PATH)" -skipMacroValidation -skipPackagePluginValidation -parallel-testing-enabled NO -only-testing:supacodeIOSUITests/WidgetUITests $(XCODEBUILD_FLAGS) 2>&1 | { mise exec -- xcbeautify --disable-logging || cat; }'

run-app: build-app # Build then launch (Debug) with log streaming
	@$(SELECT_DEVELOPER_DIR); \
	settings="$$(xcodebuild -workspace "$(PROJECT_WORKSPACE)" -scheme "$(APP_SCHEME)" -configuration Debug -derivedDataPath "$(DERIVED_DATA_PATH)" -showBuildSettings -json 2>/dev/null)"; \
	build_dir="$$(echo "$$settings" | jq -r '.[0].buildSettings.BUILT_PRODUCTS_DIR')"; \
	product="$$(echo "$$settings" | jq -r '.[0].buildSettings.FULL_PRODUCT_NAME')"; \
	exec_name="$$(echo "$$settings" | jq -r '.[0].buildSettings.EXECUTABLE_NAME')"; \
	"$$build_dir/$$product/Contents/MacOS/$$exec_name"

install-dev-build: build-app # install dev build to /Applications
	@$(SELECT_DEVELOPER_DIR); \
	settings="$$(xcodebuild -workspace "$(PROJECT_WORKSPACE)" -scheme "$(APP_SCHEME)" -configuration Debug -derivedDataPath "$(DERIVED_DATA_PATH)" -showBuildSettings -json 2>/dev/null)"; \
	build_dir="$$(echo "$$settings" | jq -r '.[0].buildSettings.BUILT_PRODUCTS_DIR')"; \
	product="$$(echo "$$settings" | jq -r '.[0].buildSettings.FULL_PRODUCT_NAME')"; \
	src="$$build_dir/$$product"; \
	dst="/Applications/$$product"; \
	if [ ! -d "$$src" ]; then \
		echo "app not found: $$src"; \
		exit 1; \
	fi; \
	echo "copying $$src -> $$dst"; \
	rm -rf "$$dst"; \
	ditto "$$src" "$$dst"; \
	echo "installed $$dst"

archive: $(TUIST_RELEASE_GENERATION_STAMP) # Archive Release build for distribution
	mkdir -p build
	$(SELECT_DEVELOPER_DIR); \
	bash -o pipefail -c 'xcodebuild -workspace "$(PROJECT_WORKSPACE)" -scheme "$(APP_SCHEME)" -configuration Release -destination "generic/platform=macOS" -derivedDataPath "$(DERIVED_DATA_PATH)" -archivePath build/supacode.xcarchive archive CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="$$APPLE_TEAM_ID" CODE_SIGN_IDENTITY="$$DEVELOPER_ID_IDENTITY_SHA" OTHER_CODE_SIGN_FLAGS="--timestamp" -skipMacroValidation $(XCODEBUILD_FLAGS) 2>&1 | { mise exec -- xcbeautify --quiet --disable-logging || cat; }'

export-archive: # Export xarchive
	$(SELECT_DEVELOPER_DIR); \
	bash -o pipefail -c 'xcodebuild -exportArchive -archivePath build/supacode.xcarchive -exportPath build/export -exportOptionsPlist build/ExportOptions.plist 2>&1 | { mise exec -- xcbeautify --quiet --disable-logging || cat; }'

test: $(TUIST_DEVELOPMENT_GENERATION_STAMP) # Run all tests
	@$(SELECT_DEVELOPER_DIR); \
	rm -rf "$(TEST_RESULT_BUNDLE)"; \
	status=0; \
	if [ -t 1 ]; then \
		bash -o pipefail -c 'xcodebuild test -workspace "$(PROJECT_WORKSPACE)" -scheme "$(TEST_SCHEME)" -destination "platform=macOS" -derivedDataPath "$(DERIVED_DATA_PATH)" -resultBundlePath "$(TEST_RESULT_BUNDLE)" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" -skipMacroValidation -parallel-testing-enabled $(TEST_PARALLEL) 2>&1 | { mise exec -- xcbeautify --disable-logging || cat; }' || status=$$?; \
	else \
		xcodebuild test -workspace "$(PROJECT_WORKSPACE)" -scheme "$(TEST_SCHEME)" -destination "platform=macOS" -derivedDataPath "$(DERIVED_DATA_PATH)" -resultBundlePath "$(TEST_RESULT_BUNDLE)" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" -skipMacroValidation -parallel-testing-enabled $(TEST_PARALLEL) || status=$$?; \
	fi; \
	[ $$status -eq 0 ] || ./scripts/print-test-failures.sh "$(TEST_RESULT_BUNDLE)" || true; \
	[ $$status -ne 0 ] || ./scripts/check-isolated-deinits.sh "$(DEBUG_APP_BUNDLE)"/Contents/PlugIns/*.xctest/Contents/MacOS/* || status=1; \
	exit $$status

format: # Format code with swift-format (mise-pinned for reproducibility).
	mise exec -- swift-format --parallel --in-place --recursive --configuration ./.swift-format.json supacode supacode-cli supacodeTests SupacodeSettingsShared SupacodeSettingsFeature

lint: # Lint code with swiftlint
	mise exec -- swiftlint lint --quiet --config .swiftlint.yml

check: format lint # Format and lint

log-stream: # Stream logs from the app via log stream
	log stream --predicate 'subsystem == "app.supabit.supacode"' --style compact --color always

bump-version: # Bump app version (usage: make bump-version VERSION=x.y.z [BUILD=123] [TITLE=… BODY=…])
	@./scripts/bump-version.sh

# main.yml detects the tag at HEAD and cuts the release, prepending its headline.
bump-and-release: bump-version # Bump version and push tags to trigger the release (usage: make bump-and-release VERSION=x.y.z [TITLE=… BODY=…])
	git push --follow-tags
