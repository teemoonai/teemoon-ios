# SDK tests

Run `swift test` in the repository root (Swift 6.4 or later) or `./gradlew :verifier:test :sigstore:test :sdk:test :okhttp:test` in
`kotlin/` (JDK 17 or later, node 22 or later). Neither sends anything to a live service.

| Behavior | Swift | Kotlin |
| --- | --- | --- |
| Chat JSON and SSE receipts | [Offline](swift/Tests/NearAIInferenceSDKTests/InferenceClientTests.swift) · [Live](swift/e2e/GatewayTests.swift) | [Offline](kotlin/sdk/src/test/kotlin/ai/teemoon/nearai/InferenceClientTest.kt) · [Live](kotlin/e2e/GatewayTest.kt) |
| Default E2EE v4 request header | [Offline](swift/Tests/NearAIInferenceSDKTests/E2EERequestTests.swift) | [Offline](kotlin/sdk/src/test/kotlin/ai/teemoon/nearai/E2eeRequestTest.kt) |
| Responses JSON and SSE receipts | [Offline](swift/Tests/NearAIInferenceSDKTests/ResponsesTests.swift) | [Offline](kotlin/sdk/src/test/kotlin/ai/teemoon/nearai/ResponsesTest.kt) |
| Messages JSON and SSE receipts | [Offline](swift/Tests/NearAIInferenceSDKTests/MessagesTests.swift) | [Offline](kotlin/sdk/src/test/kotlin/ai/teemoon/nearai/MessagesTest.kt) |
| System One decisions and receipts | [Offline](swift/Tests/NearAIInferenceSDKTests/SystemOneTests.swift) | [Offline](kotlin/sdk/src/test/kotlin/ai/teemoon/nearai/SystemOneTest.kt) |
| Receipt signer mismatch | [Offline](swift/Tests/NearAIInferenceSDKTests/ResponseSignatureTests.swift) | [Offline](kotlin/sdk/src/test/kotlin/ai/teemoon/nearai/ResponseSignatureTest.kt) |
| Inference retries | [Offline](swift/Tests/NearAIInferenceSDKTests/InferenceRetryTests.swift) | [Offline](kotlin/sdk/src/test/kotlin/ai/teemoon/nearai/InferenceRetryTest.kt) |
| Caller-supplied AMD SEV-SNP collateral | [Offline](swift/Tests/NearAIInferenceSDKTests/SNPCollateralTests.swift) | [Offline](kotlin/sdk/src/test/kotlin/ai/teemoon/nearai/SnpCollateralTest.kt) |

Upstream's row "System One compatibility" is about older names its SDKs still offer. These two have none of them.

## The rest

