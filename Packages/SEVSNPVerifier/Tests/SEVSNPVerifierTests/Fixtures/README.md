# SEV-SNP fixtures

`dstack_*`: AMD SEV-SNP attestations and their ASK/VCEK certificates from dstack's own test suite
(`dstack/dstack-attest/tests/` in github.com/Dstack-TEE/dstack, Apache-2.0, © Phala Network). The Turin one is a
version 5 report from firmware 1.58; the Milan one is version 3 (dstack's fixture note says 2; the bytes say 3). The certificates were
fetched from AMD's key server by dstack and never expire for a given chip and TCB.

`nearai_dsv41_1214_snp_20261217.json`: the eight `dstack_attestation` blobs near.ai's gateway listed for
DeepSeek-V4.1-Flash-1214 and -1214-abliterated on 2026-12-17, with the key and nonce each must carry. near.ai sends
no certificates with them.

`amd_turin_vcek_<chip id>.der` and `amd_turin_20261217.crl`: the VCEKs for those four chips at their reported TCB
(fmc 1, bootloader 3, tee 3, snp 8, microcode 118) and the Turin revocation list, fetched from
`https://kdsintf.amd.com/vcek/v1/Turin/` on 2026-12-17. The Turin ASK the key server serves is byte-identical to
`dstack_turin_v5_ask.pem`.

`amd_milan_20261027.crl`: AMD's Milan revocation list as dstack's test suite carries it
(`dstack/sev-snp-qvl/testdata/amd-milan.crl`): signed by ARK-Milan, current 2026-10-27 to 2026-12-09, revoking nothing.

`synthetic_*`: a throwaway root, intermediate and revocation lists made for these tests with a key that was
discarded (organisation "teemoon test, not AMD"). They exist because nobody but AMD can sign a list that revokes a
real ASK. They chain to nothing the verifier trusts.

`nearai_dsv41_1214_direct_20261217.json`: the same day's answer from each model's own host
(`deepseek-v4-1-flash-1214[-abliterated].completions.near.ai`), the leg the app reads first. `intel_quote` is empty
there too. `nearai_dsv41_1214_app_compose.json` is the app compose every one of these entries served.

`synthetic_pinned_1214.json`: the four captured 1214 attestations with `key_provider_id` written into their launch
documents (`pinned`), the same four with none (`unnamed`), the first with another id, an empty id, and `key_provider`
"local", plus node-report, TLS-probe and unlisted-guest legs, each re-signed under a throwaway root, intermediate
and chip key (organisation "teemoon test, not AMD") by `tools/make_snp_pinned_fixture.py`. The keys were discarded.
Only a test that passes this root through the package-internal `rootPEM` seam verifies them; under AMD's pinned
root they are refused.
