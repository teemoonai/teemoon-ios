# attestation & verification

on the near.ai confidential-inference path, teemoon does end-to-end encryption into a TEE and
verifies the attestation itself, on the phone, rather than trusting the server's word for it.
this is the full account — what the app checks, how it's surfaced, and, just as carefully,
what it does not prove. for the product overview and the three places a model can run, see
[README.md](README.md); the honesty rule behind all of it lives in [SECURITY.md](SECURITY.md).

## in the app

- An attestation panel showing every check the app ran for the current session, plus
  per-response signature verification — a reply accepted on gateway trust alone is counted
  apart, never as verified.
- A generated self-verification script: copy a standalone python3-stdlib program that fetches
  *fresh* attestations with its own nonces, re-runs near.ai's documented checks on your own
  machine, and compares the live service against what your session saw. `--full` clones
  near.ai's reference verifier for the deep suite.
- Fable miniaudits — every attested image and manifest that can touch your decrypted message
  (found from the enclave's measured compose by `PlaintextExposure`) gets a source-level
  plaintext-exfiltration review — *can it copy your message anywhere but the model?* — surfaced
  in-app with its verdict (e.g. `QUALIFIED PASS`, `PRIVATE`) and keyed to the
  [teemoonai/audits](https://github.com/teemoonai/audits) repo.

<p align="center">
  <img src="assets/model-browser.png" width="280"
       alt="The near.ai model catalog, 49 models: an 'end-to-end encrypted' tier (glm 5.3 flash, qwen 3.8 27b, qwen 3.6 35b…), then 'attested on third-party hardware' (kimi k3, deepseek-v3.2…) and the start of 'proxied', each row with per-token input/output pricing and context length.">
  <br><em>browse the near.ai catalog — grouped by confidentiality tier, with pricing and context length</em>
</p>

## Verification

"trust me" is not a security model, so on the near.ai path the app performs the
checks itself rather than trusting a server that reports them — and a failed
check blocks the send:

<table>
  <tr>
    <td align="center">
      <img src="assets/proof.png" width="250"
           alt="The everyday proof view, orange: encrypted to GLM-5.3-Flash-W4AFP8, but its logs copy what you type. The seal holds on the way in, but a review of this exact build found messages copied into the operator's monitoring logs; the ladder shows the message sealed so only the model can open it and the real published build, both green, then an orange step: this setup copies what you type into its operator's logs.">
    </td>
    <td align="center">
      <img src="assets/proof-expert.png" width="250"
           alt="The expert proof view, top: the same orange verdict, then the Ed25519 encryption-target key and the key in the TDX quote report_data, both green.">
    </td>
  </tr>
  <tr>
    <td align="center"><em>everyday — the plain-language ladder</em></td>
    <td align="center"><em>expert — the encryption binding</em></td>
  </tr>
  <tr>
    <td align="center">
      <img src="assets/proof-expert-2.png" width="250"
           alt="The expert view, known code: the model enclave verified by its own quote; the guest OS (nearai/private-ml-sdk), which sees your message, with a Fable miniaudit QUALIFIED PASS and an orange warning that teemoon has not matched this guest-OS build to a published near.ai release; and nearaidev/compose-manager, which can reach enclave processes, with a Fable miniaudit COMPROMISABLE by a credentialed operator.">
    </td>
    <td align="center">
      <img src="assets/proof-expert-3.png" width="250"
           alt="The expert view continues: the running recipe verified on this device against its file_sha256, with its own Fable miniaudit LEAKS (narrowly: all four replicas still select the glm47 tool-call parser); vllm-proxy-rs, which decrypts your sealed request, with a Fable miniaudit QUALIFIED PASS; and where end-to-end encryption terminates, just above sglang, the engine that runs the model over your plaintext.">
    </td>
  </tr>
  <tr>
    <td align="center"><em>expert — the known code, with Fable miniaudit verdicts</em></td>
    <td align="center"><em>expert — the running recipe, and where the plaintext is</em></td>
  </tr>
</table>

- **TDX quote** — full DCAP verification by near.ai's own `dcap.wasm` (dcap-qvl compiled to
  WebAssembly, byte-identical to what near.ai's SDKs ship and pinned by SHA-256), run on the
  phone in a sandboxed WasmKit interpreter through teemoon's port of near.ai's SDK
  (`Vendor/nearai-inference-sdk-mobile`, reached only through `Packages/NearAITrust`), including
  Quoting-Enclave report binding and TCB-status evaluation;
  teemoon accepts only UpToDate and OutOfDate (`NearSDK.acceptedTCB`). The gateway's report and
  every listed model report are verified whole by the SDK (the nonce, the key and address in the
  quote, the compose hash, the boot log, and that a model's compose manager quotes the same boot).
  teemoon checks the nonce, the keys and the compose hash in the same bytes a second time: what
  either refuses is refused. near.ai sends a report's boot log twice, as the report's own `event_log` and in
  `info.tcb_info`. teemoon reads the copy that replays exactly to the quote's RTMR3, and every fact
  comes from it. The other copy may be behind it or go on beyond it, and nothing is read from it.
  The report is refused if no copy replays, if the two say something different where both have an
  entry, if the part only the other copy has names the guest (compose file, guest OS, instance, app,
  key service), or if either copy can't be read. The compose manager's log, which comes with its own
  quote, is not one of the two. The boot log of a report the SDK verified is the SDK's reading of the
  report's own `event_log`, and teemoon's reading of the copies must say the same;
  teemoon reads the log itself, by the same rule, for the model's own host, which the SDK never
  sees, for a report the SDK didn't verify, before an API key goes to a gateway, and for the key
  provider, which the SDK doesn't give. The hand-rolled
  `TDXQuoteVerifier` stays on as a display parser and cross-check tripwire. For the **gateway**,
  the quote's MRCONFIGID is checked against the hash of the compose manifest it serves, and its
  boot event log is replayed against the quote's RTMR3, the copies read as above; a boot log that
  doesn't match blocks the send (`GatewayBootLog`). Every **model node** near.ai lists for the model gets the same two
  checks: MRCONFIGID must commit to the compose it serves, and a copy of its boot event log must
  replay to RTMR3 (as above), which puts the compose hash and guest-OS image hash (`os_image_hash`) the guest reports in the quote. A
  boot log that is missing or doesn't match blocks the send (`ModelCandidates.check`,
  `BootLogReplay`, `TrustScope.hardBreak`). Only events the boot wrote before `system-ready`
  count as measured, and a log without that event is refused. MRTD and RTMR0–2 are not compared against a
  published build, and a guest-OS hash links to a published release, near.ai's or dstack's own, only when it
  is in a hand-checked table (`GuestOSProvenance`); the row names a maker only then.
- **AMD SEV-SNP report** — near.ai runs some models on AMD hardware (in 2026-12,
  `DeepSeek-V4.1-Flash-1214` and its abliterated twin). Their enclaves send no Intel quote; the
  hardware evidence is an SEV-SNP report inside `dstack_attestation`. An entry or leg that
  carries an Intel quote is always judged as TDX, whatever else it carries; one with no quote
  and an SEV-SNP report is judged by AMD's root (`NearReports.checkAMD` in
  `Packages/NearAITrust` for a listed enclave, `SNPRecordCheck` for the model's own host): near.ai's own
  `snp-tdx-verifier.wasm` checks the hardware and the deployment, then teemoon's policy runs on
  the same report bytes. It counts as verified only when all of this holds:
  - the report is signed by the chip's VCEK and it chains through AMD's intermediate to the AMD
    root pinned in near.ai's module (`verify_snp_report`);
  - AMD's revocation list is current, signed by that root, and does not revoke the intermediate
    (checked by the module, at every use); a list past its nextUpdate is never used;
  - near.ai's deployment check (`verify_deployment`) passes on claims verified from this same
    attestation and bound to this leg's key and nonce;
  - the guest policy grants no debug access, no migration agent and no CXL
    (`SNPReport.checkPolicy`, `grantsRefused`);
  - the firmware levels are at or above a floor pinned per CPU (`tcbFloor`; sources in the
    package's `POLICY.md`); a CPU with no floor is not verified;
  - `REPORT_DATA` is the leg's 32-byte binding followed by this request's nonce: the Ed25519
    encryption key for the model leg, the response-signing address for the node report
    (`SNPBinding`);
  - the launch measurement recomputes from the guest-OS image the entry names
    (`SNPLaunch`), and `HOST_DATA` commits to a launch document whose compose hash is the app
    compose the entry served;
  - that launch document says near.ai's key service gave the enclave its key
    (`key_provider` is `kms`).

  Every enclave near.ai lists for the model gets this verdict, and the report read from the
  model's own host must be one of those listed guests and is worth no more than that guest's
  verdict (`SNPEnclavePolicy.leg`). The certificates and the revocation list come from AMD's
  key server or from the app's own copies of them on the device, in a folder left out of backups
  (`KeptDocuments`): a copy is written only after a check passed with it, and one the module refuses is
  removed and asked for once more. The revocation list is asked for again after an hour; while AMD can't be
  reached, the kept one counts to its own end date. When AMD does not
  answer and nothing valid is kept, nothing was proven either way: the send is held with
  "retry check" or "don't send", and is never offered as "send anyway".

  The expert view shows AMD's verdict on an "amd hardware report" row (`SNPReason`, approved
  wording, the maintainer, 2026-12-17). A pass reads "AMD's root key verified this report: a
  genuine AMD chip, with firmware at or above teemoon's minimum."; while it runs, "checking the AMD hardware report…". When the model key came
  with an AMD report, the key row reads "key in AMD's hardware report" and,
  while it is checked, "checking the model's AMD hardware report…". A held send reads, by cause: "teemoon couldn't reach AMD
  to check the hardware." (no answer, nothing cached), "teemoon couldn't check this hardware. AMD's server
  is busy." (AMD answered 429 twice), "this model runs on an AMD
  processor teemoon has no minimum firmware level for." (no floor for the CPU), or "AMD's hardware
  report failed teemoon's check." (any other failed proof). A record that leans
  on both chip makers says "Intel TDX and AMD SEV-SNP", and its trust list is "Intel, AMD and
  NVIDIA"; a record with no AMD report names Intel (and NVIDIA) only. The reason-case mapping
  Android follows is in [docs/SNP_RULES.md](docs/SNP_RULES.md).
- **Key service** — the model's key is released to an enclave by near.ai's key service. On
  **Intel TDX** an enclave's boot log names that key service (`key-provider` and `mr-kms`), and
  teemoon requires every enclave near.ai lists for the model to name the same one
  (`ModelCandidates.sameKeyService`). That is a comparison across the list, not a check
  against a published value. On **AMD SEV-SNP** the only signed place for the name is the
  launch document, and near.ai's AMD enclaves leave it out today. teemoon accepts that, as
  near.ai's own inference SDK does (the maintainer's call, 2026-12-17), and the expert view
  says so on a key-service row: "near.ai's AMD hardware report doesn't name the key service, so teemoon can't confirm which one gave this enclave its key." If any AMD enclave on the
  list does name a key service, all of them must name the same one: two names, a name on some
  and not others, or Intel and AMD enclaves on one list block the send
  (`SNPEnclavePolicy.sameKeyService`). Two names read "near.ai's enclaves for this model name
  different key services for the same key."; a name on some entries only, or AMD entries beside
  Intel ones, read "near.ai's hardware reports don't agree on which key service gave this
  enclave its key." (`SNPVerification.reasonLine`; approved wording, the maintainer, 2026-12-17).
- **Intel out of reach** — Intel's documents are kept the same way. With a kept set inside its own
  dates the quote is checked as usual. With nothing kept (a first check), the gateway's and the
  listed enclaves' quotes can't be checked, so the message waits with "retry check"; there is no
  "send anyway" for that (`NearSDK.intelUnreachableBlocks`; the maintainer's call, 2026-12-22).
- **How long a check counts** — one hour, on two clocks, one of which counts the time the phone
  sleeps (`ConfidentialSession.recordExpired`; the maintainer's call, 2026-12-22). Coming back to the
  app within the hour asks nothing; past it, near.ai is asked again before the next message. The
  age is read again right before a message goes and before each later request of the same reply, with
  the place and every other check, and once more when the pinned connection stands and no byte is written; a
  newer check that passed takes the later requests over (`TurnGates`). A part of a check that was
  cut off because you left the app is made again when you return (`AppFront`).
- **Who gets your near.ai key** — it goes only to a gateway this phone has verified, over a
  connection pinned to that gateway's attested key (`NearReports.listAsked`, `KeyCheckHTTP`). The
  reports are asked for without it. So is the enclave list, unless this phone verified the gateway in the
  last hour or near.ai wants the key for the list, and then the key goes on a connection pinned to the
  gateway that verified. Three kinds of plain near.ai chat are the exception: a message sent after "send
  anyway" with no gateway proof, near.ai's models outside its enclaves, and its Messages address. None of
  them is called end-to-end encrypted.
- **GPU evidence** — the `nvidia_payload` is nonce-checked for freshness and submitted to
  NVIDIA's Remote Attestation Service (`NRASService`) as soon as the list lands. NVIDIA computes the GPU verdict off the
  phone; the phone verifies the signed token it returns (see **The roots are trusted** below). The
  record is used while NVIDIA's answer is still out: a send waits for it, then asks. The SDK is shown the
  report without this evidence, once the evidence names the request's nonce (`NearGPUEvidence`), so it neither
  vouches for a GPU nor holds a send for NVIDIA; the app's own gate does (`ConfidentialSession.verdictsPending`).
  An HTTP error from NVIDIA's service counts as "couldn't check". So does an enclave that sends no GPU
  evidence. teemoon asks before it sends.
- **E2EE** — near.ai's E2EE v4 protocol, sealed and opened by the same port of the SDK (`NearModelKey.seal`,
  `NearSealedChat.open`), on every sealed request. The SDK gives a key to seal to only from a report it
  verified, so no code path can seal to a key read off the wire. The whole chat request JSON — messages, images, tools, sampling
  parameters, the output cap and the reasoning level — goes in one envelope: one fresh
  ephemeral X25519 key per request, ECDH with the model's key, HKDF-SHA256, then
  XChaCha20-Poly1305, with the plaintext padded to a Padme bucket rounded up to
  256-byte blocks. The AEAD's associated data binds the client's reply
  key, the path, the model id and the stream flag. The reply is sealed under keys derived from
  that request's ECDH secret and bound to the request's nonce, the frame kind and the chunk
  sequence; a stream counts only once its authenticated end frame arrives.
  The encryption target is the model's **Ed25519** public key (converted to X25519 for the ECDH);
  it is bound to the model enclave by matching its full 32 bytes against the first 32 bytes of
  the model quote's `report_data` (`e2eeKeyBoundToModelTEE`). Separately, a 20-byte
  Ethereum-style address — near.ai's ECDSA *response-signing* key, not the encryption key — is
  bound to the gateway quote's `report_data` (`signingKeyBoundToHardware`): when the gateway
  attestation names a TLS fingerprint, the first 32 bytes must be SHA-256(signing address ‖
  fingerprint), the check **Chat connection** describes; only a record with no gateway TLS
  evidence falls back to the address itself in the first 20 bytes. That gateway address
  is not what makes a reply count as verified: only a signature by the model node's key, bound in the
  node's own quote, does (**Per-response signatures**); a gateway signature is gateway-trust-only. The request
  body the gateway sees is `model`, `stream` and `encrypted_request`; near.ai's HTTP headers
  carry `X-Encryption-Version: 4`, `X-Signing-Algo: ed25519`, and the `X-Client-Pub-Key` /
  `X-Model-Pub-Key` that bind the seal to the attested model. So the payload is encrypted *to
  the model*, not just for the TLS hop, and the gateway relays ciphertext it holds no key to
  open. The version is never lowered on a server's answer.
  When near.ai answers 429 or 503 before a word of the reply, teemoon waits and sends the message again,
  at most four times and 20 s in all (`BusyRetry`). Each try passes everything a first send passes
  (`TurnGates.beforeRetry`) and is a new envelope.

  The app itself holds no hand-written encryption any more. teemoon's own implementation up to
  1.2.1 stays in the tests (`teemoonTests/ReferenceE2EEV4.swift`): it plays the model's side of
  the wire and reads near.ai's published vectors beside the SDK. The SDK's XChaCha20 is
  CryptoKit's `ChaChaPoly` with an HChaCha20 subkey step in Swift, because CryptoKit ships no
  XChaCha; a small-order model key makes no peer.
- **Chat connection** — a sealed chat request goes over a connection pinned to the gateway's
  attested TLS key (`NearWire`). The system's CA and hostname checks run first; then, in the TLS handshake, the leaf certificate's SPKI SHA-256 must be the fingerprint the gateway attestation names, and
  that fingerprint must be bound in the gateway quote's `report_data` as
  SHA-256(signing address ‖ fingerprint) (`GatewayTLSBinding.check`). A certificate outside the
  pin is refused before anything is sent, the request is written once and never replayed, and no redirect is followed. The fetch of the reply's signature carries the key too and goes the same way. When near.ai
  gave no gateway report at all (no connection, or an HTTP error), there is nothing to pin to: the
  app asks first, and a message sent anyway is still sealed to the model's key but rides
  ordinary TLS (`GatewayNoEvidence`). A report that came and couldn't be checked is not that case: an answer that is
  no report, or a quote that couldn't be checked with Intel or on this phone, holds the send, with no "send anyway"
  (`ConfidentialSession.hardwareUncheckedAsks`). A gateway quote that **fails** Intel's check blocks the send (`ConfidentialSession.hardFailure` via `dcapVerification.hasHardFailure`). So
  does a gateway leg that omits the TLS fingerprint, and a binding that fails
  (`GatewayTLSBinding.check`).
- **Provenance and measured config** — the enclave's image digests are checked
  against published Sigstore signatures, and its compose is parsed on device
  (`PlaintextExposure`) to identify which images ever see your message decrypted. A compose
  file is read once, with a YAML library (Yams), as Docker Compose reads it, or refused whole: a spelling
  that two YAML libraries could read as two files, and a key that brings in what the file doesn't say
  (`ComposeFile`, `ComposeText`; the rules are in `tools/compose-trial/RULES.md`), could hide a container.
  Nothing is then claimed from it and its images do not count as checked. A manifest can also carry
  a start script (`pre_launch_script`, `init_script`) that runs before Docker Compose does, and
  near.ai's model machines do. Its text is measured with the manifest, so it is attested, but teemoon
  doesn't check what it does, and it could start a container the image list doesn't name. The
  expert view says so in one plain line under that machine's images, and the sentences beside it
  claim the listed images only (`StartScript`, `StartScriptCopy`). No verdict, colour or send
  decision reads it. The script's text is not shown.
  The gateway's compose and each listed model node's compose are the measured ones (bound by
  MRCONFIGID and, through the boot event log, by RTMR3; see **TDX quote** above). For a model
  node on AMD hardware the compose is bound through `HOST_DATA` (see **AMD SEV-SNP report**).
  The measured compose names compose-manager through an overridable default
  (`${COMPOSE_MANAGER_IMAGE:-…}`), so the phone also reads the manager the attested action log
  says was last started (`compose_manager_started`), once that log is bound to the quote
  (`ActionLogReading`). When the two differ the proof view says so and shows the running
  digest. The running manager's own provenance is not checked: it gets an audit page only if
  the audits repo has one for that digest, and is marked unreviewed if not. "Published code"
  therefore means every image the measured launch config names traces to near.ai's source, not
  that the running manager does. The launcher is named by its linux/amd64 digest but near.ai
  attests the multi-platform index that lists it, so the phone finds that index on Docker Hub
  and checks its attestation names near.ai's `compose-manager` build workflow
  (`LauncherIndex`); a launcher that neither route finds is left unverified.
- **Per-response signatures** — the signature is checked by the SDK (EIP-191 recovery for
  secp256k1, or Ed25519) and must be by the identity of a model report that verified: the key the
  message was sealed to, or, for a secp256k1 signature, the address of an enclave near.ai lists,
  asked for once per check (`NearReports.ecdsaSigners`). Of that second list only the machines the
  record's own list names count: NVIDIA is asked about their GPU evidence, not about any other's. The signed text is compared whole against what
  teemoon sent and received: `<model>:<request sha256>:<response sha256>` for a model-node
  (`provider_tee`) signature, with no model prefix for a gateway one (content binding). Any
  other `signing_algo` or `signature_kind` is rejected. Keccak-256
  — Ethereum's pre-NIST padding, absent from CryptoKit — is implemented in the SDK; it hashes
  only public data, and the ECDSA recovery itself is libsecp256k1.
  A gateway-kind signature, even a valid one by the bound gateway key, is surfaced as
  `.unverified(.gatewayTrustOnly)` and counted separately, never reported as verified: it
  shows the gateway relayed those bytes, not that the model wrote them.

  Not every reply's signature is checked. A reply that ends in a tool call isn't checked. Neither is a
  reply whose end arrives after you stop it, switch chats, send the next message or leave the app.

Failures are loud: a decrypt failure fails the stream rather than passing ciphertext through,
and a failed check is rendered as a failed check. `AttestationSummary` holds the pass/fail
logic as a plain value type so it can be unit-tested away from SwiftUI.

Attestation proves *which* code is running; it does not tell you whether that
code leaks your plaintext. So beyond the live checks, the attested enclave gets
read: the attestation surfaces the exact manifests it booted and the images they name,
and a **Fable miniaudit** reads every one of them, asking a single question — can
this component copy your message anywhere but the model? Those per-component
plaintext-exfiltration reviews, keyed to exact attested digests, fail-closed and
never overclaiming, live in the
[teemoonai/audits](https://github.com/teemoonai/audits) repo; the app links to the
review for the exact running identity, and shows no link when there isn't one.

You don't have to trust the app's own verdict either: it generates a standalone
python3-stdlib self-verification script that fetches *fresh* attestations with
its own nonces, re-runs near.ai's documented checks on your own machine, and
compares the live service against what your session saw. It asks for the attestations without
your near.ai key; only `--full` uses the key, and hands it to near.ai's two chat verifiers alone, and only
when no check before them failed.
It names each start script as attested and not checked, with the SHA-256 of its text, and its last
line claims only the checks that ran. A compose file it can't read safely counts as not checked. It
finds the launcher through its published index by the app's rules (`LauncherIndex`), asking Docker Hub
as any visitor does, with no key of yours.

### where the checks run

Every check above runs on the phone except the GPU evidence: NVIDIA's service computes that
verdict, and the phone verifies the token it returns (`NRASService`). Two pieces are near.ai's own code: `dcap.wasm` (Intel
DCAP, dcap-qvl compiled to WebAssembly) and `snp-tdx-verifier.wasm` (the AMD SEV-SNP report and
its chain, and the dstack deployment check), copied unmodified from near.ai's inference SDK and
pinned by SHA-256 (`Vendor/nearai-inference-sdk-mobile`, its `wasm/SHA256SUMS`). They ship inside
the app, are never downloaded or replaced at run time, and run in WasmKit, an interpreter
written in Swift, with a 15-second limit per call (`VerifierLimits.mobile`). The Swift bindings
that load them, and the client around them (fetching reports, Intel's, AMD's and NVIDIA's
documents, the seal, the pinned connection, the signature check), are an unofficial wrapper, not a
NEAR AI project. `Packages/NearAITrust` is the only code that reaches it: it says what each of its
refusals means to the send gate, and its README has the check-by-check table. teemoon's own code
is everything that decides: the send gate, which failures block and which ask, the second reading
of the `report_data`, nonce, MRCONFIGID and boot-log bindings, AMD's firmware floor and launch
policy, the key-service rule, and Sigstore provenance. The phone fetches Intel's collateral
(`api.trustedservices.intel.com`), AMD's certificates, NVIDIA's verdict, GitHub's build
attestations, Sigstore's current keys (`tuf-repo-cdn.sigstore.dev`) and the Docker Hub index
directly; no teemoon server sits in between.
The SDK also has OHTTP, which the teemoon app doesn't use, so near.ai still sees your IP address.

### what this does not prove

Every check above is a real check, and none of them add up to a proof that nobody can read
your conversation. The gaps below are structural, not bugs:

- **A model's enclaves share one key.** teemoon checks every enclave near.ai lists for the model.
  near.ai's key service may admit an enclave that near.ai doesn't list. That enclave could open your
  message too. The app can't check this.
- **What blocks a send.** A failed check of the hardware, the key, the certificate or the boot log
  blocks it. So does an action log its quote contradicts. So does a running file that doesn't match
  the hash the action log pins.
- **Not every check holds a send.** The trace from an image to published source is information only.
  So is a missing compose-manager quote. The running-file comparison doesn't delay a send. A mismatch
  found after a send blocks the next one. A reply with a wrong signature turns the lock red. It
  doesn't block the next message yet.
- **Which programs a chat passes is said only when it can be read.** teemoon names the programs on a chat's
  path only when nginx's attested configuration, its start command and its mounts can be read whole, and
  each name can mean one program; otherwise it says it couldn't trace the path. It assumes near.ai's
  balancer sends a host only to a port whose server names it. A port where no server names the host is not
  checked. When a value in that configuration is filled in as the machine starts, it is not part of what is
  attested and could change where a chat goes, so teemoon says it couldn't trace the path.
- **On Intel hardware, the guest system says itself which image it is.** The boot registers (MRTD, RTMR0–2)
  are in the quote, but teemoon doesn't compare them with a published build. The compose file's fingerprint
  is in the quote too; that the images it names are what runs depends on the guest system being the one it
  reports. On AMD hardware the launch measurement is recomputed from the guest image.
- **On AMD hardware, which key service gave the enclave its key is not confirmed.** The
  report proves the chip, the firmware level, the guest image and the app, and that the launch
  was configured to take its key from near.ai's key service. It does not name that key
  service, so the cross-list comparison teemoon makes for Intel TDX enclaves has nothing to
  compare (see **Key service** above). The model still reads as verified; the expert view
  states the limit.
- **A request to AMD for AMD models.** to check a model running on AMD hardware, teemoon asks AMD's key server (kdsintf.amd.com) for that chip's certificate. the request names the chip, not you or your chat.
  It is a plain GET with no credential and no cookie, made by the SDK, the answers are kept on the device, and a model on Intel
  hardware makes no such request.

- **A request to Sigstore for its current keys.** to check who built near.ai's images, teemoon asks sigstore's server (tuf-repo-cdn.sigstore.dev) for the keys it uses now. it can see your IP address, the time and which version of the keys your phone has, not you, your chat or the image.
  The version, because the phone asks for the next one by its number.
  It is asked only when a build proof of a near.ai image is about to be checked: about once a week, once a day while it can't be
  reached, and at most once a day more when a proof names a key teemoon doesn't have. So never for another provider. A proof
  that held is kept on the phone and checked again about once a day while near.ai is in use, so that a key sigstore withdraws stops counting. Each request is a plain GET of a public file, made by the SDK, with no
  credential, no cookie and no app or device name (`SigstoreKeys.swift`). Its answer is checked against keys in the app and kept on the
  device, out of backups. When that file can't be read or written, sigstore isn't asked and the keys at hand are used. Neither the check of the enclaves nor a message waits for it; the image rows may come up to eight seconds later.

- **The measured env list does not bound the proxy's environment.** The compose project and
  the per-deploy env overlay compose-manager applies are not in the attested action log, so
  the measured `allowed_envs` says which variables the outer compose admits, not what the
  proxy actually runs with.

- **No forward secrecy: the model's key is static.** Each request uses a fresh ephemeral key,
  but the other side of the ECDH is the model's long-lived Ed25519 key, and the reply's keys
  come from that same exchange. Whoever holds the
  model's private key — any enclave near.ai's key service released it to — and a recording of
  the traffic can open past requests and their replies. Nothing rotates that key per chat.
- **near.ai sees who you are.** Every sealed request carries your near.ai API key, which
  names your account, and comes from your IP address. The gateway sees both. The seal hides
  what you wrote, not who sent it.
- **Every request has its own reply key.** `X-Client-Pub-Key` is the phone's reply key, made
  fresh for each request, the later ones of one message included, so it ties nothing together.
  Your API key and your IP address still do.
- **near.ai runs the machines.** near.ai operates the hosts and the key service. Attestation
  proves what the chip booted; it can't rule out physical or side-channel attacks on Intel TDX
  or AMD SEV-SNP by whoever has the hardware.
- **Some metadata is not sealed, by protocol design.** The model id and the stream flag travel
  in the clear in the body, as do the client and model public keys in the headers
  (`NearModelKey.seal`). Padding hides the exact size, not the size class: the ciphertext length
  shows which Padme bucket of 256-byte blocks the request fell into. A reply's outer JSON may
  carry `id`, `object`, `created`, `model`, `service_tier` and `usage` (token counts) in the
  clear; the app reads only the sealed reply. Timing is visible.
- **A per-chat routing id, to three cloud providers.** So that a provider can reuse its cache
  for a chat's next turn, requests to Fireworks (`x-session-affinity`), xAI (`x-grok-conv-id`)
  and OpenRouter (`x-session-id`) carry an id that stays the same for that chat across launches.
  It is a keyed hash of the chat's id (HMAC-SHA256 under a 32-byte secret kept on the device:
  on iOS a Keychain item that is AfterFirstUnlock and not synchronizable, so it is not in iCloud
  Keychain but is included in encrypted device backups; on Android a non-exportable Android
  Keystore key), so it reveals
  neither the chat's content nor its id, but it does let that provider link a chat's turns to
  each other. It is never sent to near.ai, NVIDIA, Brave or a home server (`SessionAffinity.swift`;
  Android `SessionAffinity.header`).
- **Two failures are deliberately not fatal.** An out-of-date TCB — genuine Intel silicon
  behind on patches — is flagged and the session continues. Any other TCB status (revoked,
  configuration or SW-hardening needed, unknown) fails the quote, as near.ai's own SDK does,
  and so does a quote that fails verification (`DCAPService.swift`, `DCAPTcbStatus.isAccepted`).
  And an image digest with no published attestation (a clean GitHub 404) keeps the session off
  green without gating the send, because the seal to the attested key is intact
  (`ConfidentialSession.e2eeBindingIntact`, `AttestationSummary.e2eeIntact`).
- **The TLS check is about the model's direct host, not the chat connection.** The probe goes to
  the model's direct host, accepts any server certificate, then compares its SPKI hash to the
  fingerprint bound in that host's quote (`TLSAttestationVerifier.swift`), and that quote is
  DCAP-verified like the others (for a host on AMD hardware, its SEV-SNP report goes through the
  AMD policy above; that report's guest is not yet matched against the list). Chat itself goes
  to the gateway, whose connection is pinned separately (see **Chat connection** above). The
  probe's value is detecting an interceptor in front of the direct host; it prevents nothing,
  which is why it carries no credentials.
- **Rekor's log is not watched.** The proof that an entry is in the log is checked against the checkpoint
  the bundle carries, signed by a Rekor key from Sigstore's trusted root; the log itself isn't asked, so whether it shows
  everybody the same entries is not checked (`BuildProof.swift`).
- **A gateway-trust-only response is not per-response proof.** It is counted separately and
  never shown as verified (`TEESignatureVerifier.swift`, `gatewayTrustOnly`): the attested
  gateway signed it, but no model-node key did. A request near.ai serves in plaintext (no
  E2EE) comes back gateway-signed.
- **The roots are trusted, not proven.** Intel's SGX Root CA and the Sigstore root to begin from are pinned in the
  binary (`IntelRootCA.swift`, near.ai's SDK; newer Sigstore keys count only when signed from there), and so
  are AMD's SEV roots, inside near.ai's `snp-tdx-verifier.wasm`, for an enclave that sends an AMD SEV-SNP report in place of an Intel quote
  (teemoon's own policy and why: `Packages/SEVSNPVerifier/POLICY.md`).
  NVIDIA's verdict arrives as a JWT from `nras.attestation.nvidia.com` and is verified before it
  counts: ES384 against NVIDIA's published JWKS, the issuer, the validity window (with two minutes
  of leeway for this phone's clock) and the
  request's `eat_nonce` (`NRASService.swift`, `NearGPUCheck.swift`); an unreachable JWKS or an unknown
  key id is reported as inconclusive, never as a pass. What stays trusted is NVIDIA itself: the
  verdict is NVIDIA's judgment of the GPU evidence, not the app's. Attestation moves trust to
  the silicon vendors; it does not remove it.
- **The shipped binary is not reproducible.** You can build from this source, but there is no
  published hash to check a shipped build against.
