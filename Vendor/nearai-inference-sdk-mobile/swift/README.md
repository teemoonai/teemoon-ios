# NEAR AI Inference SDK for Swift

`NearAIInferenceSDK` provides Chat Completions, Responses, Messages, and System One
with deployment attestation, response signature verification, and optional encryption.

## Install

iOS 18+ or macOS 15+, with Swift 6.3+. The verifier engine is inside the package.

No version is published yet. Clone this repository and name the checkout in your `Package.swift`:

```swift
dependencies: [
    .package(name: "NearAIInferenceSDK", path: "../nearai-inference-sdk-mobile"),
],
targets: [
    .target(name: "App", dependencies: [
        .product(name: "NearAIInferenceSDK", package: "NearAIInferenceSDK"),
    ]),
]
```

## Send and verify a Chat completion

Pass your NEAR AI Cloud API key, then send a request with E2EE enabled:

```swift
import NearAIInferenceSDK

let client = try InferenceClient(apiKey: apiKey, e2ee: true)
defer { await client.close() }

let completion = try await client.chat.completions.create(
    model: "z-ai/glm-5.3-flash",
    messages: [.user("Hello!")]
)

// Verify the completion signature before using the answer.
let verified = try await client.verifyResponse(completion)
print("Verified \(verified.signatureKind) response")
print(completion.choices.first?.message.content ?? "")
```

The client uses the NEAR AI Cloud Gateway by default. It verifies the Gateway and
every returned model report before inference. Call `verifyResponse(_:)` to verify
the response signature. For streams, verify once the loop over the events has ended.
`await` inside `defer` needs Swift 6.4. With 6.3, leave that line out: a released client
ends what it started.

Keep one client for the life of the app. It reuses each verification for an hour; a new
client for every message verifies again every time.

## Configuration

| Feature | Default |
| --- | --- |
| Gateway and supported model attestation | Enabled |
| Gateway TLS pinning | Enabled on iOS and macOS |
| Signing algorithm | Ed25519; ECDSA also supported |
| E2EE for supported Chat models | Disabled; enable with `e2ee: true` |
| OHTTP for Chat, Responses, and Messages | Disabled; enable with `ohttp: true`; requires Ed25519 |
| Hardware verifiers | The SDK's own; pass `cpu:`, `gpu:` or `gatewayCPU:` to stand in front of them |

Call `client.verify(model:)` to verify a deployment before sending a prompt.
Use deployment and image provenance policies to restrict accepted deployments.
For models without model attestation, use Gateway-only verification with E2EE
disabled and no model attestation policy or deployment checks configured.

Build this package with optimization, even in Debug builds of your app. A debug build without it, or one with code
coverage on, makes the verifier 10 to 100 times slower, and it runs past its deadline.

## Documentation

- [Verification guide](./docs/verification-guide.md): streaming, your own request types,
  encryption, deployment policies, and standalone verification.
- [API reference](./docs/api-reference.md): options, methods, and result fields.
- [Runnable examples](../examples/README.md#swift-setup): Gateway workflows.
- [Engineering notes](../workbench/docs/engineering-notes.md): what has been tested, and what has not.
