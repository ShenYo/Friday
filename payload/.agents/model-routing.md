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
`gpt-6-luna`, which the `fast` row names; it does not list the Codex models
marked `TODO` below. Checked 2026-12-06: Claude Code 2.1.337, agy 1.5.25 and
the `agy` display names in `agy models`. The Claude Code aliases are not
verified here. A row marked `TODO` is not verified: confirm it against your
own CLI account before use, and record the result in the project's
`.agents/model-routing.local.md`.

| Tier | Claude Code | Codex CLI | agy |
| --- | --- | --- | --- |
| `fast` | `haiku`, effort `medium` | `gpt-6-luna`, effort `medium` | `Gemini 4 Hydrogen (Medium)` |
| `default` | `sonnet`, effort `medium` | `gpt-6.1-terra`, effort `medium` (TODO: not listed by `codex debug models` on 2026-12-19) | `Gemini 4 Hydrogen (Medium)` |
| `strong` | `opus`, effort `high` | `gpt-6.2-sol`, effort `high` (TODO: not listed by `codex debug models` on 2026-12-19) | `Gemini 4 Neon (High)` |
| `escalation` | `fable`, effort chosen with the user | `gpt-6.2-astra`, effort `high` (TODO: not listed by `codex debug models` on 2026-12-19) | `Gemini 4 Carbon (High)` |
