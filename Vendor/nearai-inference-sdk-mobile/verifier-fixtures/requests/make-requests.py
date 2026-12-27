#!/usr/bin/env python3
"""Write the cross-check's requests: one file per call, named <case>.<module>.json.

Every engine (WasmKit, the Android engine's glue under node, wasm2c) runs each file
through its raw module call, and workbench/cross-check/compare.py checks that the replies agree byte for
byte. The cases are the calls the Swift and Kotlin tests make, built from the same fixtures.

Standard library only. Usage: python3 verifier-fixtures/requests/make-requests.py OUT_DIR
"""
import json
import pathlib
import struct
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
FIX = ROOT / "verifier-fixtures"
TEST = ROOT / "test-fixtures"


def read(path):
    return path.read_bytes()


def compact(raw, at):
    """A SCALE compact integer at `at`: (value, next offset). The single-, two- and four-byte modes."""
    mode = raw[at] & 3
    if mode == 0:
        return raw[at] >> 2, at + 1
    if mode == 1:
        return int.from_bytes(raw[at:at + 2], "little") >> 2, at + 2
    if mode == 2:
        return int.from_bytes(raw[at:at + 4], "little") >> 2, at + 4
    raise ValueError("a big-integer compact length in an envelope")


def snp_report(raw):
    """The report and the embedded certificates of a dstack SCALE envelope for SEV-SNP (two leading bytes, then both)."""
    def read_bytes(at):
        length, at = compact(raw, at)
        return raw[at:at + length], at + length

    report, at = read_bytes(2)
    count, at = compact(raw, at)
    chain = []
    for _ in range(count):
        cert, at = read_bytes(at)
        chain.append(cert)
    return report, chain


