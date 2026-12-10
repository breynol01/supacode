// swift-tools-version: 6.0
import PackageDescription

#if TUIST
import ProjectDescription

// Deliberately no `baseSettings`. The app sets `SWIFT_APPROACHABLE_CONCURRENCY`, and
// letting it reach these packages would make TCA's `Effect.run` operation
// `nonisolated(nonsending)`, so every `.run` body would inherit its MainActor caller
// instead of hopping to the global executor. Effects that exist to keep disk reads off
// the main thread (`OpenActionResolver`) would silently move back onto it, with no
// compile error and no failing test. See #657.
let packageSettings = PackageSettings(
  productTypes: [
    "Sparkle": .framework,
  ]
)
#endif

let package = Package(
  name: "supacode",
  dependencies: [
    .package(url: "https://github.com/apple/swift-argument-parser", exact: "1.7.1"),
    .package(url: "https://github.com/apple/swift-collections", exact: "1.3.0"),
    .package(url: "https://github.com/onevcat/Kingfisher.git", exact: "8.8.0"),
    .package(url: "https://github.com/PostHog/posthog-ios.git", exact: "3.64.6"),
    .package(url: "https://github.com/getsentry/sentry-cocoa/", exact: "9.3.0"),
    .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.9.0-beta.2"),
    .package(url: "https://github.com/pointfreeco/swift-case-paths", exact: "1.7.2"),
    .package(url: "https://github.com/pointfreeco/swift-clocks", exact: "1.0.6"),
    .package(url: "https://github.com/pointfreeco/swift-composable-architecture", exact: "1.23.3"),
    .package(url: "https://github.com/pointfreeco/swift-concurrency-extras", exact: "1.3.2"),
    .package(url: "https://github.com/pointfreeco/swift-custom-dump", exact: "1.3.4"),
    .package(url: "https://github.com/pointfreeco/swift-dependencies", exact: "1.10.1"),
    .package(url: "https://github.com/pointfreeco/swift-identified-collections", exact: "1.1.1"),
    .package(url: "https://github.com/pointfreeco/swift-navigation", exact: "2.7.0"),
    .package(url: "https://github.com/pointfreeco/swift-perception", exact: "2.0.9"),
    .package(url: "https://github.com/pointfreeco/swift-sharing", exact: "2.8.1"),
    .package(url: "https://github.com/pointfreeco/xctest-dynamic-overlay", exact: "1.8.1"),
    // Fork (remote companion): SSH for the iOS app. Citadel pins its own
    // swift-nio-ssh fork; it is listed so the app can import NIOSSH directly,
    // with the same range Citadel 0.12.1 declares.
    .package(url: "https://github.com/orlandos-nl/Citadel", exact: "0.12.1"),
    .package(url: "https://github.com/Wellz26/swift-nio-ssh.git", "0.3.4"..<"0.4.0"),
    .package(url: "https://github.com/apple/swift-nio.git", from: "2.81.0"),
    // Fork (LangGraph runs): Grape's force simulation for the run graph. Pinned
    // past 1.1.0, which keeps node positions package-private.
    .package(url: "https://github.com/swiftgraphs/Grape", revision: "bdfad750d2a973af48159119eaf90530d0e30ea7"),
  ]
)
