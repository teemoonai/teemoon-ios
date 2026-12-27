# Vendored copy

What this folder is a copy of. `tools/check_sdk_pins.py` fails CI when the files here stop hashing to the tree hash
below, so a change to the vendored SDK always comes with a new line here.

| Field | Value |
| --- | --- |
| Package | nearai-inference-sdk-mobile (Swift `NearAIInferenceSDK`, `NearAIVerifier` and `SigstoreBundleVerification`; `NearAIInferenceSDKTestSupport` for tests only) |
| SDK revision | unreleased, 2026-12-25: the library's code is the copy of 2026-12-24 but for its comments, and the folders and tests are in the new layout (`TESTING.md`; the shared cases are in `verifier-fixtures/high-level/`). Without the Direct clients near.ai removed and with the Sigstore package as a product, and with Sigstore's current keys (`SigstoreRootUpdates`, `TrustedRootKeeper`), which are fetched only when an app sets that up and which say when their store fails: the SDK has no published commit yet; record it here when it does |
| Left out | `.github/`, `kotlin/` and `examples/`: Android's app vendors the Kotlin half, and nothing here runs the workflows or builds the examples. `workbench/`: the maintainers' notes, tools, trials and the tests that time a device, which the package builds and passes its tests without. A comment, a licence note or a guide here that names a file under `workbench/` names one of those |
| Upstream it wraps | nearai/inference-sdk at `63a0975947d754bf353acc4886fab35acd85e155` (2026-12-24) |
| Changed here | nothing |
| Tree hash | `a1048008d1bcb28d37bafe88a1c159213b10de015505931685e39f5e024e6f75` |

## The tree hash

SHA-256 of `sha256sum`'s output for every file in this folder except this one, paths relative to the folder and
sorted bytewise; build output (`.build`, `.swiftpm`, `.gradle`, `build`, `xcuserdata`) and `.DS_Store` are left out:

```sh
cd Vendor/nearai-inference-sdk-mobile
find . -type f ! -name VENDORED.md ! -name .DS_Store -not -path '*/.build/*' -not -path '*/.swiftpm/*' \
  -not -path '*/.gradle/*' -not -path '*/build/*' -not -path '*/xcuserdata/*' \
  | sed 's|^\./||' | LC_ALL=C sort | xargs sha256sum | sha256sum
```

On macOS use `shasum -a 256` for both `sha256sum` calls.
