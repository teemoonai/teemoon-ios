# SigstoreBundleVerification

**Unofficial, and not affiliated with the Sigstore project, GitHub or NEAR AI. No third party has reviewed its security.**
Verification only, and offline: it signs nothing and has no network code. It reads bundles v0.3 from Sigstore's
public instance, or another with the same rules, about **two** things and no other:

- **a statement about an artifact**, such as GitHub's artifact attestations (a DSSE envelope);
- **a signature over a file**, as `cosign sign-blob` makes (a message signature).

Either must be in a transparency log, and dated by someone the trusted root names: by the log itself (Rekor v1, `dsse` or
`hashedrekord` 0.0.1), or by a timestamp authority (an RFC 3161 timestamp over the signature), as every Rekor v2 entry is
(`hashedrekord` 0.0.2).

## Use

iOS 18+ or macOS 15+, or Linux, with Swift 6.3+. An app that has NEAR AI's inference SDK of this repository takes the SDK's copy:
`.product(name: "SigstoreBundleVerification", package: "NearAIInferenceSDK")`.

```swift
import SigstoreBundleVerification

let verifier = Verifier(trustedRoot: try TrustedRoot(json: trustedRootJSON))
do {
    // The digest of an artifact, and the GitHub workflow that must have built it.
    let build = VerificationPolicy.gitHubWorkflow(repository: "owner/name", workflow: ".github/workflows/release.yml")
    let attested = try verifier.verify(SigstoreBundle(json: attestationJSON), sha256Digest: digest, policy: build)
    if case .statement(let statement) = attested.content { print("\(attested.certificateIdentity) says \(statement.count) bytes") }

    // A file, and the exact signer.
    let signer = VerificationPolicy(
        identity: "https://github.com/owner/name/.github/workflows/publish.yml@refs/heads/main", issuer: VerificationPolicy.gitHubActionsIssuer)
    let signed = try verifier.verify(SigstoreBundle(json: signatureJSON), artifact: file, policy: signer)
    print("signed by \(signed.certificateIdentity)")
} catch {
    print("refused: \(error.rawValue)")  // every step throws a BundleRefusal and nothing else
}
```

A policy always names one signer and one token issuer, byte for byte. There are no patterns, and no policy for anyone.

- **Signers with an email address are refused** (`certificateInvalid`): the name must be a URI. `sigstore-go` accepts them. The two jobs this is
  written for, near.ai's, never meet one.
- A reusable GitHub workflow signs under one name for every repository that calls it, so a policy of that name accepts them all.
  Use `gitHubWorkflow(repository:workflow:signerIdentity:)`, or compare `VerifiedBundle.source`.

`Examples/verify-bundle` does both from the command line, run here on an attestation GitHub made:

```sh
swift run verify-bundle Fixtures/test-fixtures/provenance/compose-manager-launcher.bundle.json \
  Fixtures/test-fixtures/provenance/trusted-root.json \
  91fdff3cfa3543d72656b2368c7d8a0a83d95a0f1087378c897aa1537acdba56 nearai/compose-manager .github/workflows/build.yml
```

## Keep the trusted root up to date

`TrustedRoot` can also come from Sigstore's own publication, over TUF (The Update Framework), as `sigstore-go` fetches it. Every signature on the way is checked. The
package connects to nothing by itself: bring a transport, a store and the time. The one host of Sigstore's repository is `tuf-repo-cdn.sigstore.dev`.

`TrustedRootKeeper` does all of it. An app that has to decide for itself takes `TrustedRootUpdater`, below.

```swift
let keeper = TrustedRootKeeper(transport: transport, store: store)  // one, for as long as the process lives
let (verified, isStale) = try await keeper.withRoot(at: .now) { root in
    (try Verifier(trustedRoot: root.trustedRoot).verify(bundle, sha256Digest: digest, policy: policy), root.isStale)
}
print("built by \(verified.certificateIdentity)" + (isStale ? ", as far as the last keys Sigstore gave say" : ""))
```

- **It asks only when a bundle is about to be checked**: at most once a week after a success, once a day while updates fail. When the bundle is refused for a key the root may
  lack (`log_unknown`, `certificate_untrusted`, `sct_invalid`, `timestamp_invalid`), it asks once more, at most once a day and not within an hour of the last question, and checks again
  under a root that is new. A question is written to the store before it is asked. What the store can't keep is not asked.
- **A check never waits longer than eight seconds** for all of it. A slower update goes on, for a minute at most, and serves the next check.
- **It uses the best root at hand**: the updated one, or the one the package carries (`TrustedRoot.builtInJSON`) when that is newer or there is no other. TUF's versions say which is newer: of the root
  metadata, then of the targets. A root whose signing keys were withdrawn is not used, as long as the store keeps what it was given: whoever can write
  to it can make the keeper forget the withdrawal.
- **`isStale`** says that the root is known to be behind: its signatures have run out and nobody could be reached, or a newer one was withdrawn and the package's own took its place. It is no error.
  `sigstore-go` refuses there.
- **`isStoreFailing`** says that the store can't be read or written, hangs, or has lost what it was given. Then there are no updates, because a question that can't be written down is not asked. A store that hangs
  costs a check five seconds, and is then left alone for a minute.
- **What Sigstore's server can see**: the IP address, the time, and which root version the phone has. Not what is checked.
- **What the transport owes**: only `https` to the URL's own host, no redirect followed, no cookies, no header that names the device or the user, and `nil` for a 404.
- **What the store owes**: a `name` that is its own in the process, such as its file's path. Two processes must not share one.

