# NearAITrust

The one place teemoon meets near.ai's SDK (`Vendor/nearai-inference-sdk-mobile`; its verifier modules
`snp-tdx-verifier.wasm` and `dcap.wasm` are pinned by SHA-256 and run in WasmKit). The hardware checks are near.ai's
code; teemoon's extra checks stay teemoon's and run on the same bytes.

- `NearAIModules.shared` loads both modules once, each call under the SDK's `VerifierLimits.mobile` (15 s). A load or pin failure is
  kept, and every verdict that needs them fails closed.
- `NearAIWorker` runs teemoon's own module calls on their own queue, four at a time as the SDK does, off Swift's cooperative pool.
- A failure of this phone's run (load, pin, limit, cancellation, trap, unreadable output) is "couldn't check here": no
  send, and nobody else is blamed. A refusal of the evidence is evidence.
- `DeploymentChain`: prepare → hardware → verify_deployment, for one SEV-SNP report by itself. Each step takes the value
  the step before produced; anything else is `.mispaired`.

`swift test -c release --enable-testable-imports` here runs on macOS and Linux (Swift 6.3); CI runs it so.
A debug `swift test` runs WasmKit unoptimized and its verifies end `deadlineExceeded`: never raise
`VerifierLimits.mobile` to make one pass.

## The adapter over the whole SDK

`NearServices` (`NearSDK.swift`) is the one environment: the transport on the app's own network rules, over it the documents
the app keeps (`KeptDocuments`, in `nearai-kept-documents`, left out of backups), `maxRetries` 0, NVIDIA's 120 s leeway. `NearSDK.outcome` says what
each of the SDK's error codes means to the send gate, on every leg; a code it does not know blocks.

| File | What |
| --- | --- |
| `NearQuoteCheck`, `NearAMDCheck`, `NearGPUCheck` | one quote, one SEV-SNP report, one NVIDIA answer by itself; the GPU evidence taken out of a listed report |
| `NearCPUCheck` | what the SDK's CPU verifiers returned inside a report's check, and teemoon's policy for a quote by itself |
| `NearReports` | fetch and verify the gateway's report and the model's list; who may see the key |
| `NearKept` | Intel's and AMD's documents between launches: when one is asked for again, when a copy stands in, what is written and removed |
| `NearSeal`, `NearWire`, `NearReceipt` | seal and open a chat, the pinned way out, a reply's signature |
| `BuildProof` | what one Sigstore bundle proves about an image, by the SDK's Sigstore package, under Sigstore's current keys or the root the SDK carries |
| `SigstoreKeys` | Sigstore's current keys, from `tuf-repo-cdn.sigstore.dev`: the only thing here that contacts Sigstore, and only when a proof is about to be checked. When to ask, how long a check waits and which root counts is the SDK's (`TrustedRootKeeper`) |
| `NearRetry` | what is asked again, and near.ai's own wait |

teemoon's policy types (`SNPEnclavePolicy`, `NearQuoteVerdict`) are what the app sees; it never imports the SDK.

## Where each check runs

| Check | Who |
| --- | --- |
| TDX quote signature, QE report and identity, PCK chain to Intel's root, Intel's documents, TCB evaluation, no debug TD | near.ai's SDK (`dcap.wasm`), at this phone's clock |
| Accepted TCB: up to date, out of date | `NearSDK.acceptedTCB`, passed to the SDK; the app's `DCAPTcbStatus.isAccepted` reads the same two |
| A quote carries its own PCK chain | teemoon, before any request |
| Advertised report_data, teemoon's parser against the module's fields, MRCONFIGID → compose | the app, kept beside the SDK's own |
| ARK pin, ASK, VCEK chain, report signature, chip and TCB binding, revocation | near.ai's SDK (`snp-tdx-verifier.wasm`) |
| The module reads the report teemoon reads, and names the AMD documents its fields name | `NearAMDCheck`, before AMD is asked and again on the verified claims |
| Guest policy, REPORT_DATA = key ‖ nonce, launch measurement from the image recipe, HOST_DATA → launch document → compose, firmware floor, `key_provider` "kms", one key service per list, the read-leg rule | `SNPEnclavePolicy` |
| The report's nonce, the compose hash, the key | near.ai's SDK; the app reads the same bytes again |
| The boot log: instance, KMS, guest image, compose file | near.ai's SDK for a report it verified, and the app refuses one whose own copy of the log says something else; the app, by the same rule, for the model's own host and for one it didn't. The key provider, and the unsigned fields against what was measured: the app |
| A compose manager of the model's own boot | near.ai's SDK, and the app beside it (`ActionLogBinding`), the model's own host included |
| NVIDIA's signed verdict | near.ai's SDK, 120 s leeway; whose nonce the evidence answers is the app's |

A document of AMD's that is missing, unreadable, foreign or stale is couldn't-check: it holds the send. A report that breaks
one of teemoon's rules is evidence even when only AMD's list is missing.

Debug builds of the app: every xcodebuild passes `NearAIVerifierOptimized.xcconfig` (this folder), which optimizes
WasmKit and the SDK only (`.github/scripts/check_verifier_wiring.py`).