| Behavior | Swift | Kotlin |
| --- | --- | --- |
| SSE records and how a stream ends | [Offline](swift/Tests/NearAIInferenceSDKTests/StreamTests.swift) | [Offline](kotlin/sdk/src/test/kotlin/ai/teemoon/nearai/StreamTest.kt) |
| E2EE v3 | [Offline](swift/Tests/NearAIInferenceSDKTests/E2EEV3Tests.swift) | [Offline](kotlin/sdk/src/test/kotlin/ai/teemoon/nearai/E2eeV3Test.kt) |
| E2EE v4 | [Offline](swift/Tests/NearAIInferenceSDKTests/E2EEV4Tests.swift) | [Offline](kotlin/sdk/src/test/kotlin/ai/teemoon/nearai/E2eeV4Test.kt) |
| Ephemeral model keys | [Offline](swift/Tests/NearAIInferenceSDKTests/EphemeralModelKeyTests.swift) · [Live](swift/e2e/GatewayTests.swift) | [Offline](kotlin/sdk/src/test/kotlin/ai/teemoon/nearai/EphemeralModelKeyTest.kt) · [Live](kotlin/e2e/GatewayTest.kt) |
| Fetching reports | [Offline](swift/Tests/NearAIInferenceSDKTests/CloudAPITests.swift) | [Offline](kotlin/sdk/src/test/kotlin/ai/teemoon/nearai/CloudApiTest.kt) |
| Gateway attestation | [Offline](swift/Tests/NearAIInferenceSDKTests/GatewayAttestationTests.swift) | [Offline](kotlin/sdk/src/test/kotlin/ai/teemoon/nearai/GatewayAttestationTest.kt) |
| Model attestation | [Offline](swift/Tests/NearAIInferenceSDKTests/ModelAttestationTests.swift) | [Offline](kotlin/sdk/src/test/kotlin/ai/teemoon/nearai/ModelAttestationTest.kt) |
| Compose Manager evidence | [Offline](swift/Tests/NearAIInferenceSDKTests/ComposeManagerTests.swift) | [Offline](kotlin/sdk/src/test/kotlin/ai/teemoon/nearai/ComposeManagerTest.kt) |
| Intel quotes and collateral | [Offline](swift/Tests/NearAIInferenceSDKTests/QuoteVerifierTests.swift) | [Offline](kotlin/sdk/src/test/kotlin/ai/teemoon/nearai/QuoteVerifierTest.kt) |
| NVIDIA verdicts | [Offline](swift/Tests/NearAIInferenceSDKTests/GPUTests.swift) | [Offline](kotlin/sdk/src/test/kotlin/ai/teemoon/nearai/GpuTest.kt) |
| An app's own verifiers | [Offline](swift/Tests/NearAIInferenceSDKTests/VerifierCompatibilityTests.swift) | [Offline](kotlin/sdk/src/test/kotlin/ai/teemoon/nearai/VerifierCompatibilityTest.kt) |
| Image provenance | [Offline](swift/Tests/NearAIInferenceSDKTests/ProvenanceTests.swift) | [Offline](kotlin/sdk/src/test/kotlin/ai/teemoon/nearai/ProvenanceTest.kt) |
| Sigstore's keys, updated | [Offline](swift/Tests/NearAIInferenceSDKTests/SigstoreTests.swift) · [Live](swift/e2e/SigstoreTests.swift) | [Offline](kotlin/sdk/src/test/kotlin/ai/teemoon/nearai/SigstoreTest.kt) · [Live](kotlin/e2e/SigstoreTest.kt) |
| What a verification remembers | [Offline](swift/Tests/NearAIInferenceSDKTests/VerifiedCacheTests.swift) | [Offline](kotlin/sdk/src/test/kotlin/ai/teemoon/nearai/VerifiedCacheTest.kt) |
| OHTTP | [Offline](swift/Tests/NearAIInferenceSDKTests/OHTTPTests.swift) | [Offline](kotlin/sdk/src/test/kotlin/ai/teemoon/nearai/OhttpTest.kt) |
| The gateway's OHTTP keys | [Offline](swift/Tests/NearAIInferenceSDKTests/OHTTPAttestationTests.swift) | [Offline](kotlin/sdk/src/test/kotlin/ai/teemoon/nearai/OhttpAttestationTest.kt) |
| Pinned TLS | [Offline](swift/Tests/NearAIInferenceSDKTests/PinnedTLSTests.swift) · [Offline, Apple only](swift/Tests/NearAIInferenceSDKTests/PinnedConnectionTests.swift) | [Offline](kotlin/sdk/src/test/kotlin/ai/teemoon/nearai/PinnedTlsTest.kt) |
| The default transport | [Offline](swift/Tests/NearAIInferenceSDKTests/HTTPTransportTests.swift) | [Offline](kotlin/sdk/src/test/kotlin/ai/teemoon/nearai/HttpTransportTest.kt) · [OkHttp](kotlin/okhttp/src/test/kotlin/ai/teemoon/nearai/okhttp/OkHttpTransportTest.kt) · [Device](kotlin/android/src/androidTest/java/ai/teemoon/nearai/conformance/UrlConnectionTransportConformanceTest.java) |
| Errors | [Offline](swift/Tests/NearAIInferenceSDKTests/ErrorTests.swift) | [Offline](kotlin/sdk/src/test/kotlin/ai/teemoon/nearai/ErrorTest.kt) |
| Cryptographic primitives | [Offline](swift/Tests/NearAIInferenceSDKTests/CryptoTests.swift) | [Offline](kotlin/sdk/src/test/kotlin/ai/teemoon/nearai/CryptoTest.kt) |
| JSON as Go's encoder writes it | [Offline](swift/Tests/NearAIInferenceSDKTests/GoJSONTests.swift) | [Offline](kotlin/sdk/src/test/kotlin/ai/teemoon/nearai/GoJsonTest.kt) |
| The public surface, and the guides' code | [Offline](swift/Tests/NearAIVerifierTests/PublicSurfaceTests.swift) | [SDK](kotlin/sdk/src/test/kotlin/ai/teemoon/nearai/PublicSurfaceTest.kt) · [Verifier](kotlin/verifier/src/test/kotlin/ai/teemoon/nearai/verifier/PublicSurfaceTest.kt) · [From Java](kotlin/verifier/src/test/java/ai/teemoon/nearai/verifier/javaclient/VerifierFromJavaTest.java) |
| The verifier modules' engine | [Offline](swift/Tests/NearAIVerifierTests/VerifierEngineTests.swift) | [Offline](kotlin/verifier/src/test/kotlin/ai/teemoon/nearai/verifier/VerifierEngineTest.kt) · [Sandbox](kotlin/verifier/src/test/kotlin/ai/teemoon/nearai/verifier/JsSandboxEngineTest.kt) · [Device](kotlin/android/src/androidTest/java/ai/teemoon/nearai/verifier/android/AndroidVerifierEngineTest.java) |
| AMD SEV-SNP reports | [Offline](swift/Tests/NearAIVerifierTests/SNPTests.swift) | [Offline](kotlin/verifier/src/test/kotlin/ai/teemoon/nearai/verifier/SnpTest.kt) |
| Intel TDX quotes | [Offline](swift/Tests/NearAIVerifierTests/DCAPTests.swift) | [Offline](kotlin/verifier/src/test/kotlin/ai/teemoon/nearai/verifier/DcapTest.kt) |
| Sigstore bundles | [Offline](swift/Packages/SigstoreBundleVerification/Tests/SigstoreBundleVerificationTests/BundleVerifierTests.swift) | [Offline](kotlin/sigstore/src/test/kotlin/ai/teemoon/sigstore/BundleVerifierTest.kt) |
| Sigstore's trusted root | [Offline](swift/Packages/SigstoreBundleVerification/Tests/SigstoreBundleVerificationTests/TrustedRootTests.swift) | [Offline](kotlin/sigstore/src/test/kotlin/ai/teemoon/sigstore/TrustedRootTest.kt) |
| The Sigstore guide's code | [Offline](swift/Packages/SigstoreBundleVerification/Tests/SigstoreBundleVerificationTests/ReadmeExamples.swift) | [Offline](kotlin/sigstore/src/test/kotlin/ai/teemoon/sigstore/ReadmeExamplesTest.kt) |

