#!/usr/bin/env python3
"""check_sdk_pins fails on any disagreement between the app's WasmKit pins and the SDK's, and on any package the app
does not pin by revision; other version differences only note."""

import json
import os
import tempfile
import unittest

from check_sdk_pins import APP_RESOLVED, PROJECT, SDK_DIR, SDK_RESOLVED, TRUST_RESOLVED, VENDORED, check, tree_hash

WASMKIT, CRYPTO = "b6272c1b4ce19c32adefa6ea2a487665d7d1d000", "df01f95c89b1e93435419ed15ffd51c9d98293db"
SECP = "ba04e9db3567bf345af7334b8e9be5727a73cc42"
READERS = {"yams": "ec58c1dfc0eed69642d2a68458449e72edcdcabf", "swift_asn1": "298eca20ac3bff311aea140d21ee221f1cc04460"}


def resolved(**revisions):
    return {"pins": [{"identity": k.replace("_", "-"), "kind": "remoteSourceControl", "location": "x",
                      "state": {"revision": v, "version": "1"}} for k, v in {**READERS, **revisions}.items()], "version": 3}


def project(wasmkit=WASMKIT):
    return (f'repositoryURL = "https://github.com/swiftwasm/WasmKit.git";\n\t\t\trequirement = {{\n'
            f'\t\t\t\tkind = revision;\n\t\t\t\trevision = {wasmkit};\n\t\t\t}};')


def vendored(tree):
    return f"| Field | Value |\n| --- | --- |\n| Tree hash | `{tree}` |\n"


