"""Tests for ci/android-api-scan.py.  python3 -m unittest discover -s ci/tests"""
import contextlib
import importlib.util
import io
import os
import struct
import tempfile
import unittest
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
FIXTURE = os.path.join(HERE, "fixtures", "api-versions-37.xml")
_spec = importlib.util.spec_from_file_location("android_api_scan", os.path.join(HERE, "..", "android-api-scan.py"))
scan = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(scan)


def class_file(this, calls):
    """A class file holding only a constant pool: `this` and a Methodref for each (owner, name, type)."""
    pool = []

    def add(entry):
        pool.append(entry)
        return len(pool)

    def utf8(text):
        data = text.encode()
        return add(struct.pack(">BH", 1, len(data)) + data)

    def cls(name):
        return add(struct.pack(">BH", 7, utf8(name)))

    this_index = cls(this)
    cls("java/lang/Object")
    for owner, name, descriptor in calls:
        owner_index = cls(owner)
        nat = add(struct.pack(">BHH", 12, utf8(name), utf8(descriptor)))
        add(struct.pack(">BHH", 10, owner_index, nat))
    header = struct.pack(">IHHH", 0xCAFEBABE, 0, 52, len(pool) + 1)
    return header + b"".join(pool) + struct.pack(">HH", 0x21, this_index)


def run_scan(min_sdk, calls, plain_jar=False, lib_calls=None):
    """(exit code, stdout + stderr) of the script on an AAR, or a plain jar, with one class making `calls`.

    With `lib_calls`, the class also refers to demo/Lib, a class of a --lib jar that makes those calls.
    """
    with tempfile.TemporaryDirectory() as work:
        if lib_calls is not None:
            calls = calls + [("demo/Lib", "go", "()V")]
        jar = io.BytesIO()
        with zipfile.ZipFile(jar, "w") as z:
            z.writestr("demo/Caller.class", class_file("demo/Caller", calls))
        argv = ["android-api-scan.py", "--min-sdk", str(min_sdk), "--api-versions", FIXTURE]
        if plain_jar:
            root = os.path.join(work, "demo.jar")
            with open(root, "wb") as f:
                f.write(jar.getvalue())
            argv += ["--jar", root]
        else:
            root = os.path.join(work, "demo.aar")
            with zipfile.ZipFile(root, "w") as z:
                z.writestr("classes.jar", jar.getvalue())
            argv += ["--aar", root]
        if lib_calls is not None:
            lib = os.path.join(work, "lib.jar")
            with zipfile.ZipFile(lib, "w") as z:
                z.writestr("demo/Lib.class", class_file("demo/Lib", lib_calls))
                z.writestr("demo/Unreached.class", class_file("demo/Unreached", [("java/util/Fresh", "run", "()V")]))
            argv += ["--lib", lib]
        out = io.StringIO()
        code = 0
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
            saved, scan.sys.argv = scan.sys.argv, argv
            try:
                scan.main()
            except SystemExit as stop:
                code = stop.code or 0
            finally:
                scan.sys.argv = saved
        return code, out.getvalue()


class ApiLevelTests(unittest.TestCase):
    def test_reads_levels_with_a_minor_version(self):
        api = scan.read_api(FIXTURE)
        self.assertEqual(scan.member_since(api, "java/util/Old", "whole()V"), scan.parse_level("1"))
        self.assertEqual(scan.member_since(api, "java/util/Old", "major()V"), scan.parse_level("37"))
        self.assertEqual(scan.member_since(api, "java/util/Fresh", "run()V"), scan.parse_level("37"))

    def test_a_minor_release_is_above_its_major_level(self):
        self.assertEqual(scan.parse_level("37.0"), scan.parse_level("37"))
        self.assertGreater(scan.parse_level("36.1"), scan.parse_level("36"))
        self.assertLess(scan.parse_level("36.1"), scan.parse_level("37"))

    def test_passes_calls_at_or_below_min_sdk(self):
        code, out = run_scan(37, [("java/util/Old", "whole", "()V"), ("java/util/Fresh", "run", "()V")])
        self.assertEqual(code, 0, out)

    def test_fails_calls_above_min_sdk(self):
        code, out = run_scan(36, [("java/util/Old", "minor", "()V"), ("java/util/Old", "major", "()V")])
        self.assertEqual(code, 1, out)
        self.assertIn("java/util/Old.minor()V needs API 36.1", out)
        self.assertIn("java/util/Old.major()V needs API 37", out)
        self.assertIn("java/util/Fresh needs API 37", run_scan(36, [("java/util/Fresh", "run", "()V")])[1])

    def test_a_plain_jar_is_scanned_like_an_aar(self):
        # The high-level SDK ships as a jar beside the AAR; its classes are roots too.
        code, out = run_scan(36, [("java/util/Old", "major", "()V")], plain_jar=True)
        self.assertEqual(code, 1, out)
        self.assertIn("demo/Caller: java/util/Old.major()V needs API 37", out)
        code, out = run_scan(37, [("java/util/Old", "major", "()V")], plain_jar=True)
        self.assertEqual(code, 0, out)
        self.assertIn("checked 1 classes", out)

    def test_a_library_class_is_checked_only_when_a_root_reaches_it(self):
        code, out = run_scan(36, [], plain_jar=True, lib_calls=[("java/util/Old", "major", "()V")])
        self.assertEqual(code, 1, out)
        self.assertIn("demo/Lib: java/util/Old.major()V needs API 37", out)
        self.assertNotIn("demo/Unreached", out)

    def test_nothing_to_start_from_is_an_error(self):
        saved, scan.sys.argv = scan.sys.argv, ["android-api-scan.py", "--min-sdk", "26", "--api-versions", FIXTURE]
        try:
            with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as stop:
                scan.main()
            self.assertNotEqual(stop.exception.code, 0)
        finally:
            scan.sys.argv = saved


if __name__ == "__main__":
    unittest.main()