Both languages read the same fixtures: `test-fixtures/`, `verifier-fixtures/` and the cases in
`verifier-fixtures/high-level/cases/`. Each folder of tests has its own support files (`Fixtures`, `Support`).

## Live tests

They are off without their variable, so no other run sends a request.

| Test | Variables | What it sends |
| --- | --- | --- |
| Gateway | `NEARAI_LIVE=1`, `NEARAI_API_KEY`; optionally `NEARAI_BASE_URL`, `NEARAI_EPHEMERAL_MODEL` | Billable Chat requests with ephemeral model keys and E2EE v4, complete and streamed, for each signing algorithm and over OHTTP |
| Sigstore | `SIGSTORE_LIVE=1` | One update of Sigstore's keys. The second round shows that a kept root needs no request |

```sh
swift test --filter NearAIInferenceSDKE2ETests
```

```sh
cd kotlin
./gradlew :sdk:test --tests '*LiveEphemeralKeyTest' --tests '*SigstoreLiveTest' --rerun
```

## Tests on a device

`./gradlew :android:connectedDebugAndroidTest` in `kotlin/` runs the real sandbox engine and the platform's own HTTPS on a phone
or an emulator; [make the test keys](ci/make-conformance-keys.sh) first. The `Android conformance` workflow does it on two emulators.
