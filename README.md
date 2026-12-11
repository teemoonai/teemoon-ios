<p align="center">
  <img src="assets/icon.png" alt="teemoon" width="96" />
</p>

<h1 align="center">teemoon</h1>

<p align="center"><strong>private AI chat, your key.</strong></p>

<p align="center">
  <a href="https://apps.apple.com/app/id6762371161">App Store</a> · <a href="https://teemoon.ai">teemoon.ai</a> · <a href="CHANGELOG.md">changelog</a> · <a href="https://github.com/teemoonai/audits/blob/main/client/teemoon-ios/v1.2.0-a46527f.md">audit</a> · <a href="https://testflight.apple.com/join/WHZ9VPms">TestFlight</a> · <a href="https://github.com/teemoonai/teemoon-android">Android</a>
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-AGPL--3.0-666666?labelColor=333333" alt="AGPL-3.0 license" /></a>
  <a href="https://github.com/teemoonai/teemoon-ios/releases/latest"><img src="https://img.shields.io/github/v/release/teemoonai/teemoon-ios?label=release&labelColor=333333&color=666666" alt="latest release" /></a>
  <a href="https://github.com/teemoonai/audits/blob/main/client/teemoon-ios/v1.2.0-a46527f.md"><img src="https://img.shields.io/badge/audit-qualified--pass-666666?labelColor=333333" alt="1.2.0 audit: QUALIFIED-PASS" /></a>
  <img src="https://img.shields.io/badge/iPhone-iOS%2018.6%2B-666666?labelColor=333333" alt="iPhone, iOS 18.6 or later" />
</p>

<p align="center">
  <img src="assets/readme-private.png" width="200" alt="App Store screenshot headed “private by design. no teemoon server. no account. verified E2EE with near.ai.” The trust sheet “who can read this?” for a chat on glm-5.3-flash: a green shield, “encrypted to glm-5.3-flash's enclave key”, and the everyday proof: your message, sealed to the enclave key, the real published model, the code that can read your message was reviewed.">
  <img src="assets/readme-models.png" width="200" alt="App Store screenshot headed “500+ models. no subscription. Claude, GPT, Gemini, DeepSeek & local models—live provider prices.” The browse models sheet: qwen, moonshot, minimax and deepseek groups, each model with its input and output price and context length, and a search models field.">
  <img src="assets/readme-themes.png" width="200" alt="App Store screenshot headed “from minimal to mochi. themes in light and dark—each with its own colours, fonts, and character.” A chat in the light mochi theme, end-to-end encrypted on glm 5.3 flash, asking which is less sweet, a honeycrisp or a granny smith, with the theme characters lined up above the composer.">
  <img src="assets/readme-search.png" width="200" alt="App Store screenshot headed “search, by brave. brave runs its own search index. it sees your search, never your chat.” A reply about rice left out, with the sources sheet open listing the NHS / Food Standards Agency and FoodKeeper.">
</p>

---

your key, any model — on the phone, a machine you own, or a cloud you pick. no account, no subscription, no teemoon server: your phone talks directly to the model you pick. keys live in the iOS Keychain; chats stay on the device (SwiftData, no iCloud).

