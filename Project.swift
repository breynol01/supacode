import ProjectDescription

let ghosttyXCFrameworkPath: Path = ".build/ghostty/GhosttyKit.xcframework"
let ghosttyResourcesPath: Path = ".build/ghostty/share/ghostty"
let ghosttyTerminfoPath: Path = ".build/ghostty/share/terminfo"
let ghosttyBuildScriptPath: Path = "scripts/build-ghostty.sh"
let verifyGitWtScriptPath: Path = "scripts/verify-git-wt.sh"
let zmxBuildScriptPath: Path = "scripts/build-zmx.sh"
let zmxBinaryPath: Path = ".build/zmx/bin/zmx"
let embedGhosttyResourcesScriptPath: Path = "scripts/embed-ghostty-resources.sh"
let embedRuntimeAssetsScriptPath: Path = "scripts/embed-runtime-assets.sh"

func shellScript(_ path: Path) -> String {
  "\"${SRCROOT}/\(path.pathString)\""
}

let ghosttyFingerprintInputScript = """
"./\(ghosttyBuildScriptPath.pathString)" --print-fingerprint
"""

let appResources: ResourceFileElements = [
  "supacode/AppIcon.icon",
  "supacode/Assets.xcassets",
  "supacode/notification.wav",
]

let appBuildableFolders: [BuildableFolder] = [
  "supacode/App",
  "supacode/Clients",
  "supacode/Commands",
  "supacode/Domain",
  "supacode/Features",
  "supacode/Infrastructure",
  "supacode/Support",
]

let appDependencies: [TargetDependency] = [
  .target(name: "SupacodeRemoteKit"),
  .target(name: "SupacodeUI"),  // Fork (shared sidebar)
  .target(name: "SupacodeFeatures"),  // Fork (shared Claude panel)
  .target(name: "SupacodeSettingsShared"),
  .target(name: "SupacodeSettingsFeature"),
  .target(name: "GhosttyKit"),
  .target(name: "supacode-cli"),
  .external(name: "ComposableArchitecture"),
  .external(name: "CustomDump"),
  .external(name: "Dependencies"),
  .external(name: "IdentifiedCollections"),
  .external(name: "Kingfisher"),
  .external(name: "OrderedCollections"),
  .external(name: "PostHog"),
  .external(name: "Sentry"),
  .external(name: "Sharing"),
  .external(name: "Sparkle"),
]

let testDependencies: [TargetDependency] = [
  .target(name: "GhosttyKit"),
  .target(name: "SupacodeRemoteKit"),
  .target(name: "SupacodeUI"),  // Fork (shared sidebar)
  .target(name: "SupacodeFeatures"),  // Fork (shared Claude panel)
  .target(name: "SupacodeWatchKit"),  // Fork (watch app): its reducer is tested here too
  .target(name: "SupacodeSettingsShared"),
  .target(name: "SupacodeSettingsFeature"),
  .target(name: "supacode"),
  .external(name: "Clocks"),
  .external(name: "ComposableArchitecture"),
  .external(name: "ConcurrencyExtras"),
  .external(name: "CustomDump"),
  .external(name: "Dependencies"),
  .external(name: "DependenciesTestSupport"),
  .external(name: "IdentifiedCollections"),
  .external(name: "OrderedCollections"),
  .external(name: "PostHog"),
  .external(name: "Sharing"),
]

