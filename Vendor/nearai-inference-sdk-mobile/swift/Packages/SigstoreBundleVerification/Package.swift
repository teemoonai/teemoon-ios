// swift-tools-version:6.3
// This folder as a package of its own: for its tests alone, and for the day it becomes a repository. The SDK around it
// does not use this file: its manifest names the same target (README.md, "How the SDK uses it").
import PackageDescription

let package = Package(
    name: "SigstoreBundleVerification",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "SigstoreBundleVerification", targets: ["SigstoreBundleVerification"])],
    dependencies: [
        // SHA-2 and ECDSA on Linux. Apple platforms use CryptoKit and do not link it.
        .package(url: "https://github.com/apple/swift-crypto.git", "5.4.0"..<"6.0.0"),
        // DER. Pinned by exact version, as the SDK pins it: bump only with the trial (workbench/tools/library-trials/sigstore).
        .package(url: "https://github.com/apple/swift-asn1.git", exact: "1.8.1"),
    ],
    targets: [
        .target(
            name: "SigstoreBundleVerification",
            dependencies: [.product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])), .product(name: "SwiftASN1", package: "swift-asn1")]
        ),
        .executableTarget(name: "verify-bundle", dependencies: ["SigstoreBundleVerification"], path: "Examples/verify-bundle"),
        .testTarget(name: "SigstoreBundleVerificationTests", dependencies: ["SigstoreBundleVerification"]),
    ]
)
