# Model Routing

This file is the project's own to edit: update the table when vendors ship or
retire models, or to tune tiers for this repository. Model-free dispatch rules
live in [`docs/dispatch.md`](docs/dispatch.md).

Checked 2026-12-06: CLI versions (Claude Code 2.1.337, codex-cli 0.174.0,
agy 1.5.25), the `agy` display names in `agy models`, and Codex `gpt-6-luna`
in `codex debug models`. Claude Code aliases and the Codex IDs marked `TODO`
below are not yet verified here; confirm them against your own CLI account
before use.

| Tier | Claude Code | Codex CLI | agy |
| --- | --- | --- | --- |
| `fast` | `haiku`, effort `medium` | `gpt-6-luna`, effort `medium` | `Gemini 4 Hydrogen (Medium)` |
| `default` | `sonnet`, effort `medium` | `gpt-6.1-terra`, effort `medium` (TODO: not yet listed by `codex debug models`) | `Gemini 4 Hydrogen (Medium)` |
| `strong` | `opus`, effort `high` | `gpt-6.2-sol`, effort `high` (TODO: not yet listed by `codex debug models`) | `Gemini 4 Neon (High)` |
| `escalation` | `fable`, effort chosen with the user | `gpt-6.2-astra`, effort `high` (TODO: not yet listed by `codex debug models`) | `Gemini 4 Carbon (High)` |
