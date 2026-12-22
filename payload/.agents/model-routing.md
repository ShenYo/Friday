# Model Routing

This file is Friday's: it is managed core, so a release updates it and a
consumer keeps it byte-identical to the release it recorded. Do not edit it
in a project. Model-free dispatch rules live in
[`docs/dispatch.md`](docs/dispatch.md).

A project that needs a different model or effort for a tier writes only the
rows it changes in `.agents/model-routing.local.md`, which is optional, is
the project's own, and is not shipped. `docs/dispatch.md` says how the two
files combine.

Checked 2026-12-19: Codex CLI 0.177.4. Its `codex debug models` lists
`gpt-6-luna`. Checked 2026-12-20: codex-cli 0.179.0 and agy 1.6.1, which
renamed its display names, so the `agy` column holds model ids; passing an id
to `agy --model` is not yet tested. Checked 2026-12-06: Claude Code 2.1.337.
The Claude Code aliases are not verified here. Confirm a row against your own
CLI account before use, and record any difference in the project's
`.agents/model-routing.local.md`.

The Codex `default`, `strong` and `escalation` models need a paid ChatGPT
plan: on 2026-12-20 a Free login with codex-cli 0.179.0 was refused every
model but Luna.

| Tier | Claude Code | Codex CLI | agy |
| --- | --- | --- | --- |
| `fast` | `haiku`, effort `medium` | `gpt-6-luna`, effort `medium` | `gemini-4-hydrogen-medium` |
| `default` | `sonnet`, effort `medium` | `gpt-6.1-terra`, effort `medium` | `gemini-4-hydrogen-medium` |
| `strong` | `opus`, effort `high` | `gpt-6.2-sol`, effort `high` | `gemini-4-neon-high` |
| `escalation` | `fable`, effort chosen with the user | `gpt-6.3-astra`, effort `high` | `gemini-4-carbon-high` |
