#!/usr/bin/env python3
"""The Debug-optimized verifier guards: check_verifier_wiring.py (every Debug xcodebuild passes the xcconfig) and
check_test_log.py's verifier check (a log that compiled WasmKit or the SDK -Onone fails).

    cd tools && python3 test_check_verifier_optimized.py
"""
import os
import shutil
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPTS = os.path.join(HERE, "..", ".github", "scripts")
sys.path.insert(0, SCRIPTS)

import check_test_log  # noqa: E402
import check_verifier_wiring as wiring  # noqa: E402

XC = wiring.XCCONFIG
REAL_XCCONFIG = os.path.join(HERE, "..", XC)

MAKEFILE = f"""VERIFIER_XCCONFIG = {XC}
XCTEST = xcodebuild test -project teemoon.xcodeproj -scheme teemoon \\
\t-destination 'platform=iOS Simulator,name=$(SIM)' -xcconfig $(VERIFIER_XCCONFIG)
xcode:
\tlaunchctl setenv XCODE_XCCONFIG_FILE "$(CURDIR)/$(VERIFIER_XCCONFIG)"
"""


class Wiring(unittest.TestCase):
    def repo(self, files, xcconfig=None):
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d)
        os.makedirs(os.path.join(d, os.path.dirname(XC)))
        if xcconfig is None:
            shutil.copy(REAL_XCCONFIG, os.path.join(d, XC))
        else:
            with open(os.path.join(d, XC), "w") as f:
                f.write(xcconfig)
        files = {"Makefile": MAKEFILE, **files}
        for rel, body in files.items():
            os.makedirs(os.path.dirname(os.path.join(d, rel)) or d, exist_ok=True)
            with open(os.path.join(d, rel), "w") as f:
                f.write(body)
        return d

    def test_the_repo_passes(self):
        self.assertEqual(wiring.check(os.path.join(HERE, "..")), [])

    def test_a_debug_test_run_without_the_xcconfig_fails(self):
        sh = "cd repo\nxcodebuild test -project teemoon.xcodeproj -scheme teemoon \\\n  -destination 'id=1' \\\n  -only-testing:teemoonTests | tee log\n"
        problems = wiring.check(self.repo({"tools/run.sh": sh}))
        self.assertEqual(len(problems), 1)
        self.assertIn("tools/run.sh:2", problems[0])

    def test_build_for_testing_and_ci_yaml_are_covered(self):
        yml = "      run: |\n        xcodebuild build-for-testing \\\n          -project teemoon.xcodeproj \\\n          -destination \"$DEST\"\n"
        problems = wiring.check(self.repo({".github/workflows/test.yml": yml}))
        self.assertTrue(any(".github/workflows/test.yml:2" in p for p in problems))

    def test_passing_it_through_a_variable_or_literally_is_fine(self):
        a = f"xcodebuild test -scheme teemoon -xcconfig {XC} -destination 'id=1'\n"
        b = 'xcodebuild test -scheme teemoon -destination "id=$U" ${VERIFIER_XCCONFIG[@]+"${VERIFIER_XCCONFIG[@]}"}\n'
        self.assertEqual(wiring.check(self.repo({"scripts/a.sh": a, "scripts/b.sh": b})), [])

    def test_release_builds_messages_and_non_compiling_calls_are_not_judged(self):
        sh = "\n".join([
            "xcodebuild build -scheme teemoon -configuration Release -destination 'generic/platform=iOS Simulator'",
            'echo "next: xcodebuild test … 2>&1 | tee test.log"',
            "# xcodebuild test in a comment",
            "xcodebuild test-without-building -scheme teemoon -destination 'id=1'",
            "xcodebuild -project p -scheme s -showBuildSettings",
            "grep -c x $WORK/xcodebuild.log",
            "xcodebuild -create-xcframework -framework a -output b",
        ]) + "\n"
        self.assertEqual(wiring.check(self.repo({"tools/x.sh": sh})), [])

    def test_an_xcconfig_that_stops_optimizing_a_target_fails(self):
        with open(REAL_XCCONFIG) as f:
            text = f.read()
        for edit in (("NEARAI_OPT_WasmKit = -O", "NEARAI_OPT_WasmKit = -Onone"),
                     ("NEARAI_WMO_NearAIInferenceSDK = wholemodule", ""),
                     ("SWIFT_OPTIMIZATION_LEVEL = $(NEARAI_OPT_$(TARGET_NAME):default=$(inherited))", "")):
            self.assertIn(edit[0], text)
            problems = wiring.check(self.repo({}, xcconfig=text.replace(edit[0], edit[1])))
            self.assertEqual(len(problems), 1, (edit, problems))

    def test_the_ide_route_must_stay(self):
        problems = wiring.check(self.repo({"Makefile": MAKEFILE.split("xcode:")[0]}))
        self.assertTrue(any("XCODE_XCCONFIG_FILE" in p for p in problems))


