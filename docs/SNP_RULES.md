# AMD SEV-SNP: reason lines and maker names

The reference for both apps (iOS is the source; Android cites this file). Wording is the
maintainer's, approved 2026-12-17, and is shown verbatim. iOS pins every line in
`teemoonTests/NoIntelQuoteEnclaveTests.swift`; the send-gate rows are in
`conformance/sendgate.json` under `snp` (kit 0.9.13).

## Key-service cases on near.ai's enclave list

| Case (`SNPEnclavePolicy.Evidence`) | When | Line (header, key step, expert row) |
|---|---|---|
| `keyServiceDiffers` | the AMD reports name two different key-service ids | "near.ai's enclaves for this model name different key services for the same key." |
| `keyServicePartlyNamed` | a key service is named on only some of the AMD reports | "near.ai's hardware reports don't agree on which key service gave this enclave its key." |
| `keyServiceNotComparable` | AMD entries sit beside Intel entries on one list | "near.ai's hardware reports don't agree on which key service gave this enclave its key." |
| (none; verified) | every AMD report verifies and none names a key service | send allowed; expert-only key-service row: "near.ai's AMD hardware report doesn't name the key service, so teemoon can't confirm which one gave this enclave its key." |

Every case above blocks the send except the last. Code: `SNPVerification.reasonLine`
(`teemoon/Confidential/SNPEvidence.swift`).

## AMD's own verdicts

| Verdict | Line |
|---|---|
| verified (expert row "amd hardware report") | "AMD's root key verified this report: a genuine AMD chip, with firmware at or above teemoon's minimum." |
| pending | "checking the AMD hardware report…" |
| verification-run step, pass (Android only) | "the AMD hardware report verifies under AMD's root key"; iOS has no separate step line: its run step reuses the expert row's pass line above |
| AMD's key server unreachable, nothing cached | "teemoon couldn't reach AMD to check the hardware." |
| AMD's key server answered 429 twice (one quiet retry), nothing cached | "teemoon couldn't check this hardware. AMD's server is busy."; the held sheet says "nothing is sent yet." first |
| no firmware floor for the CPU | "this model runs on an AMD processor teemoon has no minimum firmware level for." |
| any other failed proof | "AMD's hardware report failed teemoon's check." |
| the TLS probe's AMD report fails | "AMD hardware report failed verification (<the line above for its cause>)" |

When the model key came with an AMD report, the expert key row reads "key in AMD's
hardware report" and, while checking, "checking the model's AMD hardware report…". With an
Intel quote it keeps "key in the TDX quote" / "checking the model quote…".

## Naming the makers

A line that says whose hardware is trusted names AMD only when the record's evidence includes an
AMD report (iOS: `AttestationSummary.amdState != nil`, i.e. the model leg, the GPU-node leg or a
listed enclave carries one). A record whose evidence is Intel's only reads as it did before AMD
was added:

| Line | Intel only | With an AMD report |
|---|---|---|
| expert hardware card, "vouched for by" | Intel and NVIDIA | Intel, AMD and NVIDIA |
| "what you still trust" rows | Intel's and NVIDIA's | Intel's, AMD's and NVIDIA's |
| hardware pillar, verified, with a GPU | "Genuine Intel TDX + <gpu> secure hardware, confirmed by Intel and NVIDIA." | "Genuine Intel TDX and AMD SEV-SNP + <gpu> secure hardware, confirmed by Intel, AMD and NVIDIA." |
| hardware pillar, verified, no GPU | "Genuine Intel TDX secure hardware, confirmed against Intel." | "Genuine Intel TDX and AMD SEV-SNP secure hardware, confirmed against Intel and AMD." |
| hardware pillar, checking | "Confirming this is genuine Intel TDX hardware…" | "Confirming this is genuine Intel TDX and AMD SEV-SNP hardware…" |
