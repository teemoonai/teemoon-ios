#!/usr/bin/env python3
"""check_verifier_wiring.py — every Debug build optimizes near.ai's verifier.

    python3 -I .github/scripts/check_verifier_wiring.py [repo]

WasmKit interprets near.ai's verifier modules. Unoptimized it runs them past VerifierLimits.mobile's 15 s deadline,
so every verify on a Debug build ends deadlineExceeded (measured 2026-12-19 on the maintainer's Mac: the NearAITrust
suite in Debug, 25 issues in 29 tests; 781 s for the app's 129 selected tests without the xcconfig, 65 s with it).

Package targets read none of the app project's build settings or base xcconfigs: Xcode generates them into a
project of their own ("in target 'WasmKit' from project 'WasmKit'" in the log). Only the overriding layers reach
them: `-xcconfig` on the xcodebuild command line and XCODE_XCCONFIG_FILE in the environment. So:

  1. NearAIVerifierOptimized.xcconfig must still set -O and whole-module for the verifier's targets, by TARGET_NAME.
  2. Every xcodebuild in the repo's scripts, Makefile and CI that compiles (build, test, build-for-testing,
     analyze) without `-configuration Release` must pass it (literally, or through VERIFIER_XCCONFIG).
  3. The Makefile's `xcode` target (the IDE route) must still set XCODE_XCCONFIG_FILE to it.

check_test_log.py judges the other end: a log that compiled those targets unoptimized fails.
Lives under .github/ (not tools/): CI runs on the public repo, where tools/ does not exist.
"""
import glob
import os
import re
import sys

XCCONFIG = "Packages/NearAITrust/NearAIVerifierOptimized.xcconfig"
NAME = os.path.basename(XCCONFIG)
# The interpreter, its parser and the SDK: what a verify call spends its time in.
TARGETS = ("WasmKit", "WasmParser", "WasmTypes", "NearAIVerifier", "NearAIInferenceSDK")
SCANNED = ("Makefile", ".github/workflows/*.yml", ".github/workflows/*.yaml", "tools/**/*.sh", "scripts/**/*.sh",
           "ci_scripts/*.sh")
COMPILING = {"build", "test", "build-for-testing", "analyze", "installsrc", "install"}
XCODEBUILD = re.compile(r"(?<![\w./$-])xcodebuild(?![\w.-])")
END = re.compile(r"\|\||&&|[|;]|(?<![\w-])\d?>")


def logical_lines(text):
    """(first line number, joined text) per command, with backslash continuations joined and comments dropped."""
    out, buf, start = [], [], None
    for n, raw in enumerate(text.splitlines(), 1):
        if raw.lstrip().startswith("#") and not buf:
            continue
        if start is None:
            start = n
        line = raw.rstrip()
        if line.endswith("\\"):
            buf.append(line[:-1])
            continue
        buf.append(line)
        out.append((start, " ".join(buf)))
        buf, start = [], None
    if buf:
        out.append((start, " ".join(buf)))
    return out


def quoted(line, pos):
    """Whether pos is inside a shell string: an xcodebuild in an echo or log message is not a build."""
    state = None
    for i, c in enumerate(line[:pos]):
        if state is None and c in "'\"" and (i == 0 or line[i - 1] != "\\"):
            state = c
        elif c == state and (state == "'" or line[i - 1] != "\\"):
            state = None
    return state is not None


def unwired(text):
    """Line numbers of compiling, non-Release xcodebuild commands that do not pass the xcconfig."""
    bad = []
    for n, line in logical_lines(text):
        for m in XCODEBUILD.finditer(line):
            if quoted(line, m.start()):
                continue
            rest = line[m.end():]
            cut = END.search(rest)
            command = rest[:cut.start()] if cut else rest
            tokens = command.split()
            if not COMPILING & {t.strip("'\"") for t in tokens}:
                continue
            if re.search(r"-configuration\s+['\"]?Release\b", command):
                continue
            if NAME in command or "VERIFIER_XCCONFIG" in command:
                continue
            bad.append(n)
    return bad


def xcconfig_problems(text):
    problems = []
    settings = {}
    for line in text.splitlines():
        line = line.split("//", 1)[0].strip()
        if "=" in line:
            key, value = (s.strip() for s in line.split("=", 1))
            settings[key] = value
    if settings.get("SWIFT_OPTIMIZATION_LEVEL") != "$(NEARAI_OPT_$(TARGET_NAME):default=$(inherited))":
        problems.append("SWIFT_OPTIMIZATION_LEVEL no longer picks NEARAI_OPT_<target>")
    if settings.get("SWIFT_COMPILATION_MODE") != "$(NEARAI_WMO_$(TARGET_NAME):default=$(inherited))":
        problems.append("SWIFT_COMPILATION_MODE no longer picks NEARAI_WMO_<target>")
    for target in TARGETS:
        if settings.get(f"NEARAI_OPT_{target}") not in ("-O", "-Osize"):
            problems.append(f"{target} is not optimized (NEARAI_OPT_{target} = {settings.get(f'NEARAI_OPT_{target}')})")
        if settings.get(f"NEARAI_WMO_{target}") != "wholemodule":
            problems.append(f"{target} is not whole-module (NEARAI_WMO_{target} = {settings.get(f'NEARAI_WMO_{target}')})")
    return problems


def check(repo):
    problems = []
    path = os.path.join(repo, XCCONFIG)
    if not os.path.isfile(path):
        return [f"{XCCONFIG} is missing"]
    with open(path, encoding="utf-8") as f:
        problems += [f"{XCCONFIG}: {p}" for p in xcconfig_problems(f.read())]

    files = sorted({p for pattern in SCANNED for p in glob.glob(os.path.join(repo, pattern), recursive=True)})
    for p in files:
        with open(p, encoding="utf-8", errors="replace") as f:
            for n in unwired(f.read()):
                problems.append(f"{os.path.relpath(p, repo)}:{n}: a Debug xcodebuild without -xcconfig {XCCONFIG}")

    makefile = os.path.join(repo, "Makefile")
    if os.path.isfile(makefile):
        with open(makefile, encoding="utf-8") as f:
            text = f.read()
        if not re.search(r"^xcode:", text, re.M) or "XCODE_XCCONFIG_FILE" not in text:
            problems.append("Makefile: the `xcode` target no longer opens the IDE with XCODE_XCCONFIG_FILE")
        elif not re.search(r"^VERIFIER_XCCONFIG\s*=\s*" + re.escape(XCCONFIG) + r"\s*$", text, re.M):
            problems.append(f"Makefile: VERIFIER_XCCONFIG is not {XCCONFIG}")
    return problems


def main(argv):
    repo = argv[1] if len(argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
    problems = check(repo)
    for p in problems:
        print(f"FAIL: {p}")
    if not problems:
        print(f"check_verifier_wiring: ok — every Debug xcodebuild passes {XCCONFIG}; it optimizes {', '.join(TARGETS)}")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
