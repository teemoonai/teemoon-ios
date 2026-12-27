// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "SEVSNPVerifier",
    platforms: [.iOS("26.0"), .macOS(.v12)],
    products: [
        .library(name: "SEVSNPVerifier", targets: ["SEVSNPVerifier"]),
    ],
    dependencies: [
        // Off Apple platforms only (CryptoKit and Security stand in on iOS): lets NearAITrust's tests run under Linux
        // `swift test`. Exact, and the same version the vendored SDK pins, so the two never resolve apart.
        .package(url: "https://github.com/apple/swift-crypto.git", exact: "5.4.0"),
    ],
    targets: [
        .target(name: "SEVSNPVerifier", dependencies: [
            .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
        ]),
        .testTarget(name: "SEVSNPVerifierTests", dependencies: [
            "SEVSNPVerifier",
            .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
            .product(name: "_CryptoExtras", package: "swift-crypto", condition: .when(platforms: [.linux])),
        ], resources: [.copy("Fixtures")]),
    ]
)