// Tests are split into three host-app bundles so xcodebuild can run them in
// separate processes: most tests are MainActor-bound, so one bundle caps the
// whole suite at a single main thread.
let sharedTestSupportSources: [Path] = [
  "supacodeTests/AgentPresence+TestHelpers.swift",
  "supacodeTests/BrandedIDTestSupport.swift",
  "supacodeTests/LoginShellTestSupport.swift",
  "supacodeTests/ProcessTestSupport.swift",
  "supacodeTests/RemoteRepoTestSupport.swift",
  "supacodeTests/RepositoriesSidebarTestHelpers.swift",
  "supacodeTests/RepositoryLocalSettingsTestStorage.swift",
  "supacodeTests/RepositoriesStateTestHelpers.swift",
  "supacodeTests/SettingsTestStorage.swift",
  "supacodeTests/ShellInvocationTestSupport.swift",
  "supacodeTests/SidebarConsistency.swift",
  "supacodeTests/TabContentTestSupport.swift",
  "supacodeTests/WorktreeTestSupport.swift",
  "supacodeTests/WritableKeyPath+Sendable.swift",
]

// Real git / shell subprocess suites.
let gitTestSources: [Path] = [
  "supacodeTests/AgentHook*.swift",
  "supacodeTests/BrowserCommandCLITests.swift",
  "supacodeTests/Git*.swift",
  "supacodeTests/RemoteSSHCommandTests.swift",
  "supacodeTests/RemoteCommandCLITests.swift",
  "supacodeTests/ShellClient*.swift",
  "supacodeTests/SocketLivenessCLITests.swift",
  "supacodeTests/WorktreeEnvironmentTests.swift",
  "supacodeTests/WorktreeStatusCLITests.swift",
]

// AppFeature and RepositoriesFeature suites, the two biggest TestStore
// families; without their own bundle the main bundle is the wall-clock pole.
let featureTestSources: [Path] = [
  "supacodeTests/AppFeature*.swift",
  "supacodeTests/RepositoriesFeature*.swift",
]

// Ghostty runtime, terminal manager, and zmx suites.
let terminalTestSources: [Path] = [
  "supacodeTests/Ghostty*.swift",
  "supacodeTests/LayoutFeature*.swift",
  "supacodeTests/Layouts*.swift",
  "supacodeTests/SplitTree*.swift",
  "supacodeTests/WorktreeTerminalManager*.swift",
  "supacodeTests/Zmx*.swift",
]

func testBundle(name: String, sources: [SourceFileGlob]) -> Target {
  .target(
    name: name,
    destinations: .macOS,
    product: .unitTests,
    bundleId: "app.supabit.\(name)",
    deploymentTargets: .macOS("26.1"),
    infoPlist: .default,
    sources: SourceFilesList.sourceFilesList(globs: sources),
    dependencies: testDependencies,
    settings: .settings(
      base: [
        "BUNDLE_LOADER": "$(TEST_HOST)",
        "TEST_HOST": "$(BUILT_PRODUCTS_DIR)/supacode.app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/supacode",
      ],
      defaultSettings: .essential
    )
  )
}

let embedGhosttyResourcesInputPaths: [FileListGlob] = [
  "$(SRCROOT)/\(ghosttyResourcesPath.pathString)",
  "$(SRCROOT)/\(ghosttyTerminfoPath.pathString)",
]

let embedGhosttyResourcesOutputPaths: [Path] = [
  "$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/ghostty",
  "$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/terminfo",
]

let embedRuntimeAssetsInputPaths: [FileListGlob] = [
  "$(SRCROOT)/Resources/git-wt/wt",
  "$(SRCROOT)/\(zmxBinaryPath.pathString)",
  "$(SRCROOT)/supacode/Resources/Themes/Supacode Light",
  "$(SRCROOT)/supacode/Resources/Themes/Supacode Dark",
  "$(BUILT_PRODUCTS_DIR)/supacode",
  "$(UNINSTALLED_PRODUCTS_DIR)/$(PLATFORM_NAME)/supacode",
]

let embedRuntimeAssetsOutputPaths: [Path] = [
  "$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/git-wt/wt",
  "$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/zmx/zmx",
  "$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/Supacode Light",
  "$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/Supacode Dark",
  "$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/bin/supacode",
]

