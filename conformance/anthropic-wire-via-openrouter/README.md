# Anthropic Messages wire, recorded via OpenRouter (not api.anthropic.com)

Recorded 2026-12-12 by the Mac for (the maintainer's go, 2026-12-12). POST https://openrouter.ai/api/v1/messages,
`anthropic-version: 2023-06-01`, `stream: true`, model `anthropic/claude-haiku-5.5`. Total cost $0.0032 (OpenRouter's own
`usage.cost`). OpenRouter sits between us and Anthropic and may rewrite requests or responses: these show what OpenRouter's
Messages endpoint does. They are evidence for docs/ANTHROPIC_MESSAGES.md §10, not proof of api.anthropic.com's behaviour.

Each case has `<case>.request.json` (the body sent, byte for byte), `<case>.response.sse` (raw stream) and
`<case>.response.meta` (status, content-type, generation id).

| case | §10 fact | result via OpenRouter |
|---|---|---|
| f0 | (probe) | 200 text/event-stream: message_start, content_block_start/delta/stop, message_delta, message_stop |
| f1 | 1: custom `web_search` with no `type` | accepted: 200, a `tool_use` block named web_search, stop_reason tool_use |
| f2 | 2: history with tool_use/tool_result, no `tools` | **200, not 400**: answered as text. OpenRouter may add or drop fields; api.anthropic.com still unverified |
| f5 | 5: tool_use with no arguments | **1** `input_json_delta`, `partial_json: "{}"` (zero deltas not seen) |
| f1, f0 | 6: `message_delta.usage` restates input/cache | **yes**: input_tokens, cache_creation_input_tokens, cache_read_input_tokens and cache_creation repeated (plus OpenRouter's cost, is_byok, cost_details) |
| f8a/b/c | 8: does changing `tool_choice` invalidate cached blocks | **not via OpenRouter**: a writes 20682, b (same) reads 20682, c (`tool_choice` auto→none) still reads 20682 |

Facts 3, 4, 7 and 9 concern api.anthropic.com's own edge and were not run; they stay VERIFY.