def main(out):
    out.mkdir(parents=True, exist_ok=True)
    cases = {}

    turin = read(FIX / "rs/src/dstack/fixtures/turin.scale")
    embedded = read(TEST / "turin-with-chain.scale")
    milan = read(TEST / "milan.scale")
    crl = read(FIX / "rs/src/dstack/fixtures/turin.crl")
    vcek = read(FIX / "rs/src/dstack/fixtures/turin-vcek.pem")
    ask = read(FIX / "rs/src/snp/turin-ask.der")
    now, next_update = 1797292800, 1799456400

    def snp(name, request):
        cases[f"{name}.snp"] = request

    for name, raw in [
        ("prepare-turin", turin),
        ("prepare-turin-embedded", embedded),
        ("prepare-tdx-envelope", read(TEST / "tdx-quote.scale")),
        ("prepare-milan", milan),
        ("prepare-milan-v5", milan[:4] + struct.pack("<I", 5) + milan[8:]),
        ("prepare-milan-trailing", milan + b"\0"),
        ("prepare-custom-snp", read(TEST / "custom-snp.scale")),
        ("prepare-ff", b"\xff"),
    ]:
        snp(name, {"op": "prepare", "attestation": raw.hex()})

    # Upstream's module no longer takes the attestation for an SEV-SNP report: `prepare` hands back the report and its
    # embedded certificates, and `snp_collateral_paths` and `verify_snp_report` take those. The same split is made here from
    # the SCALE envelope, so the requests do not depend on any engine; workbench/tools/make-self-test-vectors.py checks it against the
    # module's own `prepare` reply.
    def report_fields(raw):
        report, chain = snp_report(raw)
        return {"report": report.hex(), "cert_chain": [cert.hex() for cert in chain]}

    def paths(name, raw):
        snp(name, dict({"op": "snp_collateral_paths"}, **report_fields(raw)))

    def verify(name, raw, crl_bytes, at, vcek_bytes=None, chain=None):
        request = dict({"op": "verify_snp_report"}, **report_fields(raw), now=at, crl=crl_bytes.hex())
        if vcek_bytes is not None:
            request["vcek"], request["chain"] = vcek_bytes.hex(), chain.hex()
        snp(name, request)

    below_minimum = bytearray(turin)
    below_minimum[4 + 0x180] -= 1  # the reported TCB's first component, one below (rs/src/dstack/tests.rs)
    paths("paths-turin", turin)
    paths("paths-turin-embedded", embedded)
    paths("paths-milan", milan)
    paths("paths-turin-below-minimum-tcb", bytes(below_minimum))

    tampered = bytearray(turin)
    tampered[4 + 0x2A0] ^= 1
    verify("verify-turin-detached", turin, crl, now, vcek, ask)
    verify("verify-turin-embedded", embedded, crl, now)
    verify("verify-turin-expired-crl", embedded, crl, next_update)
    verify("verify-turin-before-crl-expiry", turin, crl, next_update - 1, vcek, ask)
    verify("verify-turin-tampered", bytes(tampered), crl, now, vcek, ask)
    verify("verify-turin-wrong-vcek", turin, crl, now, ask, ask)
    verify("verify-turin-bad-crl", turin, b"\0", now, vcek, ask)
    verify("verify-milan", milan, crl, now)
    # a report with certificates neither embedded nor supplied
    verify("verify-turin-no-certificates", turin, crl, now)

    vector = json.loads((FIX / "derived/tdx-runtime-events-v2.json").read_text())
    for name, attestation, claims in [
        ("deploy-v2", vector["valid"]["attestation"], vector["claims"]),
        ("deploy-v2-tampered", vector["tampered_preimage"]["attestation"], vector["claims"]),
        ("deploy-v2-without-system-ready", vector["without_system_ready"]["attestation"], vector["claims"]),
        ("deploy-v2-without-events", vector["without_events"]["attestation"], vector["claims"]),
        ("deploy-v2-report-data", vector["valid"]["attestation"],
         dict(vector["claims"], report_data="12" + vector["claims"]["report_data"][2:])),
    ]:
        snp(name, {"op": "verify_deployment", "attestation": attestation,
                   "app_compose": vector["app_compose"], "claims": claims})

    quote = read(FIX / "go/internal/dcap/testdata/tdx_quote")
    collateral = json.loads((FIX / "go/internal/dcap/testdata/tdx_quote_collateral.json").read_text())
    tdx_now = 1752919234  # upstream's offlineFixture time for this collateral

    def dcap(name, operation, data, **extra):
        cases[f"{name}.dcap"] = dict({"operation": operation, "input": data.hex(), "now": 0}, **extra)

    # The PCK chain is PEM text inside the quote's certification data.
    start = quote.index(b"-----BEGIN CERTIFICATE-----")
    end = quote.rindex(b"-----END CERTIFICATE-----") + len(b"-----END CERTIFICATE-----")
    chain = quote[start:end]

    dcap("parse-quote", "parse", quote)
    dcap("parse-ff", "parse", b"\xff")
    dcap("parse-encrypted-ppid", "parse", read(TEST / "tdx-quote-encrypted-ppid"))
    dcap("pck-chain", "pck", chain)
    tampered_quote = bytearray(quote)
    tampered_quote[100] ^= 1
    for name, data, at, extra in [
        ("verify", quote, tdx_now, {}),
        ("verify-issued", quote, 1751328000, {}),
        ("verify-expired", quote, tdx_now + 2, {}),
        ("verify-late", quote, 1798761600, {}),
        ("verify-tampered", bytes(tampered_quote), tdx_now, {}),
        ("verify-untrusted-root", quote, tdx_now, {"root": b"untrusted root".hex()}),
        ("verify-forged-tcb-signer", quote, tdx_now,
         {"collateral": dict(collateral, tcb_info_issuer_chain=chain.decode())}),
    ]:
        dcap(name, "verify", data, **dict({"collateral": collateral, "now": at}, **extra))

    # Revocation, under a self-made root (workbench/tools/make-intel-revoked-fixtures.py): the control is refused only at the
    # quote's PCK chain, the other two for the certificate their CRL revokes.
    revoked = FIX / "derived/intel-revoked"
    for name in ("nothing-revoked", "tcb-signer-revoked", "root-revoked"):
        dcap(f"verify-own-root-{name}", "verify", quote, collateral=json.loads((revoked / f"collateral.{name}.json").read_text()),
             now=1751328000, root=read(revoked / "root.der").hex())

    for name, request in cases.items():
        (out / f"{name}.json").write_text(json.dumps(request, separators=(",", ":")))
    print(f"{len(cases)} requests in {out}")


if __name__ == "__main__":
    main(pathlib.Path(sys.argv[1]))