let project = Project(
  name: "supacode",
  // Fork (remote companion): SwiftTerm goes through Xcode's native package
  // integration because its build plugin generates sources Tuist's
  // XcodeProj-based integration can't run. It has no dependencies on Apple
  // platforms, so nothing is resolved twice. Citadel and NIO are externals in
  // `Tuist/Package.swift` so swift-collections stays a single copy.
  packages: [
    .remote(url: "https://github.com/migueldeicaza/SwiftTerm", requirement: .exact("1.99.3")),
  ],
  settings: .settings(
    base: [
      "CLANG_ENABLE_MODULES": "YES",
      "CODE_SIGN_STYLE": "Automatic",
      "ENABLE_USER_SCRIPT_SANDBOXING": "NO",
      "SWIFT_APPROACHABLE_CONCURRENCY": "YES",
      "SWIFT_DEFAULT_ACTOR_ISOLATION": "MainActor",
      "SWIFT_UPCOMING_FEATURE_MEMBER_IMPORT_VISIBILITY": "YES",
      "SWIFT_VERSION": "6.0",
    ],
    configurations: [
      .debug(name: .debug, xcconfig: "Configurations/Project.xcconfig"),
      .release(name: .release, xcconfig: "Configurations/Project.xcconfig"),
    ],
    defaultSettings: .essential
  ),
  targets: [
    .target(
      name: "supacode-cli",
      destinations: .macOS,
      product: .commandLineTool,
      bundleId: "app.supabit.supacode.cli",
      deploymentTargets: .macOS("26.0"),
      infoPlist: .default,
      buildableFolders: [
        "supacode-cli",
      ],
      dependencies: [
        .external(name: "ArgumentParser"),
        .target(name: "SupacodeRemoteKit"),  // Fork (activity log): `supacode logs digest`
      ],
      settings: .settings(
        base: [
          "CODE_SIGNING_ALLOWED": "NO",
          "ENABLE_HARDENED_RUNTIME": "YES",
          "PRODUCT_MODULE_NAME": "supacode_cli",
          "PRODUCT_NAME": "supacode",
          "SKIP_INSTALL": "YES",
          "SWIFT_DEFAULT_ACTOR_ISOLATION": "MainActor",
        ],
        defaultSettings: .essential
      )
    ),
    .foreignBuild(
      name: "GhosttyKit",
      destinations: .macOS,
      script: """
        "${SRCROOT}/\(ghosttyBuildScriptPath.pathString)"
        """,
      inputs: [
        .file("mise.toml"),
        .file(ghosttyBuildScriptPath),
        .script(ghosttyFingerprintInputScript),
      ],
      output: .xcframework(path: ghosttyXCFrameworkPath, linking: .static)
    ),
    // Fork (remote companion): Foundation-only wire contract shared by the Mac
    // app and the iOS companion. Default isolation is nonisolated: it is plain
    // Codable value types with no UI.
    .target(
      name: "SupacodeRemoteKit",
      destinations: [.mac, .iPhone, .iPad, .appleWatch],  // Fork (watch app)
      product: .staticFramework,
      bundleId: "app.supabit.supacode.remote-kit",
      deploymentTargets: .multiplatform(iOS: "26.0", macOS: "26.0", watchOS: "26.0"),
      infoPlist: .default,
      buildableFolders: [
        "SupacodeRemoteKit",
      ],
      settings: .settings(
        base: [
          "SWIFT_DEFAULT_ACTOR_ISOLATION": "nonisolated",
        ],
        defaultSettings: .essential
      )
    ),
    // Fork (shared sidebar): SwiftUI components both the Mac sidebar and the
    // iOS companion draw rows with, from SupacodeRemoteKit's
    // `SidebarRowPresentation`. No TCA: the components can only draw values.
    // Images (agent marks, git glyphs) come from each host app's catalog.
    .target(
      name: "SupacodeUI",
      destinations: [.mac, .iPhone, .iPad],
      product: .staticFramework,
      bundleId: "app.supabit.supacode.ui",
      deploymentTargets: .multiplatform(iOS: "26.0", macOS: "26.0"),
      infoPlist: .default,
      buildableFolders: [
        "SupacodeUI",
      ],
      dependencies: [
        .target(name: "SupacodeRemoteKit"),
        .external(name: "ForceSimulation"),  // Fork (LangGraph runs): Grape's physics, not its views
      ],
      settings: .settings(
        base: [
          "SWIFT_DEFAULT_ACTOR_ISOLATION": "nonisolated",
        ],
        defaultSettings: .essential
      )
    ),
    // Fork (watch app, issue #74 phase 2): what the watch app is made of, and
    // the one target besides SupacodeRemoteKit that builds for watchOS: the
    // relay client (WatchConnectivity), the watch's reducer and its prompt
    // views. SupacodeUI and SupacodeFeatures hold code the watch can't build
    // (the side panel, run graphs), so the watch parts live here. It is plain
    // SwiftUI and TCA, so the Mac and iOS builds and test bundles compile it.
    .target(
      name: "SupacodeWatchKit",
      destinations: [.mac, .iPhone, .iPad, .appleWatch],
      product: .staticFramework,
      bundleId: "app.supabit.supacode.watch-kit",
      deploymentTargets: .multiplatform(iOS: "26.0", macOS: "26.0", watchOS: "26.0"),
      infoPlist: .default,
      buildableFolders: [
        "SupacodeWatchKit",
      ],
      dependencies: [
        .target(name: "SupacodeRemoteKit"),
        .external(name: "ComposableArchitecture"),
        .external(name: "Dependencies"),
      ],
      settings: .settings(
        base: [
          "SWIFT_DEFAULT_ACTOR_ISOLATION": "nonisolated",
        ],
        defaultSettings: .essential
      )
    ),
    // Fork (shared Claude panel): TCA features both apps run unchanged. A
    // feature lives here with a client interface (`TestDependencyKey`); each
    // app registers only the live client (its transport) and a thin shell.
    // Platform conditionals stay at the edges. See FORK.md, "Shared first".
    .target(
      name: "SupacodeFeatures",
      destinations: [.mac, .iPhone, .iPad],
      product: .staticFramework,
      bundleId: "app.supabit.supacode.features",
      deploymentTargets: .multiplatform(iOS: "26.0", macOS: "26.0"),
      infoPlist: .default,
      buildableFolders: [
        "SupacodeFeatures",
      ],
      dependencies: [
        .target(name: "SupacodeRemoteKit"),
        .target(name: "SupacodeUI"),
        .target(name: "SupacodeWatchKit"),  // Fork (watch app): WatchRelayFeature
        .external(name: "ComposableArchitecture"),
        .external(name: "Dependencies"),
      ],
      settings: .settings(
        base: [
          "SWIFT_DEFAULT_ACTOR_ISOLATION": "nonisolated",
        ],
        defaultSettings: .essential
      )
    ),
    .target(
      name: "SupacodeSettingsShared",
      destinations: .macOS,
      product: .staticFramework,
      bundleId: "app.supabit.supacode.settings-shared",
      deploymentTargets: .macOS("26.0"),
      infoPlist: .default,
      resources: [
        .folderReference(path: "Resources/Skills"),
      ],
      buildableFolders: [
        "SupacodeSettingsShared",
      ],
      dependencies: [
        .external(name: "ComposableArchitecture"),
        .external(name: "Dependencies"),
        .external(name: "PostHog"),
        .external(name: "Sharing"),
        .target(name: "SupacodeRemoteKit"),  // Fork (activity log): ActivityEvent, ActivityLogWriter
      ],
      settings: .settings(
        base: [
          "SWIFT_DEFAULT_ACTOR_ISOLATION": "MainActor",
        ],
        defaultSettings: .essential
      )
    ),
    .target(
      name: "SupacodeSettingsFeature",
      destinations: .macOS,
      product: .staticFramework,
      bundleId: "app.supabit.supacode.settings-feature",
      deploymentTargets: .macOS("26.0"),
      infoPlist: .default,
      buildableFolders: [
        "SupacodeSettingsFeature",
      ],
      dependencies: [
        .target(name: "SupacodeSettingsShared"),
        .external(name: "ComposableArchitecture"),
        .external(name: "Dependencies"),
        .external(name: "Sharing"),
      ],
      settings: .settings(
        base: [
          "SWIFT_DEFAULT_ACTOR_ISOLATION": "MainActor",
        ],
        defaultSettings: .essential
      )
    ),
    .target(
      name: "supacode",
      destinations: .macOS,
      product: .app,
      bundleId: "app.supabit.supacode",
      deploymentTargets: .macOS("26.0"),
      infoPlist: .file(path: "supacode/Info.plist"),
      resources: appResources,
      buildableFolders: appBuildableFolders,
      scripts: [
        .pre(
          script: shellScript(verifyGitWtScriptPath),
          name: "Verify git-wt",
          basedOnDependencyAnalysis: false
        ),
        .pre(
          script: shellScript(zmxBuildScriptPath),
          name: "Build zmx",
          basedOnDependencyAnalysis: false
        ),
        .post(
          script: shellScript(embedGhosttyResourcesScriptPath),
          name: "Embed Ghostty Resources",
          inputPaths: embedGhosttyResourcesInputPaths,
          outputPaths: embedGhosttyResourcesOutputPaths,
          basedOnDependencyAnalysis: false
        ),
        .post(
          script: shellScript(embedRuntimeAssetsScriptPath),
          name: "Embed Runtime Assets",
          inputPaths: embedRuntimeAssetsInputPaths,
          outputPaths: embedRuntimeAssetsOutputPaths,
          basedOnDependencyAnalysis: false
        ),
      ],
      dependencies: appDependencies,
      settings: .settings(
        base: [
          "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
          "ENABLE_HARDENED_RUNTIME": "YES",
          "LD_RUNPATH_SEARCH_PATHS": "$(inherited) @executable_path/../Frameworks",
          "OTHER_LDFLAGS": "$(inherited) -lc++",
        ],
        debug: [
          "CODE_SIGN_ENTITLEMENTS": "supacode/supacodeDebug.entitlements",
        ],
        release: [
          "CODE_SIGN_ENTITLEMENTS": "supacode/supacode.entitlements",
        ],
        defaultSettings: .essential
      )
    ),
    // Fork (remote companion): Supacode Remote for iPhone and iPad.
    .target(
      name: "supacode-ios",
      destinations: [.iPhone, .iPad],
      product: .app,
      productName: "SupacodeRemote",
      bundleId: "$(SUPACODE_REMOTE_BUNDLE_ID)",
      deploymentTargets: .iOS("26.0"),
      infoPlist: .extendingDefault(with: [
        "CFBundleDisplayName": "Supacode Remote",
        // SSH to the Mac by LAN name or IP needs the Local Network permission.
        "NSLocalNetworkUsageDescription": "Supacode Remote connects to your Mac over SSH on your local network.",
        // Fork (remote upload): the composer's Camera option.
        "NSCameraUsageDescription": "Take a photo to attach to a message for Claude Code on your Mac.",
        // Fork (remote upload): the Share Extension leaves files in this App
        // Group and opens the app through this scheme.
        "SupacodeRemoteAppGroup": "$(SUPACODE_REMOTE_APP_GROUP)",
        "CFBundleURLTypes": [
          [
            "CFBundleURLName": "$(SUPACODE_REMOTE_BUNDLE_ID)",
            "CFBundleURLSchemes": ["supacode-remote"],
          ]
        ],
        // SSH uses standard encryption only (exempt), so TestFlight uploads skip
        // the export-compliance question.
        "ITSAppUsesNonExemptEncryption": false,
        "UILaunchScreen": [:],
        "UIApplicationSceneManifest": ["UIApplicationSupportsMultipleScenes": false],
        "UISupportedInterfaceOrientations": [
          "UIInterfaceOrientationPortrait",
          "UIInterfaceOrientationLandscapeLeft",
          "UIInterfaceOrientationLandscapeRight",
        ],
        "UISupportedInterfaceOrientations~ipad": [
          "UIInterfaceOrientationPortrait",
          "UIInterfaceOrientationPortraitUpsideDown",
          "UIInterfaceOrientationLandscapeLeft",
          "UIInterfaceOrientationLandscapeRight",
        ],
      ]),
      resources: [
        "supacode-ios/Resources/**",
      ],
      buildableFolders: [
        "supacode-ios/App",
        "supacode-ios/Connection",
        "supacode-ios/Diagnostics",
        "supacode-ios/Features",
        "supacode-ios/Terminal",
        "supacode-ios/Views",
      ],
      // Set in Configurations/Remote.xcconfig; personal (free) teams switch to the
      // no-push file in RemoteLocal.xcconfig.
      entitlements: .variable("$(SUPACODE_REMOTE_ENTITLEMENTS)"),
      dependencies: [
        .target(name: "SupacodeRemoteKit"),
        .target(name: "SupacodeUI"),  // Fork (shared sidebar)
        .target(name: "SupacodeFeatures"),  // Fork (shared Claude panel)
        .target(name: "SupacodeWatchKit"),  // Fork (watch app): the relay's live client
        .target(name: "supacode-ios-share"),  // Fork (remote upload): embedded in the app
        .target(name: "supacode-watch"),  // Fork (watch app): embedded in the app
        .external(name: "ComposableArchitecture"),
        .external(name: "Dependencies"),
        .external(name: "Sharing"),
        .external(name: "Citadel"),
        .external(name: "NIOSSH"),
        .external(name: "NIOCore"),
        .package(product: "SwiftTerm"),
      ],
      settings: .settings(
        base: [
          "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
          // Explicit isolation: networking actors and Codable models stay
          // nonisolated; UI types opt into @MainActor.
          "SWIFT_DEFAULT_ACTOR_ISOLATION": "nonisolated",
          "TARGETED_DEVICE_FAMILY": "1,2",
          // Packages link statically, and the linker drops object files nothing
          // references by symbol, such as swift-atomics' `AtomicValue`
          // conformances. Release (TestFlight) builds then crash with null
          // metadata in NIO's `ManagedAtomic` on the first SSH connect
          // (tuist/tuist#5794). -ObjC keeps every object file of those libraries.
          "OTHER_LDFLAGS": "$(inherited) -ObjC",
        ],
        configurations: [
          .debug(name: .debug, xcconfig: "Configurations/Remote.xcconfig"),
          .release(name: .release, xcconfig: "Configurations/Remote.xcconfig"),
        ],
        defaultSettings: .essential
      )
    ),
    // Fork (remote upload): "Share → Supacode Remote" from Photos, Files,
    // Safari, Mail. It only copies what was shared into the App Group it has
    // in common with the app; the app does the upload.
    .target(
      name: "supacode-ios-share",
      destinations: [.iPhone, .iPad],
      product: .appExtension,
      productName: "SupacodeRemoteShare",
      bundleId: "$(SUPACODE_REMOTE_BUNDLE_ID).share",
      deploymentTargets: .iOS("26.0"),
      infoPlist: .extendingDefault(with: [
        "CFBundleDisplayName": "Supacode Remote",
        "SupacodeRemoteAppGroup": "$(SUPACODE_REMOTE_APP_GROUP)",
        "NSExtension": [
          "NSExtensionPointIdentifier": "com.apple.share-services",
          "NSExtensionPrincipalClass": "$(PRODUCT_MODULE_NAME).ShareViewController",
          "NSExtensionAttributes": [
            "NSExtensionActivationRule": [
              "NSExtensionActivationSupportsFileWithMaxCount": 10,
              "NSExtensionActivationSupportsImageWithMaxCount": 10,
              "NSExtensionActivationSupportsMovieWithMaxCount": 10,
              "NSExtensionActivationSupportsWebURLWithMaxCount": 1,
              "NSExtensionActivationSupportsText": true,
            ]
          ],
        ],
      ]),
      buildableFolders: [
        "supacode-ios-share"
      ],
      entitlements: .file(path: "supacode-ios/SupacodeRemoteShare.entitlements"),
      dependencies: [
        .target(name: "SupacodeRemoteKit")
      ],
      settings: .settings(
        base: [
          "SWIFT_DEFAULT_ACTOR_ISOLATION": "nonisolated",
          "TARGETED_DEVICE_FAMILY": "1,2",
        ],
        configurations: [
          .debug(name: .debug, xcconfig: "Configurations/Remote.xcconfig"),
          .release(name: .release, xcconfig: "Configurations/Remote.xcconfig"),
        ],
        defaultSettings: .essential
      )
    ),
    // Fork (watch app, issue #74 phase 2): Supacode on Apple Watch, embedded
    // in Supacode Remote. A thin shell over SupacodeWatchKit: it holds no SSH
    // key and reaches the Mac only through the iPhone (WatchConnectivity).
    .target(
      name: "supacode-watch",
      destinations: [.appleWatch],
      product: .app,
      productName: "SupacodeRemoteWatch",
      bundleId: "$(SUPACODE_REMOTE_BUNDLE_ID).watchkitapp",
      deploymentTargets: .watchOS("26.0"),
      infoPlist: .extendingDefault(with: [
        "CFBundleDisplayName": "Supacode",
        "WKApplication": true,
        "WKCompanionAppBundleIdentifier": "$(SUPACODE_REMOTE_BUNDLE_ID)",
      ]),
      resources: [
        // The app icon, shared with the iPhone app (one PNG, two platforms).
        "supacode-ios/Resources/Assets.xcassets"
      ],
      buildableFolders: [
        "supacode-watch"
      ],
      dependencies: [
        .target(name: "SupacodeRemoteKit"),
        .target(name: "SupacodeWatchKit"),
        .external(name: "ComposableArchitecture"),
        .external(name: "Dependencies"),
      ],
      settings: .settings(
        base: [
          "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
          "SWIFT_DEFAULT_ACTOR_ISOLATION": "nonisolated",
          "TARGETED_DEVICE_FAMILY": "4",
        ],
        configurations: [
          .debug(name: .debug, xcconfig: "Configurations/Remote.xcconfig"),
          .release(name: .release, xcconfig: "Configurations/Remote.xcconfig"),
        ],
        defaultSettings: .essential
      )
    ),
    .target(
      name: "supacodeIOSTests",
      destinations: [.iPhone, .iPad],
      product: .unitTests,
      bundleId: "$(SUPACODE_REMOTE_BUNDLE_ID).tests",
      deploymentTargets: .iOS("26.0"),
      infoPlist: .default,
      buildableFolders: [
        "supacode-iosTests",
        "SupacodeFeaturesTests",  // Fork (shared Claude panel): also run on macOS
      ],
      dependencies: [
        .target(name: "supacode-ios"),
        .target(name: "SupacodeRemoteKit"),
        .target(name: "SupacodeFeatures"),
        .target(name: "SupacodeWatchKit"),  // Fork (watch app)
        .external(name: "ComposableArchitecture"),
        .external(name: "DependenciesTestSupport"),
      ],
      settings: .settings(
        base: [
          "SWIFT_DEFAULT_ACTOR_ISOLATION": "nonisolated",
        ],
        configurations: [
          .debug(name: .debug, xcconfig: "Configurations/Remote.xcconfig"),
          .release(name: .release, xcconfig: "Configurations/Remote.xcconfig"),
        ],
        defaultSettings: .essential
      )
    ),
    // Fork (remote companion): XCUITest suites. `FakeMacUITests` drives the app
    // against an in-memory Mac; `LiveMacSmokeTests` runs only with SUPACODE_LIVE=1
    // and talks to this Mac over localhost SSH.
    .target(
      name: "supacodeIOSUITests",
      destinations: [.iPhone, .iPad],
      product: .uiTests,
      bundleId: "$(SUPACODE_REMOTE_BUNDLE_ID).uitests",
      deploymentTargets: .iOS("26.0"),
      infoPlist: .default,
      buildableFolders: [
        "supacode-iosUITests",
      ],
      dependencies: [
        .target(name: "supacode-ios"),
      ],
      settings: .settings(
        base: [
          "SWIFT_DEFAULT_ACTOR_ISOLATION": "nonisolated",
        ],
        configurations: [
          .debug(name: .debug, xcconfig: "Configurations/Remote.xcconfig"),
          .release(name: .release, xcconfig: "Configurations/Remote.xcconfig"),
        ],
        defaultSettings: .essential
      )
    ),
    testBundle(
      name: "supacodeTests",
      sources: [
        SourceFileGlob.glob(
          "supacodeTests/**",
          excluding: featureTestSources + gitTestSources + terminalTestSources
        ),
        // Fork (shared Claude panel): shared feature tests, also run on iOS.
        SourceFileGlob.glob("SupacodeFeaturesTests/**"),
      ]
    ),
    testBundle(
      name: "supacodeFeatureTests",
      sources: (featureTestSources + sharedTestSupportSources).map { SourceFileGlob.glob($0) }
    ),
    testBundle(
      name: "supacodeGitTests",
      sources: (gitTestSources + sharedTestSupportSources).map { SourceFileGlob.glob($0) }
    ),
    testBundle(
      name: "supacodeTerminalTests",
      sources: (terminalTestSources + sharedTestSupportSources).map { SourceFileGlob.glob($0) }
    ),
  ],
  schemes: [
    // Fork (remote companion): build, run and test Supacode Remote.
    .scheme(
      name: "supacode-ios",
      buildAction: .buildAction(targets: ["supacode-ios"]),
      testAction: .targets(["supacodeIOSTests"], configuration: .debug),
      runAction: .runAction(configuration: .debug, executable: "supacode-ios"),
      archiveAction: .archiveAction(configuration: .release)
    ),
    // Fork (watch app): the watch app alone, without the iPhone app around it.
    .scheme(
      name: "supacode-watch",
      buildAction: .buildAction(targets: ["supacode-watch"]),
      runAction: .runAction(configuration: .debug, executable: "supacode-watch")
    ),
    .scheme(
      name: "supacode-ios-ui",
      buildAction: .buildAction(targets: ["supacode-ios"]),
      testAction: .targets(["supacodeIOSUITests"], configuration: .debug),
      runAction: .runAction(configuration: .debug, executable: "supacode-ios")
    ),
    // Explicit all-bundles test scheme: the autogenerated `supacode` scheme
    // only tests supacodeTests, and custom workspace schemes do not generate.
    .scheme(
      name: "supacode-tests",
      buildAction: .buildAction(targets: ["supacode"]),
      testAction: .targets(
        [
          .testableTarget(target: "supacodeTests", parallelization: .enabled),
          .testableTarget(target: "supacodeFeatureTests", parallelization: .enabled),
          .testableTarget(target: "supacodeGitTests", parallelization: .enabled),
          .testableTarget(target: "supacodeTerminalTests", parallelization: .enabled),
        ],
        configuration: .debug
      )
    ),
  ],
  additionalFiles: [
    "Configurations/**",
  ],
  resourceSynthesizers: []
)
