"""Checks that the AAR holds the pinned modules, the pinned glue and the engine's self-test requests, byte for byte, the
engine with its Android adapter, and the high-level SDK with its Android entry point.

    python3 ci/check-aar.py path/to/android-release.aar

Each shipped asset is hashed and compared with the repository's pin for it (wasm/SHA256SUMS, engine-glue/SHA256SUMS), so an
AAR whose copy differs from the pinned file fails the build (design doc, invariant S13). A resource or class packaged more than
once, in one jar or across the AAR's jars, fails too, identical or not: only one copy would be the one hashed here.
"""
import hashlib
import io
import pathlib
import sys
import zipfile

ROOT = pathlib.Path(__file__).resolve().parents[1]
BASE = "ai/teemoon/nearai/verifier/"
# The high-level layer, which the AAR carries too: the client, what it verifies with, the default transport, and the Android
# entry point (InferenceClient(context, apiKey, ...), compiled as InferenceClients).
SDK = "ai/teemoon/nearai/"
# Under SDK's parent folder: the Sigstore module the SDK depends on.
SIGSTORE = "ai/teemoon/sigstore/Verifier.class"
SDK_CLASSES = ("InferenceClient.class", "AttestationVerifier.class", "UrlConnectionTransport.class", "android/InferenceClients.class")


def pins(directory):
    lines = (ROOT / directory / "SHA256SUMS").read_text().splitlines()
    return {name: digest for digest, name in (line.split() for line in lines if line.strip())}


def main(path):
    aar = zipfile.ZipFile(path)
    print("\n".join(aar.namelist()))
    packaged = {}
    seen = {}
    jars = [name for name in aar.namelist() if name == "classes.jar" or (name.startswith("libs/") and name.endswith(".jar"))]
    for name in jars:
        jar = zipfile.ZipFile(io.BytesIO(aar.read(name)))
        for info in jar.infolist():
            if info.is_dir():
                continue
            seen.setdefault(info.filename, []).append(name)
            packaged[info.filename] = jar.read(info)
    wanted = dict(pins("wasm"), **pins("engine-glue"))
    if len(wanted) != 9:
        sys.exit(f"expected two modules, the glue and six self-test requests in the pin lists, found {sorted(wanted)}")
    problems = []
    # One copy of everything the engine loads. A class loader serves the first copy of a name on its path and a zip reader the
    # last entry of a name in one jar, so with two copies the bytes hashed below need not be the bytes that run. META-INF
    # files (manifests, Kotlin module metadata) belong to each jar and are not read by the engine.
    for entry, where in sorted(seen.items()):
        if len(where) > 1 and not entry.startswith("META-INF/"):
            problems.append(f"more than once: {entry} (in {', '.join(where)})")
    if len(jars) != len(set(jars)):
        problems.append(f"a jar is in the AAR more than once: {sorted(jars)}")
    for name, digest in sorted(wanted.items()):
        data = packaged.get(BASE + name)
        if data is None:
            problems.append(f"missing: {name}")
        elif hashlib.sha256(data).hexdigest() != digest:
            problems.append(f"not the pinned file: {name}")
    # nothing else is shipped beside them for an engine to read
    assets = {entry for entry in packaged if entry.startswith(BASE) and not entry.endswith(".class") and not entry.endswith("/")}
    extra = sorted(assets - {BASE + name for name in wanted})
    if extra:
        problems.append(f"assets with no pin: {extra}")
    for cls in ("JsSandboxEngine.class", "VerifierEngine.class", "android/AndroidSandboxConnector.class", "android/AndroidVerifierEngine.class"):
        if BASE + cls not in packaged:
            problems.append(f"missing: {cls}")
    for cls in SDK_CLASSES:
        if SDK + cls not in packaged:
            problems.append(f"missing: {cls}")
    if SIGSTORE not in packaged:
        problems.append("missing: the Sigstore module's Verifier.class")
    if problems:
        sys.exit("the AAR is not what the repository pins:\n  " + "\n  ".join(problems))
    print("the AAR holds the pinned modules, glue and self-test requests, the engine with its Android adapter, and the SDK with its Android entry point")


if __name__ == "__main__":
    main(sys.argv[1])
