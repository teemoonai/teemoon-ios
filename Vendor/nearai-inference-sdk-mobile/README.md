# NEAR AI Inference SDK for Swift and Kotlin

**Unofficial.** This is not a NEAR AI project. It adds Swift and Kotlin to
[NEAR AI's inference SDK](https://github.com/nearai/inference-sdk), under the same MIT license, for iOS,
macOS and Android apps. It is a pre-release: nothing is published yet, no third party
has audited it, and only the examples have completed runs against NEAR AI's service.

## Why an SDK for phones?

Use Chat Completions, Responses, Messages, or System One on NEAR AI Cloud from an app.
You can enable built-in **end-to-end encryption (E2EE)** for supported Chat models.

The client verifies deployments on the device before inference and reuses that verification
across requests. After inference, you can check the response signature against
the exact request and response bytes.

Hardware evidence is checked by NEAR AI's own verifier modules, byte for byte the ones its SDKs carry.
A native app can also pin the Gateway's attested TLS key, which a browser can't.

## SDKs and installation

| Language | Requires | Get started |
| --- | --- | --- |
| **Swift** | iOS 18+ or macOS 15+, Swift 6.3+ | [Swift guide](./swift/README.md) |
| **Kotlin** | Android 8.0+ with WebView 120+, Kotlin 2.5+ | [Kotlin guide](./kotlin/README.md) |

See each language guide for installation from source, runtime requirements and configuration.

## How verification works

1. **Check the deployment.** The Gateway client verifies Gateway evidence and
   model evidence when supported. Required verification failures stop the request.
2. **Send the request.** Enable E2EE to encrypt Chat content for the model, or OHTTP to
   encrypt supported requests to the Gateway.
3. **Verify the response.** Use the SDK's response verification before using the
   answer. For streaming, consume the entire stream first.

A `provider_tee` receipt is signed by an attested model signer. A `gateway`
receipt is signed by an attested Gateway signer.

Chat Completions routed through the Gateway support ephemeral model keys with
E2EE v4. This mode skips invalid reports and requires at least one eligible
key. Default mode verifies all reports and uses the first eligible key. The SDK refreshes
evidence when it runs out of keys or the session expires (one hour by default).

### What verification doesn't show

It shows a genuine enclave and what that enclave measured. **It doesn't show that NEAR AI published
that release.** NEAR AI is working on a signed catalog of its releases, called Golden Measurements; since
2026-12-24 it is hidden in NEAR AI's own SDKs too, and this SDK doesn't have it. Restrict what you accept with a
deployment policy instead.

There are also no adapters for the OpenAI, Anthropic or TypeSafe SDKs. An app with its own request types
sends them as JSON. [Everything that differs](./workbench/docs/engineering-notes.md#what-is-not-at-parity-with-upstream)

### AMD model attestation

The SDK automatically verifies AMD SEV-SNP v5 model reports. To allow only known guests, check
the SNP launch measurement in your deployment policy. The default doesn't compare it with a known value.

## Documentation

| SDK | Verification guide | API reference |
| --- | --- | --- |
| **Swift** | [Encryption, streaming & policies](./swift/docs/verification-guide.md) | [Types & methods](./swift/docs/api-reference.md) |
| **Kotlin** | [Encryption, streaming & policies](./kotlin/docs/verification-guide.md) | [Types & methods](./kotlin/docs/api-reference.md) |

- [Runnable examples](./examples/README.md) — native clients and standalone verification.
- [Tests](./TESTING.md) — what is tested where, and the live tests.
- [Engineering notes](./workbench/docs/engineering-notes.md) — what has and has not been run, how the verifier runs, and running the tests.
- [Design](./workbench/docs/HIGH_LEVEL_DESIGN.md) — every upstream name in Swift and Kotlin, and each difference with its reason.
- [Layers](./workbench/docs/HIGH_LEVEL_DESIGN.md#314-layers) — from the platform's cryptography up to the public API, and what is our own on the way.
- [Same shape](./workbench/docs/SAME_SHAPE.md) — what the public API holds, what still leaves it, and the check that keeps it so.
- [Upstream](./workbench/UPSTREAM.md) — the NEAR AI commit this follows, and the files taken from it.

## License

[MIT](./LICENSE), as NEAR AI's SDK. See [NOTICE](./NOTICE).