SWIFTC = "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc"


def driver(target, flags):
    return [f"SwiftDriver {target} normal arm64 com.apple.xcode.tools.swift.compiler (in target '{target}' from project 'WasmKit')",
            "    cd /Users/x/DerivedData/SourcePackages/checkouts/WasmKit",
            f"    builtin-SwiftDriver -- {SWIFTC} -module-name {target} {flags} -enforce-exclusivity\\=checked @/x/{target}.SwiftFileList",
            ""]


SUMMARY = ["** TEST SUCCEEDED **"]


class LogCheck(unittest.TestCase):
    def test_optimized_whole_module_passes_and_says_so(self):
        lines = driver("WasmKit", "-O -whole-module-optimization") + driver("NearAIInferenceSDK", "-Onone -O -wmo")
        problems, notes = check_test_log.verifier_build(lines + SUMMARY)
        self.assertEqual(problems, [])
        self.assertIn("verifier compiled optimized: NearAIInferenceSDK, WasmKit", notes)

    def test_onone_fails(self):
        lines = driver("WasmKit", "-Onone") + driver("WasmParser", "-O -whole-module-optimization")
        problems, _ = check_test_log.verifier_build(lines)
        self.assertEqual(len(problems), 1)
        self.assertIn("WasmKit was compiled -Onone", problems[0])

    def test_per_file_compiles_without_whole_module_fail(self):
        problems, _ = check_test_log.verifier_build(driver("WasmTypes", "-O -incremental"))
        self.assertEqual(len(problems), 1)
        self.assertIn("whole-module", problems[0])

    def test_other_targets_and_logs_that_compiled_nothing_are_not_judged(self):
        self.assertEqual(check_test_log.verifier_build(driver("teemoon", "-Onone") + SUMMARY), ([], []))
        self.assertEqual(check_test_log.verifier_build(SUMMARY), ([], []))

    def test_a_step_without_readable_flags_only_notes(self):
        lines = ["SwiftDriver WasmKit normal arm64 (in target 'WasmKit' from project 'WasmKit')", "    cd /x", ""]
        problems, notes = check_test_log.verifier_build(lines)
        self.assertEqual(problems, [])
        self.assertTrue(notes[0].startswith("note: WasmKit"))

    def test_main_fails_a_green_log_with_an_unoptimized_verifier(self):
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d)
        path = os.path.join(d, "x.log")
        with open(path, "w") as f:
            f.write("\n".join(driver("NearAIInferenceSDK", "-Onone") + SUMMARY) + "\n")
        self.assertEqual(check_test_log.main(path), 1)
        with open(path, "w") as f:
            f.write("\n".join(driver("NearAIInferenceSDK", "-O -whole-module-optimization") + SUMMARY) + "\n")
        self.assertEqual(check_test_log.main(path), 0)


if __name__ == "__main__":
    unittest.main()