### To decide for yourself

```swift
let updater = TrustedRootUpdater(transport: transport, store: store)
var root: TrustedRoot?
do {
    root = try await updater.update(at: .now).trustedRoot
} catch let error as TrustedRootUpdateError {
    print("\(error.reason.rawValue) at \(error.file)")
    if let last = try await updater.lastGood(at: .now) {
        if !last.isExpired { root = last.trustedRoot }
    } else if try await !updater.isLastGoodWithdrawn() {
        root = rootInTheApp  // there never was a newer one
    }
}
```

- `update` throws when any step fails, and the last good root stays. `lastGood` gives it without a request; `isExpired` says that Sigstore's signatures on it have run
  out, about a week after the last update. What to do then is the app's decision.
- `lastGood` is nil once newer root metadata has withdrawn the keys behind it. `isLastGoodWithdrawn()` is true then: a root the app carries **may be older** than the
  withdrawn one. The next update that succeeds settles it.
- A root under which no bundle could verify is refused (`trustedRootInvalid`) and the last good one stays. One malformed entry beside good ones is passed over:
  `trustedRoot.skippedEntries` names it.
- Updates of one store run one at a time in a process, and end after `timeLimit`, a minute if nothing else is said, also when the transport hangs.
- Two small requests when nothing changed.
- Not here: targets that another role signs for, and RSA and ML-DSA keys. Sigstore uses neither for its trusted root.

## Not here

A bundle `sigstore-go` or `cosign` accepts may be refused here, with a typed reason (`bundleUnsupported`). The last column is what the
four Sigstore packages of near.ai's SDKs do: sigstore-go 1.4.2, sigstore-browser 0.3.1 (JS), sigstore 4.5 (Python), sigstore-verify 0.11 (Rust).

| | Those four |
| --- | --- |
| bundles v0.1 and v0.2 | read them; near.ai's JS asks for v0.3 alone where it verifies a file |
| a public key in place of the certificate | sigstore-go can, but not as near.ai calls it; the others need a certificate |
| signing | Go and Python can |
| several log entries or signatures, signing keys other than ECDSA P-256, name constraints, email identities | sigstore-go reads them, all but several signatures |

## Timestamps

- **A timestamp that gives the bundle its time** is verified: it is over this bundle's signature, by the one certificate a timestamp authority of the
  root names for that, which is for timestamps alone and valid then. Read is the one form Sigstore's authority writes: one signer, ECDSA, whole seconds.
  Anything else is `timestampInvalid`, and more than one timestamp is `bundleUnsupported`.
- **To rely on the log alone**, make the `Verifier` with `requiresLogTime: true`. Every bundle that only an authority dates is then refused, so every Rekor v2 entry.
- **A timestamp beside the log's time** is not verified and not trusted: the certificate must also be valid at the time it states, and a second
  one, one that can't be read, or any beside a statement is refused. That is stricter than `sigstore-go`, which ignores one that doesn't verify.

## What a verified bundle means

The signer the policy names signed the artifact with this SHA-256, or a statement about it. Under a GitHub workflow policy it was a run
of that repository, at the ref and commit `source` names. Sigstore's log and certificate authority, as the trusted root names them, vouch
for the signer, and the log or a timestamp authority for the time.

Left to the caller:

- **The trusted root.** The one the package carries goes stale: new keys are refused, and a key Sigstore withdraws stays trusted, until the caller passes a newer one or
  keeps it up to date.
- **The statement's type and predicate.** The statement is signed, not judged: compare what it claims.
- **The source, unless the policy is a GitHub workflow's.** Then it is only what the certificate says of the run, or nil.
- **Which attestation is wanted.** An old one stays valid. Give `ref` or `commit` to ask for one build.

The exact rules are in the code, at each check. In the repository this folder grew up in they are listed in
`workbench/docs/HIGH_LEVEL_DESIGN.md`, section 2.9, "The accepted Sigstore set". "Upstream" in a comment is NEAR AI's inference SDK,
whose Go code (over `sigstore-go`) decides what a right answer is.

## How the SDK uses it

`NearAIInferenceSDK` compiles this folder as a target of its own manifest, not as a package dependency by path, because
SwiftPM refuses that in a package an app fetches by URL. `Package.swift` here serves the tests, the example and the day the
folder becomes a repository: then the SDK's manifest names the repository instead of the target. To move it, copy the folder
with its links followed (`cp -RL`): `Fixtures/` links to the repository's test data. Nothing here imports the SDK.

### The shared reader

`Shared/GoJSON.swift` and `Shared/RawJSON.swift` are the SDK's JSON reader, the same files byte for byte, and
`Shared/Excerpts.swift` holds a few of its functions word for word (hex, SHA-256). The reader is most of the SDK's wire
format, so it doesn't belong to a Sigstore package, and a third package for it would be one more thing to publish. A test of
the SDK (`SigstorePackageTests`) fails when a copy differs: change the SDK's file, then copy it here.

## Tests

`swift test` in this folder, or in the repository's root with everything else. The bundles, each wrong in one way, and the
expected reasons are the shared cases that NEAR AI's Go SDK, this package and the SDK's Kotlin verifier all answer. `Fixtures/signers` holds three
bundles of other signers and their root, made with test keys by the trial's generator (`workbench/tools/library-trials/sigstore`).

## Licence

MIT (`LICENSE`); `NOTICE` names what it is ported from. It uses swift-asn1 (Apache License 2.0) to read DER,
and for hashes and signatures CryptoKit on Apple's systems and swift-crypto (Apache License 2.0) on Linux.
