<p align="center">
  <img src="assets/icon.png" alt="teemoon" width="96" />
</p>

<h1 align="center">teemoon</h1>

<p align="center"><strong>private AI chat, your key.</strong></p>

<p align="center">
  <a href="https://apps.apple.com/app/id6762371161">App Store</a> · <a href="https://teemoon.ai">teemoon.ai</a> · <a href="CHANGELOG.md">changelog</a> · <a href="https://github.com/teemoonai/audits/tree/main/client/teemoon-ios">audit</a> · <a href="https://testflight.apple.com/join/WHZ9VPms">TestFlight</a> · <a href="https://github.com/teemoonai/teemoon-android">Android</a>
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-AGPL--3.0-666666?labelColor=333333" alt="AGPL-3.0 license" /></a>
  <a href="https://github.com/teemoonai/teemoon-ios/releases/latest"><img src="https://img.shields.io/github/v/release/teemoonai/teemoon-ios?label=release&labelColor=333333&color=666666" alt="latest release" /></a>
  <a href="https://github.com/teemoonai/audits/tree/main/client/teemoon-ios"><img src="https://img.shields.io/badge/audit-published-666666?labelColor=333333" alt="audits of each release" /></a>
  <img src="https://img.shields.io/badge/iPhone-iOS%2026%2B-666666?labelColor=333333" alt="iPhone, iOS 26 or later" />
</p>

<p align="center">
  <img src="assets/readme-private.png" width="200" alt="A chat on glm 5.3 flash on near.ai, end-to-end encrypted, in the mochi light theme: a photo of a filled tax form (made-up data) and the question “how much am I getting back, and what's my effective tax rate?”, answered with the refund and both effective rates worked out.">
  <img src="assets/readme-models.png" width="200" alt="The browse models sheet: qwen, moonshot, minimax and deepseek groups, each model with its input and output price and context length, and a search models field.">
  <img src="assets/readme-themes.png" width="200" alt="A chat in the mochi light theme, end-to-end encrypted on glm 5.3 flash, asking which is less sweet, a honeycrisp or a granny smith; the theme row is open above the composer with all 7 characters and mochi raised.">
  <img src="assets/readme-search.png" width="200" alt="A reply about rice left out, with the sources sheet open listing the NHS / Food Standards Agency and FoodKeeper.">
</p>

---

your key, any model — on the phone, a machine you own, or a cloud you pick. no account, no subscription, no teemoon server: your phone talks directly to the model you pick. keys live in the iOS Keychain; chats stay on the device (SwiftData, no iCloud).

## new in 1.3.1

- **near.ai's GLM 5.3 flash is no longer blocked.** nothing was wrong with the model: teemoon read an outdated copy of its enclave's log.

## new in 1.3.0

- **near.ai models on AMD hardware,** e.g. DeepSeek V4.1 Flash 1214 and Kimi K3.1 Pro. your phone checks their enclaves before it sends.
- **claude with your own Anthropic key,** through Anthropic's Messages API. it uses ordinary TLS.
- **add keys by pasting any text,** such as a whole `.env` file. teemoon finds the keys and each key's provider.
- **alpha: a layout for iPhone Duo.** it works, but expect rough edges.

1.3.1 needs iOS 26. older iPhones stay on 1.2.1.

full list: [`CHANGELOG.md`](CHANGELOG.md).

## features

