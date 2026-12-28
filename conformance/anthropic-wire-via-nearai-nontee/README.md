# Anthropic Messages wire, recorded via near.ai (non-TEE)

Recorded 2026-12-12 by the Mac for (the maintainer's go, 2026-12-12). POST https://cloud-api.near.ai/v1/messages,
`anthropic-version: 2023-06-01`, `stream: true`, model `anthropic/claude-haiku-5-5` (near.ai's id; the stream reports
`claude-haiku-5-5`). Cost about $0.0035 at near.ai's listed rates (it returns no cost field). Auth: `x-api-key` and
`Authorization: Bearer` are both accepted (200 each).

**Not a TEE, and not end-to-end encrypted.** What near.ai says about this mode, verbatim:
- every response header: `x-serving-provider: non-attested`;
- `GET /v1/attestation/report?model=anthropic/claude-haiku-5-5`: provider_error "TEE attestation is not supported for external
  providers. External providers run outside of our Trusted Execution Environment." (haiku.attestation-report.json);
- /v1/models carries no attestation or TEE field for it (models-claude-haiku-5-5.json).
- **But `GET /v1/signature/<msg id>?model=…` returns a signature** (n0.signature-ecdsa.json): `signature_kind: "gateway"`,
  `signing_address` 0xb98a789cdc4817275f5155593ba73ef2a957e779 (the same gateway address the app logs for attested models). The
  signed `text` is sha256(n0.request.json):sha256(n0.response.sse). Those two hashes were checked here: the gateway signs the
  bytes it relayed. A valid gateway signature therefore says nothing about where the model ran. It must never count toward
  "end-to-end encrypted".

| case | §10 fact | via near.ai (compare ../anthropic-wire-via-openrouter) |
|---|---|---|
| n0 | (probe) | 200 text/event-stream, message_start / content_block_* / message_delta / message_stop |
| f1 | 1: custom `web_search`, no `type` | accepted, tool_use web_search |
| f2 | 2: tool history, no `tools` | **200, not 400**, same as OpenRouter |
| f5 | 5: no-argument tool_use | **1** input_json_delta with `partial_json: ""` (OpenRouter: `"{}"`). The decoder must take "" as {} |
| all | 6: message_delta.usage restates | yes: input_tokens, cache_creation_input_tokens, cache_read_input_tokens, output_tokens(_details); no cost fields |
| f8a/b/c | 8: tool_choice change invalidates cache | **no**: write 20682, read 20682, read 20682 after auto→none |

Facts 3, 4, 7, 9 not run (api.anthropic.com's own edge); they stay VERIFY.
