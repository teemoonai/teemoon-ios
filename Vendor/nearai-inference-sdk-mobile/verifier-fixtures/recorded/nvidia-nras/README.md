# A verdict of NVIDIA's own

What `https://nras.attestation.nvidia.com/v3/attest/gpu` answered on 2026-12-24 to the GPU evidence of a public model on near.ai's cloud, and the keys it was
signed with, for the case `nvidias-real-verdict` of `verifier-fixtures/high-level/cases/nvidia-gpu-verifier.json`.

- `verdict.json`: the overall token as it came, in the reply's own shape. The eight tokens about the single GPUs are left out: nothing reads them, and they
  hold each GPU's identifier.
- `jwks.json`: from `/.well-known/jwks.json`, two of the 136 keys: the one that signed, and the one before it.

The token is good from 1798111971 to 1798115571 (Unix time), so the case sets the clock.
