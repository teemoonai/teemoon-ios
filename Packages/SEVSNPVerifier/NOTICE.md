# SEVSNPVerifier: sources and licences

The verification steps are a Swift port of dstack's `sev-snp-qvl` and of the SEV-SNP parts of `dstack-attest` and
`dstack-types` (github.com/Dstack-TEE/dstack, Apache-2.0, © Phala Network), read at the 2026-12-17 head of that
repository. The report layout and policy bits follow the `sev` crate (github.com/virtee/sev, Apache-2.0) and AMD's
SEV-SNP ABI specification.

`Tests/SEVSNPVerifierTests/Fixtures/dstack_*` are test vectors copied from `dstack/dstack-attest/tests/`.

`Sources/SEVSNPVerifier/AMDRootKeys.swift` holds AMD's three root certificates. Their SHA-256 values were compared
on 2026-12-17 with the roots `https://kdsintf.amd.com/vcek/v1/{Milan,Genoa,Turin}/cert_chain` serves: all three match.

The ported parts and the copied vectors stay under Apache-2.0: see `LICENSE-APACHE-2.0`.