- **three places to run a model** — Gemma 4 on the phone, offline, no key. ollama, LM Studio or llama.cpp on a computer you own. or your own key for near.ai, Grok, Fireworks, OpenRouter, Anthropic, NVIDIA, Brave Answers and other clouds. [where it runs →](#where-your-model-runs)
- **end-to-end encryption:** [architecture](https://teemoon.ai/architecture). before you send to a near.ai enclave model, your phone checks the Intel or AMD hardware it runs on, and its NVIDIA chips through NVIDIA's service. then it encrypts your message to the enclave's key. if the hardware or key check fails, nothing is sent. if one can't finish, teemoon blocks or asks first.
  <br>
  <a href="https://teemoon.ai/architecture"><picture><source media="(prefers-color-scheme: dark)" srcset="assets/architecture-dark.png"><img src="assets/architecture-light.png" width="100%" alt="iPhone (Swift), what each check rests on. The Intel and AMD reports are checked by near.ai's verifier, which carries its own cryptography and runs in WasmKit. The event log, NVIDIA token, pinned connection, build proofs and OHTTP rest on Apple's CryptoKit, with Security for TLS. Message encryption and receipts rest on CryptoKit, libsecp256k1 and three small pieces written by teemoon. OHTTP is in the SDK. The teemoon app doesn't use it."></picture></a>
  <br>
  we wrote the swift and kotlin pieces for the [near.ai inference sdk](https://github.com/nearai/inference-sdk).
  - other cloud providers, and near.ai models outside enclaves, use ordinary TLS. they can read your messages. the app labels them.
  - a model's enclaves share one key. teemoon can only check the enclaves near.ai lists.
  - [details](ATTESTATION.md)
- **audited every release** — each tagged commit is reviewed for any way your keys or messages could reach anyone but the provider you chose, and the page is published, findings included. it's teemoon's own AI-assisted review, not an outside firm. [audits →](https://github.com/teemoonai/audits/tree/main/client/teemoon-ios)
- **7 themes, light and dark** — each with its own colours, background pattern and a character on the composer. light mode can follow your phone.
- **background replies** — leave the app during a long cloud reply and it keeps going; iOS shows its progress and when it finishes (cloud models only, and iOS can still end it, which leaves the reply interrupted).
- **images** — library, paste, share sheet or camera. location and camera details are stripped; JPEG, PNG and GIF are decoded with the memory-safe Wuffs. on near.ai's attested models images are sealed with the text.
- **web search and chat search** — Brave's LLM Context API as a tool, with inline citations and a sources sheet. full-text search over your own chats, offline.
- **the request as sent** — a last-request view shows exactly what went over the wire. key-bearing headers are redacted on the copy path.
- **also** — no account, no subscription, no analytics; background model downloads that survive the app being closed and resume where they stopped; a model browser that reads context length, tool support and vision from each provider's catalog; stop a reply mid-stream, retry a failed message, and a notice when a server silently truncates the conversation to fit its context window. only on iOS: a Siri shortcut sends a question to the current model.
- **open source** — the whole client, AGPL-3.0. there's no backend to audit; the one part you can't check from here is the model server, and that's what the attestation code is for.

## install

[**download on the App Store**](https://apps.apple.com/app/id6762371161) — iPhone, iOS 26 or later. betas go out on [TestFlight](https://testflight.apple.com/join/WHZ9VPms). to build it yourself, see [building](#building).

## where your model runs

- **this phone** — Gemma 4 E2B/E4B via LiteRT-LM, tool calling included. no key,
  works offline, and nothing from a chat leaves the device unless you turn on web search (its queries go
  to Brave).
- **a computer you own** — ollama, LM Studio, or any OpenAI-compatible server
  (llama.cpp included). the app can even browse and download models onto your own
  ollama server.
- **a cloud you pick** — bring your own key for near.ai, Grok, Fireworks,
  OpenRouter, Anthropic (`api.anthropic.com`, over its own Messages API, plain TLS),
  NVIDIA, Brave Answers, and other OpenAI-compatible or `/v1/messages` providers.

## security

**end-to-end encryption is near.ai's end-to-end encrypted tier only. near.ai's third-party-attested and proxied models, and every other cloud provider, are plain TLS. the app labels this per row.** that's the honesty rule the project is built around: [`SECURITY.md`](SECURITY.md) treats copy that overstates what the code verifies as a security bug.

## what's in the tree

local Swift packages live in [`Packages/`](Packages), among them:

- `LiteRTLM` — Google's LiteRT-LM runtime, used for on-device inference
- `ModelBackend` — model execution and download plumbing
- `TDXQuoteVerifier` — hand-rolled Intel TDX quote parsing
- `SEVSNPVerifier` — AMD SEV-SNP report parsing and the per-enclave policy
  (see its [`POLICY.md`](Packages/SEVSNPVerifier/POLICY.md))
- `NearAITrust` — runs near.ai's own verifier modules (`dcap.wasm` and `snp-tdx-verifier.wasm`,
  copied unmodified from near.ai's inference SDK, and vendored with teemoon's port of near.ai's SDK around them in
  [`Vendor/nearai-inference-sdk-mobile`](Vendor/nearai-inference-sdk-mobile)) on the phone, in
  WasmKit, and binds each step's input to the step before; teemoon's policy runs after

remote dependencies are pinned in
`teemoon.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`. the notable ones are
[AnyLanguageModel](https://github.com/huggingface/AnyLanguageModel) (the `LanguageModel`
protocol teemoon conforms to), [swift-secp256k1](https://github.com/21-DOT-DEV/swift-secp256k1),
[WasmKit](https://github.com/swiftwasm/WasmKit) (runs near.ai's verifier modules),
[Yams](https://github.com/jpsim/Yams) (reads near.ai's Compose files, behind
[teemoon's own rules](tools/compose-trial/RULES.md), and for that port of near.ai's SDK) and
[swift-asn1](https://github.com/apple/swift-asn1) (reads Intel's certificates for the SDK).
[textual](https://github.com/gonzalezreal/textual) (Markdown rendering) is vendored at
`Vendor/textual`, not consumed by URL — see [`Vendor/textual/VENDORING.md`](Vendor/textual/VENDORING.md).

one transport per place:

| place | transport |
|---|---|
| this phone | `LiteRTTransport` — Gemma 4 E2B/E4B via LiteRT-LM |
| home, cloud | `HTTPTransport` over HTTPS/SSE; on near.ai's end-to-end encrypted tier the request is sealed and sent by teemoon's port of near.ai's SDK (`NearSeal`, `NearWire`) over a connection pinned to the gateway's attested TLS key |

`GenerationEngine` is transport-agnostic: the tool-calling loop, message
construction, and streaming behave identically whether a model runs on near.ai
or on the phone. output pacing is a `CADisplayLink` in the view layer; the model
layer publishes tokens unthrottled.

## building

requires Xcode 27 or newer, and **`git-lfs` installed before you clone**. no API keys are
needed to build or to run the test suite.

```
brew install git-lfs && git lfs install
git clone https://github.com/teemoonai/teemoon-ios.git
cd teemoon-ios
open teemoon.xcodeproj
```

LFS is not optional, on any platform. `Packages/LiteRTLM/artifacts/` holds a repackaged macOS
xcframework (145 MB) that `Package.swift` references by path, and SwiftPM validates that path
when the manifest loads. clone without LFS and you get a text pointer instead of the binary,
the package fails to resolve at all, and the iOS build goes down with it. see
[`Packages/LiteRTLM/VENDORING.md`](Packages/LiteRTLM/VENDORING.md) for what the artifact is,
why it has to be repackaged, and how to reproduce it.

select the `teemoon` scheme and an iOS 27 simulator. the first build resolves Swift packages,
so it needs network. the app target is iOS 26 or later; the test targets are iOS 26.4+, and any
simulator runtime at or above that runs the suite. the app target builds for iPhone only.

## testing

```
xcodebuild test -project teemoon.xcodeproj -scheme teemoon \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -xcconfig Packages/NearAITrust/NearAIVerifierOptimized.xcconfig \
  -only-testing:teemoonTests
```

every Debug build passes that xcconfig: it optimizes WasmKit and the port of near.ai's SDK only, which
unoptimized run the attestation verifier past its 15 s deadline. package targets read no project
build setting, so it cannot live in the project. in Xcode itself, quit Xcode, run
`launchctl setenv XCODE_XCCONFIG_FILE "$PWD/Packages/NearAITrust/NearAIVerifierOptimized.xcconfig"`
from the repo, and reopen it (until logout).

the unit suite is offline: no keys, no network. engine tests drive the real production path
through a stub `URLProtocol` — streaming, the tool loop, E2EE seal/decrypt round-trips,
decrypt failure, and HTTP error draining.

`NearAIBenchmarkTests` and `GLM5BraveSearchTests` hit live paid services and are permanently
`.disabled`. to run them, remove the trait locally and supply `NEAR_AI_API_KEY` /
`BRAVE_API_KEY` as environment variables or in `~/.NEAR_AI_API_KEY` / `~/.BRAVE_API_KEY`.
note that `ProviderSmokeTests`, `ProductLiveEndpointTests`, and `GroundingLiveTests`
self-activate when those key files exist — if you have e.g. `~/.NEAR_AI_API_KEY` present,
running the full suite makes real (possibly paid) network requests. to keep a run offline,
remove/rename the key files, or skip those suites the way CI does (the `-skip-testing:`
list in `.github/workflows/test.yml`).

`teemoonUITests` includes a screenshot suite used to generate App Store captures.

## layout

```
teemoon/App/            app entry, intents, platform glue
teemoon/Chat/           SwiftData models, chat view model
teemoon/Inference/      generation loop, transports, SSE parsing, tools
teemoon/Confidential/   attestation, quote verification, E2EE
teemoon/Providers/      provider presets, catalogs, config, keychain
teemoon/Presentation/   provider presentation for the Where UI
teemoon/Settings/       appearance and app settings
teemoon/Support/        hang reporter, background work
teemoon/Views/          SwiftUI views (Chat/, Onboarding/, Settings/, Where/)
teemoonTests/           offline unit tests
teemoonUITests/         UI and screenshot tests
Packages/               local Swift packages
Vendor/                 vendored third-party packages
```

the conversation store (`teemoon/Chat/`, SwiftData) is versioned via `SchemaVersioning.swift`:
every schema change is an explicit migration stage, and a failed store open never deletes data —
the app runs in-memory for that session, says so, and leaves the file untouched on disk.

## documentation

this repository publishes the code. the project's internal design documents — architecture,
attestation flow, data model, the design system — are not part of the published tree; a code
comment that cites a bare section number (§N) is citing one of them.

what does ship, and is meant to stand on its own:

- **changes per release** — [`CHANGELOG.md`](CHANGELOG.md), with the full 1.1.0 detail in [`docs/releases/1.1.0.md`](docs/releases/1.1.0.md).
- **attestation and what it proves** — [`ATTESTATION.md`](ATTESTATION.md), including
  [what this does not prove](ATTESTATION.md#what-this-does-not-prove).
- **per-model source audits** — the [teemoonai/audits](https://github.com/teemoonai/audits)
  repo: plaintext-exfiltration reviews keyed to exact attested identities.
- **vendoring** — [`Vendor/textual/VENDORING.md`](Vendor/textual/VENDORING.md) and
  [`Packages/LiteRTLM/VENDORING.md`](Packages/LiteRTLM/VENDORING.md): why each is an in-tree
  copy, every delta from upstream, and how to bump one without losing a patch.
- **contributing** — [`CONTRIBUTING.md`](CONTRIBUTING.md).
- **security policy** — [`SECURITY.md`](SECURITY.md).
- **third-party attributions** — [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).

beyond that, the source is the documentation: the attestation and E2EE files in
`teemoon/Confidential/` carry their protocol notes and trust-model caveats in file headers.

## contributing

bug reports and pull requests are welcome. fixes should come with a regression test, and the
unit suite must stay offline and green.

copy that overstates what the code verifies is treated as a bug of the same severity as a
missing check. if you change anything on the attestation or E2EE path, the claims in the UI
have to move with it.

teemoon is AGPL-3.0 and is also distributed through the App Store by the copyright holder, so
external contributions may require a CLA before they can be merged. open an issue before
writing anything substantial.

security issues: please don't open a public issue — use
[private vulnerability reporting](https://github.com/teemoonai/teemoon-ios/security/advisories/new).

## cryptography notice

this distribution includes cryptographic software. the country in which you currently reside
may have restrictions on the import, possession, use, and/or re-export to another country of
encryption software. before using it, check your country's laws and regulations concerning
the import, possession, use, and re-export of encryption software.

the app declares `ITSAppUsesNonExemptEncryption = NO` for App Store export compliance.
that is a deliberate claim, not an accident: every cryptographic operation teemoon performs
uses standard, published algorithms for authentication, integrity, and end-to-end encryption
of user content:

- X25519/Ed25519, HKDF-SHA256 and XChaCha20-Poly1305 (CryptoKit's ChaCha20-Poly1305 with an
  HChaCha20 subkey) for near.ai's E2EE v4, and Ed25519 for reply signatures;
- SHA-256, SHA-384 and SHA-512 (SHA-2) for hashes, measurements and key conversion;
- P-256 ECDSA for Intel TDX quotes and, in Sigstore verification, for the DSSE signature
  under the signing certificate's key and Rekor's signed entry timestamp;
- P-384 ECDSA (ES384) for NVIDIA's attestation token and AMD's report signature, and RSA-PSS
  with SHA-384 for AMD's certificate chain and revocation list;
- P-384 ECDSA with SHA-384 for Sigstore's certificate chain (from Sigstore's trusted root);
- secp256k1 ECDSA recovery with Keccak-256 for response-signature verification;
- HMAC-SHA256 for the per-chat routing id sent to three cloud providers;
- SHA-1 only to derive name-based UUIDs for imported chats, never for security;
- TLS via the OS.

that is the category 5, part 2 "standard algorithms" exemption under EAR §740.17(b) / the equivalent mass-market provisions. no proprietary or
non-standard cryptography is implemented or exposed.

## license

copyright 2026 ringzero ventures llc

licensed under the GNU AGPLv3: https://www.gnu.org/licenses/agpl-3.0.html

teemoon began as a fork of [fullmoon](https://github.com/mainframecomputer/fullmoon-ios)
(© 2024 Mainframe Computer, Inc.), originally MIT-licensed. that notice and other
third-party attributions are preserved in [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).