class CheckSDKPins(unittest.TestCase):
    def repo(self, app, sdk, pbx, trust="same", record=True):
        d = tempfile.mkdtemp()
        files = [(APP_RESOLVED, json.dumps(app)), (SDK_RESOLVED, json.dumps(sdk)), (PROJECT, pbx)]
        if trust is not None:
            files.append((TRUST_RESOLVED, json.dumps(sdk if trust == "same" else trust)))
        for rel, body in files:
            os.makedirs(os.path.dirname(os.path.join(d, rel)), exist_ok=True)
            with open(os.path.join(d, rel), "w") as f:
                f.write(body)
        if record:
            self.write(d, VENDORED, vendored(tree_hash(os.path.join(d, SDK_DIR))))
        return d

    @staticmethod
    def write(d, rel, body):
        os.makedirs(os.path.dirname(os.path.join(d, rel)), exist_ok=True)
        with open(os.path.join(d, rel), "w") as f:
            f.write(body)

    def test_agreement_passes(self):
        sdk = resolved(wasmkit=WASMKIT, swift_secp256k1=SECP, swift_crypto=CRYPTO)
        self.assertEqual(check(self.repo(sdk, sdk, project()))[0], [])

    def test_a_missing_app_pin_fails(self):
        sdk = resolved(wasmkit=WASMKIT, swift_secp256k1=SECP, swift_crypto=CRYPTO)
        problems, _ = check(self.repo(resolved(swift_secp256k1=SECP, swift_crypto=CRYPTO), sdk, project()))
        self.assertTrue(any(p.startswith("wasmkit:") for p in problems))

    def test_another_resolved_revision_fails(self):
        sdk = resolved(wasmkit=WASMKIT, swift_secp256k1=SECP, swift_crypto=CRYPTO)
        problems, _ = check(self.repo(resolved(wasmkit="0" * 40, swift_secp256k1=SECP, swift_crypto=CRYPTO), sdk, project()))
        self.assertTrue(any(p.startswith("wasmkit:") for p in problems))

    def test_another_secp256k1_fails(self):
        sdk = resolved(wasmkit=WASMKIT, swift_secp256k1=SECP, swift_crypto=CRYPTO)
        problems, _ = check(self.repo(resolved(wasmkit=WASMKIT, swift_secp256k1="0" * 40, swift_crypto=CRYPTO), sdk, project()))
        self.assertTrue(any(p.startswith("swift-secp256k1:") for p in problems))

    def test_another_reader_of_trust_path_files_fails(self):
        sdk = resolved(wasmkit=WASMKIT, swift_secp256k1=SECP, swift_crypto=CRYPTO)
        for name in READERS:
            other = resolved(wasmkit=WASMKIT, swift_secp256k1=SECP, swift_crypto=CRYPTO, **{name: "0" * 40})
            for repo in (self.repo(other, sdk, project()), self.repo(sdk, sdk, project(), trust=other)):
                self.assertTrue(any(p.startswith(name.replace("_", "-") + ":") for p in check(repo)[0]))

    def test_swift_crypto_is_linux_only_so_it_only_notes(self):
        sdk = resolved(wasmkit=WASMKIT, swift_secp256k1=SECP, swift_crypto=CRYPTO)
        problems, notes = check(self.repo(resolved(wasmkit=WASMKIT, swift_secp256k1=SECP, swift_crypto="0" * 40), sdk, project()))
        self.assertEqual(problems, [])
        self.assertTrue(any(n.startswith("swift-crypto:") for n in notes))
        # Xcode resolves (fetches) every package the SDK lists, whatever the platform: one missing is unpinned.
        self.assertEqual(len(check(self.repo(resolved(wasmkit=WASMKIT, swift_secp256k1=SECP), sdk, project()))[0]), 1)

    def test_a_package_the_sdk_resolves_must_be_pinned_by_the_app(self):
        sdk = resolved(wasmkit=WASMKIT, swift_secp256k1=SECP, swift_crypto=CRYPTO, swift_argument_parser="c" * 40)
        problems, _ = check(self.repo(resolved(wasmkit=WASMKIT, swift_secp256k1=SECP, swift_crypto=CRYPTO), sdk, project()))
        self.assertEqual(problems, ["swift-argument-parser: the SDK resolves it, " + APP_RESOLVED + " does not pin it"])

    def test_every_app_pin_needs_a_full_revision(self):
        sdk = resolved(wasmkit=WASMKIT, swift_secp256k1=SECP, swift_crypto=CRYPTO)
        app = resolved(wasmkit=WASMKIT, swift_secp256k1=SECP, swift_crypto=CRYPTO, swift_collections="")
        problems, _ = check(self.repo(app, sdk, project()))
        self.assertEqual(problems, ["swift-collections: " + APP_RESOLVED + " pins no full revision"])

    def test_the_real_pins_pass(self):
        problems, notes = check(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
        self.assertEqual(problems, [])

    def test_another_project_revision_fails(self):
        sdk = resolved(wasmkit=WASMKIT, swift_secp256k1=SECP, swift_crypto=CRYPTO)
        problems, _ = check(self.repo(sdk, sdk, project(wasmkit="1" * 40)))
        self.assertTrue(any("project.pbxproj" in p for p in problems))

    def test_nearaitrust_needs_its_own_resolved_file(self):
        sdk = resolved(wasmkit=WASMKIT, swift_secp256k1=SECP, swift_crypto=CRYPTO)
        problems, _ = check(self.repo(sdk, sdk, project(), trust=None))
        self.assertEqual(problems, [TRUST_RESOLVED + ": missing; NearAITrust's CI job would resolve WasmKit by tag"])

    def test_nearaitrust_wasmkit_must_be_the_sdks(self):
        sdk = resolved(wasmkit=WASMKIT, swift_secp256k1=SECP, swift_crypto=CRYPTO)
        problems, _ = check(self.repo(sdk, sdk, project(), trust=resolved(wasmkit="0" * 40, swift_secp256k1=SECP, swift_crypto=CRYPTO)))
        self.assertEqual(problems, [f"wasmkit: {TRUST_RESOLVED} has {'0' * 40}, the SDK resolved {WASMKIT}"])

    def test_nearaitrust_pins_every_sdk_package_by_revision(self):
        sdk = resolved(wasmkit=WASMKIT, swift_secp256k1=SECP, swift_crypto=CRYPTO)
        problems, _ = check(self.repo(sdk, sdk, project(), trust=resolved(wasmkit=WASMKIT, swift_secp256k1=SECP, swift_crypto="")))
        self.assertEqual(problems, [f"swift-crypto: {TRUST_RESOLVED} pins no full revision"])
        problems, _ = check(self.repo(sdk, sdk, project(), trust=resolved(wasmkit=WASMKIT, swift_secp256k1=SECP)))
        self.assertEqual(problems, [f"swift-crypto: the SDK resolves it, {TRUST_RESOLVED} does not pin it"])

    def test_the_vendored_tree_must_match_its_record(self):
        sdk = resolved(wasmkit=WASMKIT, swift_secp256k1=SECP, swift_crypto=CRYPTO)
        d = self.repo(sdk, sdk, project())
        self.assertEqual(check(d)[0], [])
        self.write(d, SDK_DIR + "/swift/Sources/Edited.swift", "// changed without a new record\n")
        problems, _ = check(d)
        self.assertEqual(len(problems), 1)
        self.assertTrue(problems[0].startswith(SDK_DIR + ": files hash to "))

    def test_build_output_is_not_part_of_the_tree(self):
        sdk = resolved(wasmkit=WASMKIT, swift_secp256k1=SECP, swift_crypto=CRYPTO)
        d = self.repo(sdk, sdk, project())
        self.write(d, SDK_DIR + "/.build/debug/x.o", "x")
        self.write(d, SDK_DIR + "/kotlin/build/out.jar", "x")
        self.assertEqual(check(d)[0], [])

    def test_a_missing_record_fails(self):
        sdk = resolved(wasmkit=WASMKIT, swift_secp256k1=SECP, swift_crypto=CRYPTO)
        problems, _ = check(self.repo(sdk, sdk, project(), record=False))
        self.assertEqual(problems, [VENDORED + ": missing; it records the SDK revision and tree hash"])

    def test_other_shared_pins_only_note(self):
        sdk = resolved(wasmkit=WASMKIT, swift_secp256k1=SECP, swift_crypto=CRYPTO, swift_syntax="a" * 40)
        app = resolved(wasmkit=WASMKIT, swift_secp256k1=SECP, swift_crypto=CRYPTO, swift_syntax="b" * 40)
        problems, notes = check(self.repo(app, sdk, project()))
        self.assertEqual(problems, [])
        self.assertEqual(len(notes), 1)


if __name__ == "__main__":
    unittest.main()
