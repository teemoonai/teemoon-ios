// swift-tools-version:6.3
// The glue between near.ai's verifier modules (the vendored NearAIInferenceSDK) and teemoon's own policy. Builds
// without UIKit or SwiftData so `swift test` runs it on Linux too.
import PackageDescription

let package = Package(
    name: "NearAITrust",
    platforms: [.iOS("26.0"), .macOS(.v15)],
    products: [
        .library(name: "NearAITrust", targets: ["NearAITrust"]),
    ],
    dependencies: [
        .package(path: "../../Vendor/nearai-inference-sdk-mobile"),
        .package(path: "../SEVSNPVerifier"),
        // SHA-256 off Apple platforms; the same exact version the SDK pins.
        .package(url: "https://github.com/apple/swift-crypto.git", exact: "5.4.0"),
        // A certificate's own words, for BuildProof; the SDK's exact version too.
        .package(url: "https://github.com/apple/swift-asn1.git", exact: "1.8.1"),
    ],
    targets: [
        .target(
            name: "NearAITrust",
            dependencies: [
                .product(name: "NearAIInferenceSDK", package: "nearai-inference-sdk-mobile"),
                // By name: the SDK doesn't hand its core on.
                .product(name: "NearAIVerifier", package: "nearai-inference-sdk-mobile"),
                .product(name: "SigstoreBundleVerification", package: "nearai-inference-sdk-mobile"),
                .product(name: "SEVSNPVerifier", package: "SEVSNPVerifier"),
                .product(name: "SwiftASN1", package: "swift-asn1"),
                .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
            ]
        ),
        .testTarget(
            name: "NearAITrustTests",
            dependencies: [
                "NearAITrust",
                .product(name: "NearAIInferenceSDK", package: "nearai-inference-sdk-mobile"),
                .product(name: "NearAIVerifier", package: "nearai-inference-sdk-mobile"),
                .product(name: "NearAIInferenceSDKTestSupport", package: "nearai-inference-sdk-mobile"),
                .product(name: "SEVSNPVerifier", package: "SEVSNPVerifier"),
            ]
        ),
    ]
)
