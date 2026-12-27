#!/usr/bin/env python3
"""check_test_log.py — an xcodebuild test log is green only if its summary says
passed AND no test host crashed on the way there.

    python3 -I .github/scripts/check_test_log.py <xcodebuild.log>

xcodebuild relaunches a crashed test host ("Restarting after unexpected exit,
crash, or test timeout; summary will include totals from previous launches.")
and can still end "** TEST SUCCEEDED **" / "Test run with N tests passed". That
crash is a failure: this exits 1 and names the test(s) running when it happened.
It also exits 1 on a failed summary and on a log with no summary at all, and on a
log that compiled near.ai's verifier (WasmKit, its parser, the SDK) unoptimized:
those builds miss the verifier's 15 s deadline (check_verifier_wiring.py). A log
that did not compile them (incremental, -quiet, test-without-building) is not judged.

Lives under .github/ (not tools/) because .github is in the publish set and CI
runs on the public repo, where tools/ does not exist.
"""
import re
import sys

RESTART = "Restarting after unexpected exit"
# XCTest: Test Case '-[Mod.Class testX]' started.   Swift Testing: <sym> Test foo() started.
XC = re.compile(r"Test Case '([^']+)' (started|passed|failed|skipped)")
ST_START = re.compile(r"\bTest (.+?) started\.\s*$")
ST_END = re.compile(r"\bTest (.+?) (passed|failed|skipped)\b")
PASSED = [re.compile(p) for p in (
    r"\*\* TEST (EXECUTE )?SUCCEEDED \*\*",
    r"\bTest run with \d+ tests?\b.* passed\b",
    r"\bExecuted \d+ tests?, with 0 failures\b",
)]
FAILED = [re.compile(p) for p in (
    r"\*\* (TEST|BUILD|TEST EXECUTE) FAILED \*\*",
    r"\bTest run with \d+ tests?\b.* failed\b",
    r"\bExecuted \d+ tests?, with [1-9]\d* failures?\b",
)]

# Targets must compile -O and whole-module in every configuration (NearAIVerifierOptimized.xcconfig).
VERIFIER_TARGETS = ("WasmKit", "WasmParser", "WasmTypes", "NearAIVerifier", "NearAIInferenceSDK")
STEP = re.compile(r"^Swift\S*.*\(in target '([^']+)' from project '[^']+'\)")
OPT = re.compile(r"(?<!\S)-O(none|size|unchecked)?(?!\S)")
WMO = re.compile(r"(?<!\S)(-whole-module-optimization|-wmo)(?!\S)")


def verifier_build(lines):
    """(problems, notes) about how this log compiled the verifier's targets."""
    good, bad, unread = set(), {}, set()
    i = 0
    while i < len(lines):
        m = STEP.match(lines[i])
        i += 1
        if not m or m.group(1) not in VERIFIER_TARGETS:
            continue
        target, step, command = m.group(1), lines[i - 1].split()[0], None
        while i < len(lines) and lines[i].strip() and not STEP.match(lines[i]):
            if re.search(r"(?<![\w-])(swiftc|swift-frontend)(?!\S)", lines[i]) and OPT.search(lines[i]):
                command = lines[i]
            i += 1
        if command is None:
            unread.add(target)
        elif OPT.findall(command)[-1] == "none":
            bad.setdefault(target, f"{target} was compiled -Onone ({step})")
        elif step == "SwiftDriver" and not WMO.search(command):
            bad.setdefault(target, f"{target} was compiled without whole-module optimization")
        else:
            good.add(target)
    problems = [f"{why}: every Debug build passes -xcconfig Packages/NearAITrust/NearAIVerifierOptimized.xcconfig"
                for why in bad.values()]
    notes = [f"verifier compiled optimized: {', '.join(sorted(good))}"] if good and not bad else []
    notes += [f"note: {t} was compiled but its compiler flags are not in the log; not judged"
              for t in sorted(unread - good - set(bad))]
    return problems, notes


def main(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            lines = f.read().splitlines()
    except OSError as e:
        print(f"check_test_log: FAIL — cannot read {path}: {e}")
        return 1

    running = {}          # name -> line number, started and not yet finished
    last_started = None
    restarts = []         # (line number, line, [tests running], last started)
    passed = failed = False
    for n, line in enumerate(lines, 1):
        if RESTART in line:
            restarts.append((n, line.strip(), sorted(running, key=running.get), last_started))
            running.clear()
            continue
        m = XC.search(line)
        if m:
            name, verb = m.groups()
        else:
            name = verb = None
            if "Test Suite" not in line:
                if (m := ST_START.search(line)):
                    name, verb = m.group(1), "started"
                elif (m := ST_END.search(line)):
                    name, verb = m.groups()
        if name and name != "run":  # "◇ Test run started." is the whole run, not a test
            if verb == "started":
                running[name] = n
                last_started = name
            else:
                running.pop(name, None)
        passed |= any(p.search(line) for p in PASSED)
        failed |= any(p.search(line) for p in FAILED)

    problems, notes = verifier_build(lines)
    for n, line, live, last in restarts:
        who = ", ".join(live) if live else (last or "(no test had started)")
        problems.append(f"line {n}: the test host crashed and was relaunched while running: {who}\n"
                        f"    {line}")
    if not passed and not failed:
        problems.append("no test summary in the log (no '** TEST SUCCEEDED/FAILED **', "
                        "'Test run with …', or 'Executed … tests') — the run did not finish")
    elif failed:
        problems.append("the summary reports a failure")

    for note in notes:
        print(f"check_test_log: {note}")
    if problems:
        print(f"check_test_log: FAIL — {path}")
        for p in problems:
            print("  " + p)
        if restarts and passed and not failed:
            print("  (xcodebuild's summary reads passed: it counts the relaunched host only)")
        return 1
    print(f"check_test_log: ok — {path} (summary passed, no host restarts)")
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: check_test_log.py <xcodebuild.log>")
    sys.exit(main(sys.argv[1]))
