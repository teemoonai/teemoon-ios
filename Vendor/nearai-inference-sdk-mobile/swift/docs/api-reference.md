# Swift SDK API reference

`InferenceClient` verifies Gateway and model deployments before sending inference requests.

[Chat Completions](#chat-completions) · [Responses](#responses) · [Messages](#messages) · [System One](#system-one)

## Client setup

```swift
import NearAIInferenceSDK

let client = try InferenceClient(apiKey: apiKey)
```

`import NearAIInferenceSDK` brings every type on this page. Keep one client for the life of
the app and call `await client.close()` when you are done with it.

The client is also an `HTTPTransport`. An app with its own request and response types passes
a `TransportRequest` to `client.send(_:)` or `client.stream(_:)`. `client.baseURL` is the
configured API root. There is no adapter for another vendor's SDK.

Every reply keeps its JSON: `json` is a `JSONNode`, and `data` is the text as received.
`create` and `stream` take more request members in `extraBody` and more header fields in
`extraHeaders`, or the whole request as `create(json:)` and `stream(json:)`.
`stream` returns an `InferenceStream`. Nothing is sent until you iterate it.

## Chat Completions

`POST /v1/chat/completions`

```swift
let completion = try await client.chat.completions.create(model: model, messages: [.user("Hello")])
_ = try await client.verifyResponse(completion)
```

Returns a `ChatCompletion`. Chat supports optional E2EE to a verified model key. For streaming,
call `chat.completions.stream`, iterate its `ChatCompletionChunk` values, and pass the stream
itself to `verifyResponse(_:)`.
[Chat example](../../examples/example-swift/Sources/gateway/chat-completions/ChatCompletions.swift)

## Responses

`POST /v1/responses`

```swift
let response = try await client.responses.create(model: model, input: "Hello", store: false)
_ = try await client.verifyResponse(response)
print(response.outputText)
```

Returns a `ModelResponse` with a Gateway receipt. Send `store: false` for a stateless response.
For streaming, call `responses.stream`. Keep `e2ee` off. OHTTP is available.
[Responses example](../../examples/example-swift/Sources/gateway/responses/Responses.swift)

## Messages

`POST /v1/messages`

```swift
let message = try await client.messages.create(model: model, maxTokens: 128, messages: [.user("Hello")])
_ = try await client.verifyResponse(message)
print(message.text)
```

Returns an `AssistantMessage` with a Gateway receipt. For streaming, call `messages.stream`.
Keep `e2ee` off. OHTTP is available.
[Messages example](../../examples/example-swift/Sources/gateway/messages/Messages.swift)

## System One

`POST /v1/systemone`

```swift
let decision = try await client.systemOne(
    model: model,
    state: "I was charged twice.",
    questions: [
        "team": .choice(
            instructions: "Which team should handle this?",
            criteria: ["billing": "Payments", "support": "Technical issues"]
        ),
    ]
)
_ = try await client.verifyResponse(decision)
if case .choice(let team, _, _) = decision.answers["team"] { print(team) }
```

Disable E2EE and OHTTP. Streaming is unsupported. Each named `noul`, `choice`, `score`, or `box`
question requires instructions (a string, object or array). Use `assets` with
`SystemOneImageAsset(format:data:)` for PNG or JPEG images and `extraHeaders` for per-call headers.
A decision keeps its whole reply: `json` holds every member, the ones the typed fields leave out too, and
`data` the bytes its receipt covers. A refusal (`api.http_status`) carries the Gateway's `body` and, when it names one, `retryAfterMs`.
[System One example](../../examples/example-swift/Sources/gateway/systemone/SystemOne.swift)

## Client options

Every option is a parameter of `InferenceClient.init` with a default.

| Parameter | Use |
| --- | --- |
| `maxRetries` | Extra inference attempts (default `0`). Every `create`, `stream`, `systemOne` and `send` call also takes its own `maxRetries`. |
| `apiKey`, `headers` | Bearer credential and additional request headers. |
| `baseURL` | API root. Defaults to `https://cloud-api.near.ai/v1`. |
| `signingAlgorithm` | `.ed25519` by default, or `.ecdsa`. |
| `e2ee`, `e2eeVersion` | Chat E2EE is off by default. When enabled, v4 encrypts the full payload. Set `e2eeVersion: .v3` to use v3 field encryption. |
| `modelKeyMode` | `.ephemeral` asks for process-scoped model keys. Needs `e2ee` and v4. At least one model report must verify; others are skipped. |
| `ohttp` | Encrypt supported HTTP exchanges to the Gateway. Defaults to `false` and requires Ed25519. |
| `attestationTTL` | How long verified deployments can be reused. Defaults to one hour. `.zero` verifies each request. |
| `responseTTL` | How long a completed response can be verified. Defaults to one hour. `.zero` disables retention. |
| `acceptedTCBStatuses`, `gatewayAcceptedTCBStatuses` | The TCB statuses accepted of model and Gateway hardware. |
| `requireGPUEvidence` | Refuse a model report without NVIDIA evidence. |
| `modelDeploymentVerifier`, `gatewayDeploymentVerifier` | Check the measured deployment of each model report, or of the Gateway. Throw to reject it. |
| `deploymentPolicy` | Check the requested model and its measured deployment. Throw to reject it. |
| `cpu`, `gpu`, `gatewayCPU` | Who authenticates the hardware evidence, or [other addresses for the attestation services](./verification-guide.md#configure-attestation-service-urls). |
| `environment` | An `SDKEnvironment`: the transport, time limits and verifier limits. |

Gateway TLS binding is enabled by default. For a proxy that terminates TLS or an
HTTP endpoint, set `tlsBinding` to `false`. [Verification guide](./verification-guide.md)

`SDKEnvironment(transport:timeouts:caches:verifierLimits:)` holds what you can replace. The SDK keeps
downloaded collateral in memory for 30 seconds; a transport of your own can
[keep it between launches](./verification-guide.md#retention-and-lifecycle). `timeouts` limits the wait for an
answer; connecting is limited to 15 seconds within it.

## Deployments and receipts

**Before inference.** `client.verify(model:)` returns `gateway`, `models`, and `verifiedAt`.
Every returned model report must verify. Models without NEAR model attestation use Gateway-only
verification. Model E2EE and model deployment policies require verified model evidence.
The verified Gateway and model attestations expose their original decoded reports in `report`.
Pass `forceRefresh: true` to verify the Gateway and the model again.

**After inference.** `client.verifyResponse(_:)` takes what a call returned, and
`verifyResponse(id:)` takes an ID. Both verify the signature over the original request and
response bytes. Iterate a stream to its end first. Chat ends with `[DONE]`, Messages with
`message_stop`, and Responses with `response.completed`, `response.incomplete`,
`response.failed`, or `[DONE]`. Chat and Responses also accept the end of the body after a valid
response ID. A stream you leave early has no receipt.

`VerifiedCompletionResult` contains `id`, `signature`, `signatureKind`, `attestation`, and `attestations`.

- `provider_tee` — `attestation` is the report used to select the request key. `attestations` contains every verified report sharing its signer.
- `gateway` — `attestation` contains the verified Gateway report. `attestations` is empty.

Use `client.clearResponseCache()` to discard retained responses.

## Standalone verification

Use `AttestationClient(apiKey:baseURL:headers:environment:)` when managing evidence and signed bytes
yourself. Use the same signing algorithm for evidence and signature lookups.

1. `fetchModelMetadata(model:)` reports attestation support. `fetchGatewayAttestation(signingAlgorithm:signingAddress:tlsBinding:)` returns `attestation` and `clientBinding`. `fetchModelAttestations(model:keyMode:signingAlgorithm:signingAddress:)` returns `attestations` and `clientBinding`.
2. Pass each report and its matching `clientBinding` to `verifyGatewayAttestation(_:binding:)` or `verifyModelAttestation(_:binding:)` on an `AttestationVerifier`. The `VerifiedAttestation` they return includes the signer, TCB status, and measured deployment.
3. After inference, call `fetchCompletionSignature(id:signingAlgorithm:)`. For `provider_tee`, `signature.modelAttestations(in:)` selects verified reports with the same signing algorithm and address.
4. Call `verifyModelResponse(request:response:signature:)` or `verifyGatewayResponse(request:response:signature:)` on the corresponding verified attestation. Each throws if verification fails. For E2EE, supply the encrypted wire bytes. To check a long stream without keeping it, pass SHA-256 digests as `requestSHA256` and `responseSHA256`.

Signature lookup requires a bearer credential with access to the completion.
The default transport follows no redirects.
[Manual workflow](./verification-guide.md#manual-verification)

The SDK's CPU and GPU verifiers also work on their own:

| Verifier | Evidence |
| --- | --- |
| `try await IntelCPUVerifier.default(pccsURL:)(quoteHex)` | Intel TDX quote |
| `AMDCPUVerifier.default(kdsURL:).verify(report:)` | AMD SEV-SNP report and embedded certificates |
| `NVIDIAGPUVerifier.default(nrasURL:jwksURL:).verify(payload:)` | NVIDIA GPU evidence |

Called as a function, `try await intel(quoteHex)` or `try await amd(report)`, a CPU verifier returns what the
evidence says and **applies no policy**: refuse a result with `debugEnabled`, and a `tcbStatus` you don't accept.
`verify(report:)` returns the claims that the verifier core's deployment check takes.

A closure of your own can stand in front of them. Pass `cpu: CPUVerifiers(intel:amd:)` or
`gpu: GPUVerifiers(nvidia:)` to the verification functions or to a client, which also takes `gatewayCPU:`:

- `IntelCPUVerifier { quoteHex in … }` and `AMDCPUVerifier { report in … }` return a `QuoteVerificationResult`
  or an `SNPReportVerificationResult`. Only the SDK makes these, so a closure returns what one of the SDK's
  verifiers gave it. The policy, the nonce, the signer and the deployment are then checked as always. A
  `NearAIError` it throws is passed on; any other error is `quote.verification_failed`.
- `NVIDIAGPUVerifier { payload in … }` returns nothing, so **it is believed**: when it returns, `gpuEvidence` is
  `.verified`, whatever it did. Return only with NVIDIA's positive verdict for exactly that payload.

Verifiers of your own can't be combined with `collateral:` (`input.invalid`).

To ask NVIDIA yourself, beside the check, hand `verifyModelAttestation` the report with `nvidiaPayload` set to nil.
`gpuEvidence` is then `.notProvided`. You owe two checks: that the evidence's `nonce` is your request's, and
`NVIDIAGPUVerifier` on exactly that payload before you treat the GPU as verified.

### Golden Measurements

This SDK has no Golden Measurements. Verification shows a genuine enclave and what it measured,
not that NEAR AI published that release. Use a [deployment policy](./verification-guide.md#configure-verification-and-deployment-policies)
to restrict what you accept.

### Verify an attestation with caller-supplied collateral

By default, the SDK fetches the collateral it needs. To supply it yourself, pass
`collateral:` a `ModelCollateral(cpu:gpu:composeManager:)` for a model or an `IntelTDXCollateral` for the Gateway.
When you supply collateral, verification fails if a required input is missing
or incompatible. The SDK will not fetch a replacement.

See the [model attestation example](../../examples/example-swift/Sources/gateway/verify-model-attestation/VerifyModelAttestation.swift).

`modelCollateralParams(_:)` on `AttestationVerifier` returns separate lookup parameters for the model and any Compose Manager. `modelCPUCollateralParams(_:)` skips the manager quote. Both read unverified evidence without making network requests.

- **Intel TDX** — For quotes with an embedded PCK chain, the parameters are the FMSPC and CA type. Keep the original PCS response bodies and issuer-chain headers. If the quote omits the chain, supply the PCK certificate separately.
- **AMD SEV-SNP** — For model reports, supply `.amd(SNPCollateral(crl:vcek:chain:))`. Always include the CRL. Add the VCEK and signing chain only when the report lacks certificates. Use the raw response bytes from the returned AMD KDS paths.
- **NVIDIA** — Keep each NRAS request body with its signed verdict because reports can share a nonce. Supply independently trusted public keys. The SDK checks the signature, issuer, validity period, nonce and verdict.
- **Compose Manager** — The report already contains the manager's quote and action log. Omitting `composeManager` skips this check even when the report includes the evidence. `verified.deployment.composeManagerEvidence` is then `.notChecked`.

## Encryption and transport

- `PreparedE2EEChatRequest(request:key:)` holds an encrypted `request` and its matching `decryptJSON` and `decryptSSE` methods. The key comes from `e2eeModelKey()` on a verified model attestation. `decryptSSE` takes any `AsyncSequence` of `Data`: a transport's `body`, or that body through `map` to keep the wire bytes for the receipt. Its result ends without an error only when the source ended and the reader was not cancelled; a source that failed keeps failing.
- `PreparedE2EEChatRequest(v4Request:key:)` encrypts the full JSON payload for Chat, text completions, embeddings, rerank, score, and image generation.
- `verifyOHTTPKeyConfig(_:)` on a verified Gateway attestation authenticates the Gateway key configuration. Pass the result to `OHTTPTransport`.
- `PinnedTransport(base:spkiSHA256:)` pins an HTTPS transport to a single verified SPKI fingerprint. `PinnedTransport(base:spkiFingerprint:)` takes the fingerprint as verification returns it, 64 hex digits; anything else throws `input.invalid`, so no input gives a transport without a pin.
- `URLSessionTransport` is the default transport. `HTTPTransport` is the protocol for your own.

## Image build provenance

`verifyDeploymentImageProvenance(appCompose:policies:)` on `ImageProvenanceVerifier` checks the
digest-pinned images in a verified `appCompose` against the required image policies.
`ImageProvenancePolicy` identifies a build repository and workflow and can restrict its source
ref, commit, or signing identity.

`verifyComposeManagerDeploymentImageProvenance` checks images from the recorded
Compose file and the Compose Manager startup image. Pass the measured deployment,
image policies, and `composeManagerImagePolicy`. Use `composeFile` to
select a specific file and `composeRepository` to select its repository.

For a single digest, `fetchImageProvenance` retrieves the Sigstore bundles and
`verifyImageProvenance` returns the verified build identity. In `ProvenanceOptions`,
use `gitHubToken` for GitHub, `gitHubAPIURL` for a compatible backend, or `trustedRoot` for a newer
Sigstore root than the one in the SDK. `SDKEnvironment.sigstoreRootUpdates` keeps that root up to date instead;
`trustedRootSource` and `isTrustedRootStale` of the result say which root was used.
[Compose Manager example](./verification-guide.md#images-deployed-by-compose-manager)

## Errors

Every failure is a `NearAIError`, except cancellation, which is Swift's `CancellationError`.
`code` identifies the failure, `details` provides its context, and `isRetryable` indicates whether
retrying the operation may succeed. Nothing was decided about the
evidence, as with an unreachable service, when `verifierFailure` is set or `code` is
`.verifierEngineUnavailable`, `.quoteCollateralUnavailable` or `.gpuNRASRequestFailed`. Treat it as not verified,
and don't report it as refused.

The verifier core is a library of its own: `import NearAIVerifier` for `SNPTDXVerifier`, `DCAPVerifier`, `TCBStatus`
and the other types it defines.
