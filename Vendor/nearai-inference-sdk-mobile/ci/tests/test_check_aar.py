"""Tests of the AAR check: it must fail on the thing it exists to catch.

    python3 -m unittest discover -s ci/tests
"""
import contextlib
import importlib.util
import io
import pathlib
import tempfile
import unittest
import warnings
import zipfile

ROOT = pathlib.Path(__file__).resolve().parents[2]


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, ROOT / path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


check_aar = load("check_aar", "ci/check-aar.py")


class CheckAarTests(unittest.TestCase):
    BASE = "ai/teemoon/nearai/verifier/"
    CLASSES = ("JsSandboxEngine.class", "VerifierEngine.class", "android/AndroidSandboxConnector.class", "android/AndroidVerifierEngine.class")
    SDK_CLASSES = check_aar.SDK_CLASSES

    def pinned(self):
        files = {}
        for directory in ("wasm", "engine-glue"):
            for name in check_aar.pins(directory):
                files[self.BASE + name] = (ROOT / directory / name).read_bytes()
        return files

    def check(self, core, classes=None, twice=(), sdk=None, sigstore=(check_aar.SIGSTORE,)):
        """Builds an AAR with `core` in libs/core.jar and the adapter classes in classes.jar; returns the failure text or None.
        `classes` may be a dict of entries; each (name, body) in `twice` is written to libs/core.jar a second time."""
        def jar(entries, again=()):
            data = io.BytesIO()
            with zipfile.ZipFile(data, "w") as z, warnings.catch_warnings():
                warnings.simplefilter("ignore")  # zipfile warns about the duplicate name; the AAR check must refuse it
                for name, body in list(entries.items()) + list(again):
                    z.writestr(name, body)
            return data.getvalue()

        with tempfile.TemporaryDirectory() as work:
            aar = pathlib.Path(work) / "library.aar"
            with zipfile.ZipFile(aar, "w") as z:
                adapter = classes if isinstance(classes, dict) else {self.BASE + c: b"" for c in (self.CLASSES[2:] if classes is None else classes)}
                if "android/InferenceClients.class" in (self.SDK_CLASSES if sdk is None else sdk):
                    adapter = dict(adapter, **{check_aar.SDK + "android/InferenceClients.class": b""})
                z.writestr("classes.jar", jar(adapter))
                z.writestr("libs/core.jar", jar(core, twice))
                z.writestr("libs/sdk.jar", jar({check_aar.SDK + c: b"" for c in (self.SDK_CLASSES if sdk is None else sdk) if not c.startswith("android/")}))
                z.writestr("libs/sigstore.jar", jar({c: b"" for c in sigstore}))
            try:
                with contextlib.redirect_stdout(io.StringIO()):
                    check_aar.main(str(aar))
            except SystemExit as failure:
                return str(failure.code)
            return None

    def core(self):
        return dict(self.pinned(), **{self.BASE + c: b"" for c in self.CLASSES[:2]})

    def test_the_pinned_files_pass(self):
        self.assertEqual(9, len(self.pinned()))
        self.assertIsNone(self.check(self.core()))

    def test_one_changed_byte_in_any_shipped_asset_fails(self):
        for name in self.pinned():
            core = self.core()
            body = bytearray(core[name])
            body[len(body) // 2] ^= 1
            core[name] = bytes(body)
            self.assertIn("not the pinned file: " + name[len(self.BASE):], self.check(core) or "passed")

    def test_a_missing_asset_fails(self):
        for name in self.pinned():
            core = self.core()
            del core[name]
            self.assertIn("missing: " + name[len(self.BASE):], self.check(core) or "passed")

    def test_an_asset_with_no_pin_fails(self):
        core = self.core()
        core[self.BASE + "other-glue.js"] = b"1"
        self.assertIn("assets with no pin", self.check(core) or "passed")

    def test_a_missing_engine_class_fails(self):
        core = self.core()
        del core[self.BASE + "JsSandboxEngine.class"]
        self.assertIn("missing: JsSandboxEngine.class", self.check(core) or "passed")
        self.assertIn("missing: android/AndroidVerifierEngine.class", self.check(self.core(), classes=self.CLASSES[2:3]) or "passed")

    def test_a_missing_sdk_class_fails(self):
        for missing in self.SDK_CLASSES:
            kept = [c for c in self.SDK_CLASSES if c != missing]
            self.assertIn("missing: " + missing, self.check(self.core(), sdk=kept) or "passed")
        self.assertIn("missing: the Sigstore module", self.check(self.core(), sigstore=()) or "passed")

    # A class loader serves the first copy of a resource it finds, and a zip reader the last entry of a name: with two copies,
    # the bytes that were hashed here need not be the bytes the engine reads. Any second copy fails, identical or not.
    def test_a_resource_in_two_jars_fails(self):
        for name, body in self.pinned().items():
            adapter = {self.BASE + c: b"" for c in self.CLASSES[2:]}
            adapter[name] = body
            self.assertIn("more than once: " + name, self.check(self.core(), classes=adapter) or "passed")
        changed = {self.BASE + c: b"" for c in self.CLASSES[2:]}
        changed[self.BASE + "verifier-glue.js"] = b"other"
        self.assertIn("more than once", self.check(self.core(), classes=changed) or "passed")

    def test_a_resource_twice_in_one_jar_fails(self):
        name = self.BASE + "verifier-glue.js"
        self.assertIn("more than once: " + name, self.check(self.core(), twice=[(name, b"other")]) or "passed")
        self.assertIn("more than once: " + name, self.check(self.core(), twice=[(name, self.core()[name])]) or "passed")

    def test_a_class_in_two_jars_fails(self):
        adapter = {self.BASE + c: b"" for c in self.CLASSES[1:]}
        self.assertIn("more than once: " + self.BASE + "VerifierEngine.class", self.check(self.core(), classes=adapter) or "passed")


if __name__ == "__main__":
    unittest.main()
