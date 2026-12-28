# Swift verification guide

Use the Swift SDK to verify deployments before sending a prompt and explicitly
verify response signatures after receiving a completion. This guide covers
Gateway clients, streaming, policies, encryption, and response verification on
iPhone, iPad and Mac. See the [API reference](./api-reference.md)
for signatures, options, and result fields.

## Requirements

Requires iOS 18 or macOS 15. [Install the package](../README.md#install), then choose a model
available to your account; E2EE requires a model with supported attestation and encryption keys.

The SDK checks Intel TDX and AMD SEV-SNP evidence with NEAR AI's own WebAssembly
verifiers. They ship inside the package at pinned hashes, and
[WasmKit](https://github.com/swiftwasm/WasmKit) runs them in your app's process.

**Build this package with `-O`, also in your app's Debug configuration.** A debug build
without optimization, or with code coverage on, makes the verifier 10 to 100 times slower.
One hardware check then takes about as long as the 15 seconds the SDK allows it.

Linux builds and tests the package, but it is not a supported runtime: the default transport can
pin a TLS key only on Apple platforms, and refuses to send where it can't.

The test suite passes on macOS and on the iOS 26.5 simulator. The SDK has not run on a physical
iPhone or on iOS 18. The examples have completed runs against NEAR AI's service on macOS. See
[what has been run](../../workbench/docs/engineering-notes.md#what-has-and-has-not-been-run).

## Send and verify a completion

The Gateway client verifies Gateway evidence and every returned model report
before inference. This example enables E2EE and verifies the response before
printing it.

```swift
import NearAIInferenceSDK

let client = try InferenceClient(apiKey: apiKey, e2ee: true)
defer { await client.close() }

let completion = try await client.chat.completions.create(
    model: "z-ai/glm-5.3-flash",
    messages: [.user("Hello!")]
)

let verified = try await client.verifyResponse(completion)
print(verified.signatureKind)
print(completion.choices.first?.message.content ?? "")
```

E2EE defaults to `false`; set `e2ee: true` to enable it. A call that throws returns no answer,
and an answer whose receipt you have not verified is not verified.

## Verify a deployment before Chat

Call `verify(model:)` when the user selects a model or opens a chat, so that the check is
done before their first message:

```swift
let evidence = try await client.verify(model: "z-ai/glm-5.3-flash")
print("Verified at:", evidence.verifiedAt)
print("Gateway TCB:", evidence.gateway.tcbStatus)
for (index, attestation) in evidence.models.enumerated() {
    print("Report \(index + 1) TCB: \(attestation.tcbStatus)")
}
```

`verify(model:)` returns the verified Gateway, all model reports, and the verification
time. Models without model attestation use Gateway-only verification, and `models` is empty.
E2EE and model deployment policies require model attestation.

This shows genuine hardware and what it measured. It does not show that NEAR AI published
that release: this SDK has no Golden Measurements. A [deployment policy](#configure-verification-and-deployment-policies)
is how your app restricts what it accepts.

Use `client.verify(model:forceRefresh:)` with `true` to verify again before the hour is over.
Other requests can use the current session until it expires or a successful refresh replaces it.

## Use your own request types

There is no adapter for another vendor's SDK. An app that already builds its own JSON sends it
as it is and reads the reply's bytes:

```swift
let body: JSONNode = ["model": .string(model), "messages": [["role": "user", "content": "Hello!"]]]
let completion = try await client.chat.completions.create(json: body.data())
_ = try await client.verifyResponse(completion)
let reply: Data = completion.data
print(String(decoding: reply, as: UTF8.self))
```

`body.data()` stands for the JSON your encoder writes. `InferenceClient` is also an `HTTPTransport`:
`send(_:)` and `stream(_:)` take a `POST` to `chat/completions`, `responses` or `messages` under
`client.baseURL` and return the reply whatever its status. Read the ID from the reply and
pass it to `verifyResponse(id:)`.

## Streaming

Iterate the stream, then verify it.

```swift
let stream = client.chat.completions.stream(model: model, messages: [.user("Hello!")])
for try await chunk in stream {
    print(chunk.text, terminator: "")
}
let receipt = try await client.verifyResponse(stream)
print("\nVerified \(receipt.signatureKind) response")
```

The text you show while the stream runs is not verified yet. Mark it so, or
hold it back until `verifyResponse(_:)` returns.

Nothing is sent until the loop starts. The loop ends without an error only when the reply was
complete. Leaving the loop early drops the receipt. Cancelling the task cancels the request, and
the loop throws `CancellationError`. A stream can be iterated once.

## Verify System One decisions

Create a Gateway client with E2EE and OHTTP disabled. Send structured questions
with `client.systemOne(model:state:questions:)`, then call
`client.verifyResponse(decision)` before using `decision.answers`.

The [API reference](./api-reference.md#system-one) describes request
and result types. To try a complete application, run the
[decision example](../../examples/example-swift/Sources/gateway/systemone/SystemOne.swift).

## Messages API

Gateway clients support Messages creation as JSON or SSE. Leave model E2EE
disabled. OHTTP is available with Ed25519. Messages use Gateway receipts.

```swift
let message = try await client.messages.create(
    model: "anthropic/claude-haiku-4-5", maxTokens: 128, messages: [.user("Hello")])
_ = try await client.verifyResponse(message)
print(message.text)
```

For streaming, use `client.messages.stream(model:maxTokens:messages:)` and verify the stream after the loop.
Configure custom headers with `extraHeaders`, or with `headers` on the client.
See the [native example](../../examples/example-swift/Sources/gateway/messages/Messages.swift).

## Responses API

Gateway clients support Responses creation as JSON or SSE. Leave model E2EE
disabled. OHTTP is available with Ed25519. Responses use Gateway receipts.

```swift
let response = try await client.responses.create(
    model: "z-ai/glm-5.3-flash", input: "Reply with the word ok.", store: false)
let receipt = try await client.verifyResponse(response)
print(receipt.signatureKind, response.outputText)
```

Use `client.responses.stream(model:input:)` for SSE and verify the stream after the loop.
See the [native example](../../examples/example-swift/Sources/gateway/responses/Responses.swift).

## Configure verification and deployment policies

The default policy accepts `UpToDate`, `OutOfDate`, and `TDRelaunchAdvised` TCB
statuses, rejects debug quotes, and verifies GPU evidence when present. Require
stricter status and GPU policies on the client:

```swift
let client = try InferenceClient(
    apiKey: apiKey,
    acceptedTCBStatuses: [.upToDate],
    requireGPUEvidence: true
)
```

`gatewayAcceptedTCBStatuses` does the same for the Gateway.

Use `deploymentPolicy` for model-aware admission. For example, this client
checks every configured image repository against your build policies before prompts are sent:

```swift
let provenance = ImageProvenanceVerifier()
let policies = [
    "nearaidev/vllm-proxy-rs": ImageProvenancePolicy(
        repository: "nearai/inference-proxy", workflow: ".github/workflows/build.yml"),
]
let client = try InferenceClient(
    apiKey: apiKey,
    deploymentPolicy: { model, deployment in
        try await provenance.verifyDeploymentImageProvenance(
            appCompose: deployment.appCompose, policies: policies)
    }
)
```

Supply nonempty policies keyed by image repository, specifying the trusted GitHub repository,
workflow, and source constraints. Use `commit` to pin reviewed source. Every reference to a listed
image must have a literal SHA-256 digest. Other images are not verified.

`deploymentPolicy` runs for model deployments and receives the model name. For a check of the
Gateway's own deployment, pass `gatewayDeploymentVerifier`, which receives the deployment alone.
`modelDeploymentVerifier` runs before `deploymentPolicy`. If both are configured, both must pass.

These checks prove who built the images that a measured deployment names. They say nothing about
what the images do.

### What image provenance reads

The SDK's Sigstore verifier accepts the shape of GitHub's artifact attestations on
Sigstore's public instance today and refuses every other shape. It trusts the Sigstore root
pinned in the SDK and downloads a newer one only if you ask for it, below. Without that, new attestations fail when Sigstore adds a key,
until you pass a current root as `ProvenanceOptions(trustedRoot:)` or update the SDK.
Older attestations keep verifying. The other direction matters more: a key or an authority that Sigstore
withdraws stays trusted here, and what it signed keeps verifying, until you pass a newer root or
update the SDK. Nothing warns that the pinned root is old. It is the root upstream pinned at the
commit in [workbench/UPSTREAM.md](../../workbench/UPSTREAM.md), with two transparency logs (Rekor v1 and v2), one timestamp authority, one current certificate authority
and one current certificate transparency log, none with an end date. Compose files are read by a YAML library, as upstream's; a file that Docker or upstream could read differently is refused.
[The exact rules](../../workbench/docs/HIGH_LEVEL_DESIGN.md#29-phase-6-as-built-image-provenance-and-the-sigstore-set)

**To use Sigstore's current keys**, make one `SigstoreRootUpdates(store: store, transport: URLSessionTransport())` for the process, with a
`SigstoreRootStore` over a file of your app, and set it as `SDKEnvironment.sigstoreRootUpdates`. The SDK then asks `tuf-repo-cdn.sigstore.dev`, one more host
for your app's list, at most once a week when it is about to check a build proof, once a day while that fails, and a check waits at most
eight seconds for it. When nobody can be reached it goes on with the newest root it has: `isTrustedRootStale` of the result says that nobody has
confirmed that one for a week or more. near.ai's Go SDK refuses there. `isTrustedRootStoreFailing` says that your store fails: then nothing
is asked and the root stays as it is. Sigstore's server can see the IP address, the time, and which root version the phone has, not what is checked.

Requests go to `https://api.github.com`, with an optional `gitHubToken`. Don't ship a GitHub token in
an app: set `gitHubAPIURL` to a GitHub-compatible endpoint on your backend instead. The SDK then
never sends a token. It appends `/repos/{owner}/{repo}/attestations/{digest}?per_page=100` and
`/repos/{owner}/{repo}/contents/{file}?ref={commit}`. Your endpoint must preserve GitHub's
status codes, `Link` header, and response bodies.

## Images deployed by Compose Manager

A model's measured `appCompose` can describe its launcher rather than the containers started later.
Use a model deployment verifier to require authenticated deployment actions and
published-image provenance. The Compose file and the manager have independent policies:

```swift
let provenance = ImageProvenanceVerifier()
let modelImages = [
    "nearaidev/vllm-proxy-rs": ImageProvenancePolicy(
        repository: "nearai/inference-proxy", workflow: ".github/workflows/build.yml"),
]
let managerImage = ComposeManagerImagePolicy(
    imageRepository: "nearaidev/compose-manager",
    build: ImageProvenancePolicy(
        repository: "nearai/compose-manager", workflow: ".github/workflows/build.yml"))
let client = try InferenceClient(
    apiKey: apiKey,
    modelDeploymentVerifier: { deployment in
        try await provenance.verifyComposeManagerDeploymentImageProvenance(
            deployment: deployment, policies: modelImages, composeManagerImagePolicy: managerImage)
    }
)
```

This checks container image builds recorded by Compose Manager, and requires that evidence in every
model report. Set source commit or ref pins to restrict accepted builds. See the
[API reference](./api-reference.md#image-build-provenance) for file selection and GitHub access options.

## Connect through an application proxy

An API key inside an app can be extracted from it. A proxy lets your backend keep the NEAR AI
API key while users' devices verify evidence and encrypt prompts.

Set `baseURL` to your backend's API endpoint and `headers` to the credentials it accepts:

```swift
let client = try InferenceClient(
    e2ee: true,
    baseURL: URL(string: "https://api.example.com/v1")!,
    headers: ["Authorization": "Bearer \(userToken)"],
    tlsBinding: false
)
```

`tlsBinding: false` is needed because the observed certificate belongs to the proxy. The Gateway's
report is still verified, but nothing ties it to your connection and nothing is pinned.
Keep `e2ee` on, so that the proxy can't read or change the prompt.

The proxy must forward `/v1/model/{model}`, `/v1/attestation/report`,
`/v1/chat/completions`, `/v1/responses`, `/v1/messages`, and `/v1/signature/{id}`, and for System One
`POST /v1/systemone` with its `X-Generation-Id` response header. Preserve the URL-encoded model and
completion IDs, the request and response bodies, and the encryption headers. The proxy
authenticates the user and supplies its upstream NEAR AI credential. The request for the Gateway's
report carries no `Authorization`, `Api-Key` or `X-Api-Key`, so the proxy must answer it without one.

## Configure attestation service URLs

The built-in verifiers use these defaults:

| Service | URL |
| --- | --- |
| PCCS base | `https://api.trustedservices.intel.com` |
| AMD KDS base | `https://kdsintf.amd.com` |
| NRAS evidence | `https://nras.attestation.nvidia.com/v3/attest/gpu` |
| NVIDIA signing keys | `https://nras.attestation.nvidia.com/.well-known/jwks.json` |

The built-in verifiers reuse verified Intel DCAP collateral, AMD KDS collateral
and NVIDIA signing keys for up to 30 seconds per service URL, including custom
URLs. They verify every report and submit each GPU payload to NRAS once. If
the signing keys expire while waiting for the verdict or lack its key ID, the
SDK refreshes them once without resubmitting the payload. Caller-supplied
collateral bypasses these downloads and caches.

For Intel PCCS and AMD KDS, include any proxy path prefix in the base URL
and omit query strings and fragments. Set `nrasURL` to the full NRAS POST URL. The SDK still
fetches signing keys from NVIDIA unless you set `jwksURL` to a trusted key endpoint.

```swift
let cpu = CPUVerifiers(
    intel: .default(pccsURL: URL(string: "https://attestation.example.com/pccs")),
    amd: .default(kdsURL: URL(string: "https://attestation.example.com/kds"))
)
let gpu = GPUVerifiers(
    nvidia: .default(
        nrasURL: URL(string: "https://attestation.example.com/nras/v3/attest/gpu"),
        jwksURL: URL(string: "https://attestation.example.com/nras/.well-known/jwks.json"))
)
let client = try InferenceClient(apiKey: apiKey, cpu: cpu, gpu: gpu, gatewayCPU: cpu)
```

The functions of `AttestationVerifier` take `cpu` and `gpu` as well. With an `SDKEnvironment` of your own, pass it to
each `default` too.

### Hosts the SDK contacts

With nothing configured, the SDK sends requests to `cloud-api.near.ai`, `kdsintf.amd.com`,
`api.trustedservices.intel.com`, `certificates.trustedservices.intel.com` and
`nras.attestation.nvidia.com`, and for image provenance to `api.github.com`. `NearAIHosts` also lists
`github.com` and `raw.githubusercontent.com`, which nothing asks today. With `sigstoreRootUpdates` set, one more:
`tuf-repo-cdn.sigstore.dev`. The SDK has no analytics.
Its requests don't name your app, the device, or its languages.

### AMD model reports

A model report can contain either Intel TDX or AMD SEV-SNP evidence.
For AMD, check `runtimeMeasurements.snpLaunchMeasurement` in your deployment policy.
The SDK leaves the OS image hash unset.

The built-in verifier fetches the revocation list and any missing certificates
from AMD KDS. Concurrent checks share downloads for the same URL.
On HTTP 429, it waits for the delay in
`Retry-After`, or 10 seconds if the header is unavailable. It retries once if
the wait fits within the original 15-second timeout. After that the SDK leaves the URL alone for as
long as the service asked, up to an hour. Checks that need it fail at once with
`details["reason"]` set to `busy`.

## Encryption and TLS binding

Chat E2EE uses v4 to encrypt the full request and response payloads. The model name and stream flag remain visible for routing.
Set `e2eeVersion: .v3` to use v3 field encryption.
[Wire protocol](https://github.com/nearai/inference-proxy/blob/main/docs/e2ee.md)

v3 protects less. It encrypts message content, reasoning, names, refusals, audio data, and tool
names, descriptions, parameters and arguments. Roles, the number and order of messages, sampling settings, tool-call
IDs, `usage` and `finish_reason` stay readable, and whoever carries the request can change them.
With v3, only the verified receipt authenticates the exchange.

Enable `ohttp: true` to encrypt encapsulated requests and responses to the Gateway. `Authorization` and configured forwarded headers remain on
the outer HTTP request, so the relay reads the API key. OHTTP requires Ed25519 and can be combined with E2EE. See the
[encryption reference](./api-reference.md#encryption-and-transport) for standalone transport helpers.

Gateway requests use attested TLS pinning by default. A pinned request goes over
Network.framework on a connection of its own, and the SDK compares the server's key inside the TLS
handshake, before any byte of the request is written. The first requests for evidence use `URLSession`.
To supply a transport of your own, pass `SDKEnvironment(transport:)`, and run `TransportConformance` from
`NearAIInferenceSDKTestSupport` against it in your tests.

If your app also links another copy of libsecp256k1, use the same `swift-secp256k1` package for both.
Two copies in one binary clash.

## Manual verification

For applications that own HTTP requests, use the standalone APIs in this order:

1. Create an `AttestationClient` and fetch Gateway evidence with a fresh binding.
2. Authenticate the report with `verifyGatewayAttestation`.
3. Build a `PinnedTransport` with the verified Gateway fingerprint. Use it for Chat and as the
   transport of the client that fetches model evidence and signatures.
4. Check the model metadata. If it supports NEAR model attestation, require at
   least one report and verify every report with `verifyModelAttestation`.
5. If encrypting manually, pass a verified model key to `PreparedE2EEChatRequest`.
   Retain the exact encrypted request and response bytes before decrypting.
6. Fetch the completion signature and verify its kind with `verifyModelResponse`
   or `verifyGatewayResponse` on the corresponding verified attestation.

Steps 1 to 4 verify the Gateway, pin its key, and verify the model:

```swift
let verifier = AttestationVerifier()
let bootstrap = try AttestationClient(apiKey: apiKey)
let fetchedGateway = try await bootstrap.fetchGatewayAttestation(signingAlgorithm: .ed25519)
let gateway = try await verifier.verifyGatewayAttestation(
    fetchedGateway.attestation, binding: fetchedGateway.clientBinding)

// The fingerprint as verification returned it. Anything that is not 64 hex digits throws,
// a missing one too: there is no transport without a pin.
let http = try PinnedTransport(base: URLSessionTransport(), spkiFingerprint: gateway.spkiFingerprint ?? "")
let api = try AttestationClient(apiKey: apiKey, environment: SDKEnvironment(transport: http))

var models: [VerifiedAttestation] = []
// This example permits Gateway-only verification. If your application requires
// model attestation, throw when this check is false.
if try await api.fetchModelMetadata(model: model).supportsNearModelAttestation {
    let fetched = try await api.fetchModelAttestations(model: model, signingAlgorithm: .ed25519)
    if fetched.attestations.isEmpty { throw NearAIError(.policyModelAttestationRequired) }
    for report in fetched.attestations {
        models.append(try await verifier.verifyModelAttestation(report, binding: fetched.clientBinding))
    }
}
```

Steps 5 and 6 encrypt to a verified model key, send, and check the receipt:

```swift
guard let selected = models.first(where: { $0.signingPublicKey != nil }) else {
    throw NearAIError(.e2eeModelPublicKeyRequired)
}
let body: JSONNode = ["model": .string(model), "messages": [["role": "user", "content": "Hello!"]]]
let prepared = try PreparedE2EEChatRequest(
    request: TransportRequest(
        method: "POST",
        url: URL(string: "https://cloud-api.near.ai/v1/chat/completions")!,
        headers: ["Authorization": "Bearer \(apiKey)", "Content-Type": "application/json"],
        body: body.data(),
        timeout: .seconds(120),
        purpose: .inference
    ),
    key: selected.e2eeModelKey()
)
let response = try await http.send(prepared.request)
guard response.status == 200 else { throw NearAIError(.apiHTTPStatus) }
let plaintext = try JSONNode(data: prepared.decryptJSON(response.body))

let signature = try await api.fetchCompletionSignature(
    id: plaintext["id"]?.stringValue ?? "", signingAlgorithm: .ed25519)
let sent = prepared.request.body ?? Data()
if signature.kind == .providerTEE {
    try selected.verifyModelResponse(request: sent, response: response.body, signature: signature)
} else {
    try gateway.verifyGatewayResponse(request: sent, response: response.body, signature: signature)
}
```

Keep the exact encrypted request and response bytes for signature verification.
See the [bare example](../../examples/example-swift/Sources/gateway/chat-completions-bare/ChatCompletionsBare.swift) for the complete flow with streaming.

`provider_tee` receipts verify a model signature; `gateway` receipts verify a
Gateway signature over the request and response bytes.

## Retention and lifecycle

Keep one `InferenceClient` for the life of the app and share it between tasks. It is `Sendable`,
and callers that ask for one model at the same time share one verification. Call
`await client.close()` when you no longer need it: it cancels what is running and forgets every
session and captured response.

Set `attestationTTL` to control deployment verification reuse; `.zero`
verifies every request. Verify responses before `responseTTL` expires.
Both default to one hour. Request and response bytes are kept in memory only, until the
response is verified or expires.

If the Gateway's TLS key changes, requests fail with `binding.spki_fingerprint_mismatch` until the
session expires. Call `verify(model:forceRefresh:)` with `true` to verify the new key at once.

Keep Intel's and AMD's public documents between launches, so that the first check needs fewer downloads and an
outage of their servers is no outage of yours, in a transport of your own: the SDK asks for each document through
`SDKEnvironment.transport` and verifies whatever it is given, every time, down to the document's own end date. The SDK itself writes
nothing. A transport that keeps documents owes four things:

- write a document only after a verification with it succeeded;
- after a refusal, remove what was kept and ask again, unless the evidence itself was refused;
- ask again after about an hour, because a revocation published since is not seen until then;
- never keep NVIDIA's signing keys: nothing signs them, so a changed copy could make a forged verdict pass.

The suite tests time with an injected clock. What happens when the system suspends the app in the
middle of a stream has not been tested.

## Signature lookup access and retries

**A bearer credential is required for the Gateway signature API.** Configure
`apiKey`, or supply an `Authorization` header through `headers` while leaving the API key unset.
A configured API key takes precedence over the supplied header.

For workspace-scoped lookup, use a key from the organization and workspace that
created the completion. A different key in that same workspace is sufficient.
When inference and attestation use separate clients, configure credentials on both.

A signature HTTP 404 can mean that the signature is not ready, the ID is unknown,
the caller is outside its owning workspace, or the stored signature has no owner
metadata. The SDK can't tell these apart. It marks the error retryable, which permits another
attempt and does not promise success. Signature fetch methods make one request per call.
Bound your retries by both attempt count and a deadline. Do not repeat inference to recover a
missing receipt.

## Handle errors

```swift
do {
    let completion = try await client.chat.completions.create(model: model, messages: [.user("Hello!")])
    _ = try await client.verifyResponse(completion)
} catch let error as NearAIError where error.verifierFailure != nil
    || [.verifierEngineUnavailable, .quoteCollateralUnavailable, .gpuNRASRequestFailed].contains(error.code)
{
    print("Not verified: a service or the verifier gave no answer.", error.code)
} catch let error as NearAIError {
    print(error.code, error.isRetryable, error.details)
} catch is CancellationError {
    print("Request canceled")
}
```

The first case separates "nobody could check this" from "this was checked and refused". Neither is
verified. A call returns a value only when every check passed.

A server that can't be connected to within 15 seconds fails the request with `api.transport_failed` and
`details["reason"]` `connect_timeout`: nothing was sent. The request's own `timeout` is the wait for the answer.

A wrong device clock makes honest evidence fail, because certificates and verdicts have dates. For NVIDIA's
verdict, `details["reason"]` then says `not_yet_valid` or `expired`.

If signature retrieval fails transiently, retry `verifyResponse(_:)` for the existing completion.