- **three places to run a model** — Gemma 4 on the phone, offline, no key. ollama, LM Studio or llama.cpp on a computer you own. or your own key for near.ai, Grok, Fireworks, OpenRouter, NVIDIA, Brave Answers and other OpenAI-compatible clouds. [where it runs →](#where-your-model-runs)
- **verified end-to-end encryption, on near.ai** — before a message is sealed, the phone checks the enclave itself: Intel TDX quote with DCAP, NVIDIA GPU evidence, the host's certificate. a failed check blocks the send; one it couldn't finish asks first. every other provider is plain TLS, and the model row says so. [what it proves, and doesn't →](ATTESTATION.md#what-this-does-not-prove)
- **audited every release** — each tagged commit is reviewed for any way your keys or messages could reach anyone but the provider you chose, and the page is published, findings included. it's teemoon's own AI-assisted review, not an outside firm. [1.2.0 audit →](https://github.com/teemoonai/audits/blob/main/client/teemoon-ios/v1.2.0-a46527f.md)
- **7 themes, light and dark** — each with its own colours, background pattern, fonts and a character on the composer. light mode can follow your phone.
- **background replies** — leave the app during a long cloud reply and it keeps going; iOS shows its progress and when it finishes (iOS 26 or later; cloud models only, and iOS can still end it, which leaves the reply interrupted).
- **images** — library, paste, share sheet or camera. location and camera details are stripped; JPEG, PNG and GIF are decoded with the memory-safe Wuffs. on near.ai's attested models images are sealed with the text.
- **web search and chat search** — Brave's LLM Context API as a tool, with inline citations and a sources sheet. full-text search over your own chats, offline.
- **the request as sent** — a last-request view shows exactly what went over the wire. key-bearing headers are redacted on the copy path.
- **also** — no account, no subscription, no analytics; background model downloads that survive the app being closed and resume where they stopped; a model browser that reads context length, tool support and vision from each provider's catalog; stop a reply mid-stream, retry a failed message, and a notice when a server silently truncates the conversation to fit its context window. only on iOS: a Siri shortcut sends a question to the current model.
- **open source** — the whole client, AGPL-3.0. there's no backend to audit; the one part you can't check from here is the model server, and that's what the attestation code is for.

## new in 1.2.0

- **7 themes** to pick from, including a bunny, an axolotl and a sloth, plus **light mode** that follows your phone.
- **near.ai E2EE v4:** the whole request body is encrypted.
- **background replies:** leave the app during a long cloud reply and it keeps going (iOS 26 or later).
- **jump to the latest message** with one tap.
- **clearer key and privacy checks**, and a check for whether any of your chats were affected by near.ai's Nov 6–8 security incident.

earlier releases: [`CHANGELOG.md`](CHANGELOG.md).

## install

[**download on the App Store**](https://apps.apple.com/app/id6762371161) — iPhone, iOS 18.6 or later. betas go out on [TestFlight](https://testflight.apple.com/join/WHZ9VPms). to build it yourself, see [building](#building).

## where your model runs

- **this phone** — Gemma 4 E2B (the default) or E4B via LiteRT-LM, tool calling included. no key, works offline, and nothing leaves the device unless you turn on web search (its queries go to Brave).
- **a computer you own** — ollama, LM Studio, or any OpenAI-compatible server (llama.cpp included). the app can browse, download and remove models on your own ollama server.
- **a cloud you pick** — bring your own key for near.ai, Grok, Fireworks, OpenRouter, NVIDIA, Brave Answers, and other OpenAI-compatible providers. an Anthropic key does not work: the app speaks chat/completions, not `/v1/messages`; Claude models are reachable only proxied via near.ai.

## security

**end-to-end encryption is near.ai's attested enclaves only. every other cloud provider is plain TLS. the app labels this per row.** that's the honesty rule the project is built around: [`SECURITY.md`](SECURITY.md) treats copy that overstates what the code verifies as a security bug.

<details>
<summary><strong>what the phone checks before it seals a message</strong></summary>

before a message is sealed, the phone itself checks a near.ai model enclave's Intel TDX quote with DCAP, its GPU evidence with NVIDIA's attestation service, and, in a separate probe of the model's host, that its certificate is the one its attestation names (the chat connection itself goes to near.ai's gateway over TLS pinned to the key the gateway's attestation binds, whenever the gateway's attestation was obtained, with the message sealed inside); enclave images are traced to published source where near.ai publishes a signed build record; that tracing is information only and never blocks a send, and neither does a missing compose-manager quote. a failed check of the enclave's hardware, key, certificate or boot log blocks sending, and so does an action log its quote contradicts or a running file that doesn't match the hash the action log pins; a soft degrade asks first. one limit: the app checks every enclave near.ai lists for the model, and those enclaves share one key, so an enclave near.ai's key service admits but doesn't list could open the message too, and the app can't check that — see [known issues](CHANGELOG.md#known-issues). every cloud provider other than near.ai is plain TLS, and the model row says so. what the checks do and do not prove: [`ATTESTATION.md`](ATTESTATION.md#what-this-does-not-prove).

</details>

- **what the attestation checks prove, and what they don't** — [`ATTESTATION.md`](ATTESTATION.md), including [what this does not prove](ATTESTATION.md#what-this-does-not-prove).
- **security policy and reporting** — [`SECURITY.md`](SECURITY.md). please report vulnerabilities through [private vulnerability reporting](https://github.com/teemoonai/teemoon-ios/security/advisories/new), not a public issue.
- **the 1.2.0 audit** — [v1.2.0-a46527f](https://github.com/teemoonai/audits/blob/main/client/teemoon-ios/v1.2.0-a46527f.md). its verdict is QUALIFIED-PASS; in its own words: "no key and no message was found going to anyone but the chosen provider". it lists 1 medium and 4 low issues open, and what the review did and didn't run. earlier audits: [client/teemoon-ios](https://github.com/teemoonai/audits/tree/main/client/teemoon-ios).
- **known issues** — listed per release in [`CHANGELOG.md`](CHANGELOG.md#known-issues), each with the audit that found it.
- **per-model source audits of near.ai's enclaves** — [teemoonai/audits](https://github.com/teemoonai/audits): plaintext-exfiltration reviews keyed to exact attested identities.

## what's in the tree

three local Swift packages live in [`Packages/`](Packages):

- `LiteRTLM` — Google's LiteRT-LM runtime, used for on-device inference
- `ModelBackend` — model execution and download plumbing
- `TDXQuoteVerifier` — hand-rolled Intel TDX quote parsing

remote dependencies are pinned in `teemoon.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`. the notable ones are [AnyLanguageModel](https://github.com/huggingface/AnyLanguageModel) (the `LanguageModel` protocol teemoon conforms to), [dcap-qvl-swift](https://github.com/Phala-Network/dcap-qvl-swift) (DCAP verification), and [swift-secp256k1](https://github.com/21-DOT-DEV/swift-secp256k1). [textual](https://github.com/gonzalezreal/textual) (Markdown rendering) is vendored at `Vendor/textual`, not consumed by URL — see [`Vendor/textual/VENDORING.md`](Vendor/textual/VENDORING.md).

one transport per place:

| place | transport |
|---|---|
| this phone | `LiteRTTransport` — Gemma 4 E2B/E4B via LiteRT-LM |
| home, cloud | `HTTPTransport` over HTTPS/SSE; on near.ai the request is sealed by `E2EEPeer` |

`GenerationEngine` is transport-agnostic: the tool-calling loop, message construction, and streaming behave identically whether a model runs on near.ai or on the phone. output pacing is a `CADisplayLink` in the view layer; the model layer publishes tokens unthrottled.

## building

requires Xcode 26 or newer, and **`git-lfs` installed before you clone**. no API keys are needed to build or to run the test suite.

```
brew install git-lfs && git lfs install
git clone https://github.com/teemoonai/teemoon-ios.git
cd teemoon-ios
open teemoon.xcodeproj
```

LFS is not optional, on any platform. `Packages/LiteRTLM/artifacts/` holds a repackaged macOS xcframework (145 MB) that `Package.swift` references by path, and SwiftPM validates that path when the manifest loads. clone without LFS and you get a text pointer instead of the binary, the package fails to resolve, and the iOS build goes down with it. see [`Packages/LiteRTLM/VENDORING.md`](Packages/LiteRTLM/VENDORING.md) for what the artifact is, why it has to be repackaged, and how to reproduce it.

select the `teemoon` scheme and an iOS 26 simulator. the first build resolves Swift packages, so it needs network. the app target is iOS 18.6+; the test targets are iOS 26.4+, and any simulator runtime at or above that runs the suite. the project also carries a macOS destination and the Vision device family for development; the iPhone app is what ships.

## testing

```
xcodebuild test -project teemoon.xcodeproj -scheme teemoon -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:teemoonTests
```

the unit suite is offline: no keys, no network. engine tests drive the real production path through a stub `URLProtocol` — streaming, the tool loop, E2EE seal/decrypt round-trips, decrypt failure, and HTTP error draining.

the shared test fixtures some tests read — [`conformance/`](conformance) and `docs/DATA_MODEL.md` — are in the public tree since 1.1.1, so the unit suite runs from a public clone.

`NearAIBenchmarkTests` and `GLM5BraveSearchTests` hit live paid services and are permanently `.disabled`. to run them, remove the trait locally and supply `NEAR_AI_API_KEY` / `BRAVE_API_KEY` as environment variables or in `~/.NEAR_AI_API_KEY` / `~/.BRAVE_API_KEY`. note that `ProviderSmokeTests`, `ProductLiveEndpointTests`, and `GroundingLiveTests` self-activate when those key files exist — if you have e.g. `~/.NEAR_AI_API_KEY` present, running the full suite makes real (possibly paid) network requests. to keep a run offline, remove or rename the key files, or skip those suites the way CI does (the `-skip-testing:` list in `.github/workflows/test.yml`).

`teemoonUITests` includes a screenshot suite used to generate App Store captures.

## layout

```
teemoon/App/            app entry, intents, platform glue
teemoon/Chat/           SwiftData models, chat view model, images, near.ai import
teemoon/Inference/      generation loop, transports, SSE parsing, tools
teemoon/Confidential/   attestation, quote verification, E2EE
teemoon/Providers/      provider presets, catalogs, config, keychain
teemoon/Presentation/   provider presentation for the Where UI
teemoon/Settings/       appearance and app settings
teemoon/Support/        hang reporter, background work
teemoon/Views/          SwiftUI views (Chat/, Onboarding/, Settings/, Where/)
teemoonShare/           the share extension (images shared in from other apps)
teemoonTests/           offline unit tests
teemoonUITests/         UI and screenshot tests
Packages/               local Swift packages
Vendor/                 vendored third-party packages
```

the conversation store (`teemoon/Chat/`, SwiftData) is versioned via `SchemaVersioning.swift`: every schema change is an explicit migration stage, and a failed store open never deletes data — the app runs in-memory for that session, says so, and leaves the file untouched on disk.

## documentation

this repository publishes the code. most of the project's internal design documents — architecture, attestation flow, data model, the design system — are not part of the published tree; a code comment that cites a bare section number (§N) is citing one of them.

what does ship, and is meant to stand on its own:

- **changes per release** — [`CHANGELOG.md`](CHANGELOG.md), with the full 1.1.0 detail in [`docs/releases/1.1.0.md`](docs/releases/1.1.0.md).
- **attestation and what it proves** — [`ATTESTATION.md`](ATTESTATION.md), including [what this does not prove](ATTESTATION.md#what-this-does-not-prove).
- **audits** — the [teemoonai/audits](https://github.com/teemoonai/audits) repo: one page per app release, and per-model reviews of near.ai's enclaves.
- **vendoring** — [`Vendor/textual/VENDORING.md`](Vendor/textual/VENDORING.md) and [`Packages/LiteRTLM/VENDORING.md`](Packages/LiteRTLM/VENDORING.md): why each is an in-tree copy, every delta from upstream, and how to bump one without losing a patch.
- **contributing** — [`CONTRIBUTING.md`](CONTRIBUTING.md).
- **security policy** — [`SECURITY.md`](SECURITY.md).
- **third-party attributions** — [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).

the shared test fixtures are in [`conformance/`](conformance). beyond that, the source is the documentation: the attestation and E2EE files in `teemoon/Confidential/` carry their protocol notes and trust-model caveats in file headers.

## contributing

bug reports and pull requests are welcome. fixes should come with a regression test, and the unit suite must stay offline and green.

copy that overstates what the code verifies is treated as a bug of the same severity as a missing check. if you change anything on the attestation or E2EE path, the claims in the UI have to move with it.

teemoon is AGPL-3.0 and is also distributed through the App Store by the copyright holder, so external contributions may require a CLA before they can be merged. open an issue before writing anything substantial.

security issues: please don't open a public issue — use [private vulnerability reporting](https://github.com/teemoonai/teemoon-ios/security/advisories/new).

## cryptography notice

<details>
<summary>export and import notice for the cryptography in this app</summary>

this distribution includes cryptographic software. the country in which you currently reside may have restrictions on the import, possession, use, and/or re-export to another country of encryption software. before using it, check your country's laws and regulations concerning the import, possession, use, and re-export of encryption software.

the app declares `ITSAppUsesNonExemptEncryption = NO` for App Store export compliance. that is a deliberate claim, not an accident: every cryptographic operation teemoon performs uses standard, published algorithms (X25519/Ed25519, XChaCha20-Poly1305, HKDF, SHA-2, P-256 ECDSA for Sigstore verification, secp256k1 ECDSA recovery with Keccak-256 for response-signature verification, and TLS via the OS) for authentication, integrity, and end-to-end encryption of user content — the category 5, part 2 "standard algorithms" exemption under EAR §740.17(b) / the equivalent mass-market provisions. no proprietary or non-standard cryptography is implemented or exposed.

</details>

## license

copyright 2026 ringzero ventures llc

licensed under the GNU AGPLv3: https://www.gnu.org/licenses/agpl-3.0.html

teemoon began as a fork of [fullmoon](https://github.com/mainframecomputer/fullmoon-ios) (© 2024 Mainframe Computer, Inc.), originally MIT-licensed. that notice and other third-party attributions are preserved in [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).
