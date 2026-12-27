#!/usr/bin/env python3
"""The app runs near.ai's SDK on the engine and the secp256k1 it was tested with: fail unless they agree.

    python3 -I tools/check_sdk_pins.py [repo]

WasmKit (the interpreter that runs the wasm modules) must be at the same revision in the app's Package.resolved, in
the project's revision pin, and in the vendored SDK's Package.resolved. libsecp256k1 (key agreement and the recovery of
a receipt's signer) must be at the SDK's revision in both Package.resolved files; the project names it only if it links
it itself. Yams and swift-asn1 (the readers of Compose files and of Intel's certificates, tried against one version
each) must be at the SDK's revision in both files too. Every package the SDK resolves must also be
pinned, by a full revision, in the app's Package.resolved, and so must every app pin: a package that resolves at
build time from a version range alone is a package nobody reviewed.

NearAITrust's own Package.resolved (its CI job resolves from it) must pin the same packages by full revision, those four
at the SDK's revision. The vendored SDK's files must hash to the tree hash its VENDORED.md records.

The SDK's other packages only note a different version, because none of them is compiled into the app's verifier:
swift-crypto links on Linux only (Apple platforms hash with CryptoKit); swift-argument-parser and
swift-syntax are used only by WasmKit's command-line and WIT tools, never by the WasmKit library product the SDK links.
"""
import hashlib
import json
import os
import re
import sys

TRUST_PATH = ("wasmkit", "swift-secp256k1", "yams", "swift-asn1")
# Pinned by revision in the project file as well: the engine that runs trust-path code.
PROJECT_PINS = ("wasmkit",)
APP_RESOLVED = "teemoon.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
SDK_RESOLVED = "Vendor/nearai-inference-sdk-mobile/Package.resolved"
PROJECT = "teemoon.xcodeproj/project.pbxproj"
TRUST_RESOLVED = "Packages/NearAITrust/Package.resolved"
SDK_DIR = "Vendor/nearai-inference-sdk-mobile"
VENDORED = SDK_DIR + "/VENDORED.md"
# Never part of the vendored tree: build output and editor state, and the record itself.
SKIP_DIRS = {".build", ".swiftpm", ".gradle", "build", "xcuserdata"}
SKIP_FILES = {"VENDORED.md", ".DS_Store"}


def pins(path):
    with open(path) as f:
        return {p["identity"]: p for p in json.load(f)["pins"]}


def identity(url):
    name = url.rstrip("/").rsplit("/", 1)[-1]
    return (name[:-4] if name.endswith(".git") else name).lower()


def project_revisions(path):
    """identity -> revision for every remote package the project pins by revision."""
    with open(path) as f:
        text = f.read()
    out = {}
    for url, body in re.findall(r'repositoryURL = "([^"]+)";\s*requirement = \{(.*?)\};', text, re.S):
        if re.search(r"kind = revision;", body):
            m = re.search(r"revision = ([0-9a-f]{40});", body)
            if m:
                out[identity(url)] = m.group(1)
    return out


REVISION = re.compile(r"[0-9a-f]{40}")
TREE_LINE = re.compile(r"^\| Tree hash \| `([0-9a-f]{64})` \|$", re.M)


def tree_hash(root):
    """SHA-256 of `sha256sum`'s lines for every file under `root`, sorted by path (see VENDORED.md for the shell form)."""
    lines = []
    for here, dirs, files in os.walk(root):
        dirs[:] = [d for d in dirs if d not in SKIP_DIRS]
        for name in files:
            if name in SKIP_FILES:
                continue
            path = os.path.join(here, name)
            with open(path, "rb") as f:
                digest = hashlib.sha256(f.read()).hexdigest()
            lines.append((os.path.relpath(path, root).replace(os.sep, "/"), digest))
    body = "".join(f"{digest}  {rel}\n" for rel, digest in sorted(lines, key=lambda x: x[0].encode()))
    return hashlib.sha256(body.encode()).hexdigest()


def check_vendored(repo, problems):
    path = os.path.join(repo, VENDORED)
    if not os.path.exists(path):
        problems.append(f"{VENDORED}: missing; it records the SDK revision and tree hash")
        return
    with open(path) as f:
        m = TREE_LINE.search(f.read())
    if not m:
        problems.append(f"{VENDORED}: no tree hash line")
        return
    have = tree_hash(os.path.join(repo, SDK_DIR))
    if have != m.group(1):
        problems.append(f"{SDK_DIR}: files hash to {have}, {VENDORED} records {m.group(1)}")


def check_trust_resolved(repo, sdk, problems):
    path = os.path.join(repo, TRUST_RESOLVED)
    if not os.path.exists(path):
        problems.append(f"{TRUST_RESOLVED}: missing; NearAITrust's CI job would resolve WasmKit by tag")
        return
    trust = pins(path)
    for name in sorted(set(sdk) - set(trust)):
        problems.append(f"{name}: the SDK resolves it, {TRUST_RESOLVED} does not pin it")
    for name in sorted(trust):
        if not REVISION.fullmatch(trust[name].get("state", {}).get("revision") or ""):
            problems.append(f"{name}: {TRUST_RESOLVED} pins no full revision")
    for name in TRUST_PATH:
        want = sdk.get(name, {}).get("state", {}).get("revision")
        have = trust.get(name, {}).get("state", {}).get("revision")
        if want and have != want:
            problems.append(f"{name}: {TRUST_RESOLVED} has {have or 'no pin'}, the SDK resolved {want}")


def check(repo):
    problems, notes = [], []
    sdk = pins(os.path.join(repo, SDK_RESOLVED))
    app = pins(os.path.join(repo, APP_RESOLVED))
    project = project_revisions(os.path.join(repo, PROJECT))
    for name in sorted(set(sdk) - set(app)):
        problems.append(f"{name}: the SDK resolves it, {APP_RESOLVED} does not pin it")
    for name in sorted(app):
        if not REVISION.fullmatch(app[name].get("state", {}).get("revision") or ""):
            problems.append(f"{name}: {APP_RESOLVED} pins no full revision")
    for name in TRUST_PATH:
        want = sdk.get(name, {}).get("state", {}).get("revision")
        if not want:
            problems.append(f"{name}: not pinned in {SDK_RESOLVED}")
            continue
        have = app.get(name, {}).get("state", {}).get("revision")
        if have != want:
            problems.append(f"{name}: {APP_RESOLVED} has {have or 'no pin'}, the SDK resolved {want}")
        if name in PROJECT_PINS and project.get(name) != want:
            problems.append(f"{name}: {PROJECT} pins {project.get(name) or 'no revision'}, the SDK resolved {want}")
    check_trust_resolved(repo, sdk, problems)
    check_vendored(repo, problems)
    for name in sorted(set(sdk) & set(app) - set(TRUST_PATH)):
        a, b = app[name]["state"].get("revision"), sdk[name]["state"].get("revision")
        if a != b:
            notes.append(f"{name}: app {app[name]['state'].get('version', a)}, SDK {sdk[name]['state'].get('version', b)}")
    return problems, notes


def main(argv):
    repo = argv[1] if len(argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
    problems, notes = check(repo)
    for n in notes:
        print(f"note: {n}")
    for p in problems:
        print(f"FAIL: {p}")
    if not problems:
        print(f"check_sdk_pins: ok — {', '.join(TRUST_PATH)} match the SDK")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
