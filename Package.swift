// swift-tools-version:5.9

// GENERATED for the 1.2.0 release by scripts/build-release.sh — do not edit, and do
// not commit it to a branch: it exists only on the release tag. The branches keep the local
// binaryTarget so day-to-day development builds against the XCFramework on disk.
import PackageDescription

let package = Package(
    name: "HiPayPaymentsKMP",
    // Required for the HiPayCard localized .strings catalogs (story 5.2);
    // a device locale with no catalog falls back to EN.
    defaultLocalization: "en",
    platforms: [.iOS(.v15)],
    products: [
        // Headless SDK: payment orchestration, no UI.
        .library(name: "HiPayCore", targets: ["HiPayCore"]),
        // Card entry UI layer on top of HiPayCore.
        .library(name: "HiPayCard", targets: ["HiPayCard"]),
        // Apple Pay button + payment (PassKit), opt-in: a merchant who does not import this
        // links no PassKit code / Apple Pay API (modularity, Option A).
        .library(name: "HiPayApplePay", targets: ["HiPayApplePay"]),
    ],
    targets: [
        // KMP binary produced by scripts/build-xcframework.sh (git-ignored).
        .binaryTarget(
            name: "HiPayPayments",
            url: "https://github.com/hipay/hipay-payments-sdk-ios/releases/download/1.2.0/HiPayPayments.xcframework.zip",
            checksum: "8a66e4b996b279656e1b29139f5f307996c488f577091c4dc7933ae51cfdf9d0"
        ),
        .target(
            name: "HiPayCore",
            dependencies: ["HiPayPayments"]
        ),
        .target(
            name: "HiPayCard",
            dependencies: ["HiPayCore"],
            // Card-network brand icons (neutral + Visa/MC/Amex/Maestro/BCMC/CB),
            // loaded via Image(_:bundle: .module).
            resources: [.process("Resources")]
        ),
        // Apple Pay: the native PassKit button + (later) the payment orchestration on top of
        // HiPayCore. PassKit is a weak-linked system framework; nothing here loads unless imported.
        .target(
            name: "HiPayApplePay",
            dependencies: ["HiPayCore"]
        ),
        // NOTE: the Swift unit tests (Tests/HiPayCardTests) are NOT an SPM test target: SPM
        // package tests run inside Apple's generic xctest host, which has no application
        // identifier, so every Keychain call fails with errSecMissingEntitlement. They are
        // built and run app-hosted by TestHost/TestHost.xcodeproj instead (see its README).
    ]
)
