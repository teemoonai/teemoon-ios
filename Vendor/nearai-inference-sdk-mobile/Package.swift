// swift-tools-version:6.3
// Swift Package Manager needs this file at the repository root. Sources and tests live in swift/.
import Foundation
import PackageDescription

let package = Package(
    name: "NearAIInferenceSDK",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        // The high-level SDK; it re-exports the verifier core.
        .library(name: "NearAIInferenceSDK", targets: ["NearAIInferenceSDK"]),
        // The verifier core alone: the loaders, no networking.
        .library(name: "NearAIVerifier", targets: ["NearAIVerifier"]),
        // The Sigstore verifier the SDK carries, for an app that verifies bundles itself: one copy for both.
        .library(name: "SigstoreBundleVerification", targets: ["SigstoreBundleVerification"]),
        // Test support for the SDK and for apps' own tests. Never a dependency of the SDK.
        .library(name: "NearAIInferenceSDKTestSupport", targets: ["NearAIInferenceSDKTestSupport"]),
    ],
    dependencies: [
        // Pinned by exact version: the engine runs trust-path code. Bump
        // only through review. Package.resolved holds the versions CI builds and tests with.
        .package(url: "https://github.com/swiftwasm/WasmKit.git", exact: "0.5.1"),
        // SHA-256 for the module pins on Linux. Apple platforms use CryptoKit instead and do not link
        // it; SwiftPM still resolves (fetches) every dependency it lists, whatever the platform.
        // A range: an app that already uses swift-crypto must be able to resolve one version for both.
        .package(url: "https://github.com/apple/swift-crypto.git", "5.4.0"..<"6.0.0"),
        // bitcoin-core's libsecp256k1 (the C library), for secp256k1 ECDH, key parsing and public-key
        // recovery in ECDSA receipts and E2EE: CryptoKit and swift-crypto have no secp256k1. The C API
        // is used directly, because the package's Swift wrapper is declared unstable.
        // Only the two modules used are compiled in (ECDH and recovery): the package's default also
        // builds Schnorr signatures and MuSig, which nothing here calls.
        // A range within one minor version: the package is below 1.0, where a minor release may break.
        .package(url: "https://github.com/21-DOT-DEV/swift-secp256k1.git", "0.25.1"..<"0.26.0", traits: ["ecdh", "recovery"]),
        // Yams (with libyaml inside), for the Compose files whose images are checked: the tree of a file, read by a
        // library as near.ai's four SDKs read it. Pinned by exact version: it runs trust-path code, and the refusals in
        // front of it (`ComposeYAML`) were tried against this version. Bump only with the trial (workbench/tools/compose-trial).
        .package(url: "https://github.com/jpsim/Yams.git", exact: "6.4.1"),
        // DER, for the two fields read out of Intel's certificates (CertificateFields) and for the Sigstore verifier. swift-crypto brings the package too;
        // on Apple platforms, where swift-crypto is not linked, only this links it. Pinned by exact version, like Yams:
        // the refusals around it were tried against this version. Bump only with the trials (workbench/tools/library-trials).
        .package(url: "https://github.com/apple/swift-asn1.git", exact: "1.8.1"),
    ],
    targets: [
        // The verifier core (design section 3.0): the two pinned modules, their loaders and the
        // engine that runs them. It imports no networking API and does not depend on the SDK.
        .target(
            name: "NearAIVerifier",
            dependencies: [
                .product(name: "WasmKit", package: "WasmKit"),
                .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
            ],
            path: "swift/Sources/NearAIVerifier",
            // Byte-for-byte copies of wasm/. A test and CI check them against wasm/SHA256SUMS.
            resources: [
                .copy("Resources/snp-tdx-verifier.wasm"),
                .copy("Resources/dcap.wasm"),
            ]
        ),
        // The Sigstore verifier, laid out as a package of its own (its folder has a manifest, a README and tests). A target
        // here and not a package dependency by path: SwiftPM refuses a package fetched by URL that has one, by version,
        // branch or revision. Its dependencies are the ones of its own manifest; a test compares the two.
        .target(
            name: "SigstoreBundleVerification",
            dependencies: [.product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])), .product(name: "SwiftASN1", package: "swift-asn1")],
            path: "swift/Packages/SigstoreBundleVerification/Sources/SigstoreBundleVerification"
        ),
        // The high-level layer. It re-exports the verifier core, so `import NearAIInferenceSDK`
        // gives an app the loaders too, and reaches the modules only through the core's public API.
        .target(
            name: "NearAIInferenceSDK",
            dependencies: [
                "NearAIVerifier",
                "SigstoreBundleVerification",
                .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
                .product(name: "libsecp256k1", package: "swift-secp256k1"),
                .product(name: "Yams", package: "Yams"),
                .product(name: "SwiftASN1", package: "swift-asn1"),
            ],
            path: "swift/Sources/NearAIInferenceSDK"
        ),
        // FixtureTransport, BlockingTransport, FixedClock, TransportConformance (design section 4.1).
        // The test targets need Swift 6.4; this target and the two library targets build with the
        // tools version above. CI builds everything with the version in .github/workflows/ci.yml.
        .target(
            name: "NearAIInferenceSDKTestSupport",
            // The core by name as well: EngineSelfTest imports its self-test SPI.
            dependencies: ["NearAIInferenceSDK", "NearAIVerifier"],
            path: "swift/Sources/NearAIInferenceSDKTestSupport",
            // The engine's self-test requests, byte for byte the files in engine-glue/self-test
            // (workbench/tools/make-self-test-vectors.py writes both and its --check compares them).
            resources: [.copy("Resources/self-test")]
        ),
        .testTarget(
            name: "NearAIVerifierTests",
            dependencies: [
                "NearAIVerifier",
                // The outside-the-library surface tests also compile a client of the SDK product.
                "NearAIInferenceSDK",
                // ShippedModulesTests hashes with the platform's library, as the core does.
                .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
            ],
            path: "swift/Tests/NearAIVerifierTests"
        ),
        .testTarget(
            name: "SigstoreBundleVerificationTests",
            dependencies: ["SigstoreBundleVerification"],
            path: "swift/Packages/SigstoreBundleVerification/Tests/SigstoreBundleVerificationTests"
        ),
        .testTarget(
            name: "NearAIInferenceSDKTests",
            dependencies: [
                "NearAIInferenceSDK", "NearAIInferenceSDKTestSupport",
                // SigstorePackageTests compares the package's reader with the SDK's.
                "SigstoreBundleVerification",
                // EngineSelfTestTests imports the core's self-test SPI by name.
                "NearAIVerifier",
                // The tests' own relay and signer use the platform's library directly, as the SDK does.
                .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
            ],
            path: "swift/Tests/NearAIInferenceSDKTests"
        ),
        // Live tests, each off without its environment variable.
        .testTarget(name: "NearAIInferenceSDKE2ETests", dependencies: ["NearAIInferenceSDK", "NearAIInferenceSDKTestSupport", "NearAIVerifier"], path: "swift/e2e"),
    ]
)

// Tests of the maintainers' own, which use the test targets' support files. Without the folder the package is whole.
if FileManager.default.fileExists(atPath: Context.packageDirectory + "/workbench/swift") {
    let crypto = Target.Dependency.product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux]))
    package.targets += [
        .testTarget(name: "WorkbenchTests", dependencies: ["NearAIInferenceSDK", "NearAIInferenceSDKTestSupport", "SigstoreBundleVerification", "NearAIVerifier", crypto], path: "workbench/swift/Tests"),
        .testTarget(name: "WorkbenchVerifierTests", dependencies: ["NearAIVerifier", crypto], path: "workbench/swift/VerifierTests"),
    ]
}
