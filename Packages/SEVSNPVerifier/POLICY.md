# SEV-SNP policy: what is pinned, where it came from, what is open

**TCB floor.** Turin, CPUID `00b00f21`: fmc 1, bootloader 3, tee 3, snp 8, microcode 118
(`SNPEnclavePolicy.tcbFloor`). Two of the five levels are AMD's published fixes, read on amd.com 2026-12-17:
AMD-SB-3059 (CVE-2026-0462) fixes Turin at `TCB[SNP]=0x8`, and AMD-SB-3061 (CVE-2026-40671) fixes Turin Classic C1 at
microcode `0x0B002176`, whose level byte is `0x76` = 118. fmc 1, bootloader 3 and tee 3 come from no bulletin: they
are the level near.ai's fleet reported, committed and launched at in the eight reports captured that day (the
maintainer's call, 2026-12-17). Raise a level by hand when AMD publishes a higher fix; never lower one. Below the floor
is evidence; a CPU with no entry is never verified (Turin Dense has its own microcode line in SB-3061 and no entry here).

**Guest policy.** The fleet's policy word is `0x30000` (SMT allowed). Debug, a migration agent or a CXL grant is
refused; restriction bits may be set (`SNPEnclavePolicy.grantsRefused`, `SNPReport.checkPolicy`).

**Collateral.** near.ai's attestations carry no certificates, so the ASK, the VCEK and the revocation list come
from `kdsintf.amd.com`, through near.ai's SDK. The certificates are kept; the list is asked for again after an hour and
counts to its own end date when AMD can't be reached (the maintainer's call, 2026-12-22), never past it: then it is
"couldn't check", never a pass. The request path carries the chip id and TCB levels and nothing else.
Privacy line (approved wording, 2026-12-17): "to check a model running on AMD hardware, teemoon asks
AMD's key server (kdsintf.amd.com) for that chip's certificate. the request names the chip, not you or your chat."

**OS image.** MEASUREMENT is tied to `os_image_hash` `c85866a6d545383b7dfd3d8b87196b441a6db420074e7d63ba67bf1b8025785b`
through dstack's measurement recipe. That hash is the `digest.txt` of dstack's `os-v0.6.8` release asset
`dstack-0.6.8.tar.gz` (git revision `5c93a28b3ee7`), matched 2026-12-17; the checksum file and recipe near.ai serves
are byte-identical to the release's. It is recorded in `GuestOSProvenance.bySHA`.

**Key service (rule A; the maintainer's call, 2026-12-17: match near.ai's inference SDK).** A TDX enclave's boot log
names the key service that released its key (`key-provider` and `mr-kms`). On SEV-SNP the only signed place for it is
the launch document HOST_DATA commits to (`key_provider_id` in MrConfigV3), and near.ai's 1214 launch documents carry
`key_provider` "kms" and no id.

1. `key_provider` must be "kms"; anything else is evidence (`keyNotFromKeyService`).
2. No `key_provider_id` (or an empty one) is verified, with a limit: `SNPLaunch.keyService` is nil and the app's expert
   view says "near.ai's AMD hardware report doesn't name the key service, so teemoon can't confirm which one gave this
   enclave its key." (approved wording). The everyday view reads verified with no extra line.
3. Over the verified entries of one list (`sameKeyService`): all naming the same id, or none naming any, stands. Two
   ids (`keyServiceDiffers`), an id on some entries and not others (`keyServicePartlyNamed`), or Intel entries on the
   same list (`keyServiceNotComparable`: a TDX boot log's `key-provider` id and an SNP launch's `key_provider_id` are
   not shown to be the same value) leaves no entry verified.
4. A read leg is a listed guest only with the same launch document (`leg(_:among:)`), so it names what its listed guest
   names; a leg that names an id beside a list that names none is no listed guest.

What is not confirmed on SEV-SNP today: which key service gave the enclave its key. If near.ai sets the field (dstack
supports it and its guest refuses to boot when the key service differs, `dstack-util` `config_id_verifier.rs`), rule 3
compares it with no app change. `KeyServiceTests` runs the named, partly named, two-name and non-kms cases on the
captured 1214 attestations re-signed under a throwaway root, and the unnamed case on the real ones under AMD's root.

**Wired into the app.** The hardware half (AMD's documents, chain, signature, revocation list) is near.ai's SDK, through
`Packages/NearAITrust` (`NearAMDCheck`), and this policy (`SNPEnclavePolicy.judge`) runs beside it on the same bytes: an
enclave is verified only when both hold. teemoon's own chain check is kept as test code (`Reference*.swift`), a second
reading of the shared vectors. With AMD unreachable and nothing valid kept the send is held, never offered as "send anyway".
