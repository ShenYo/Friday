# Model Routing

This file is the project's own to edit: update the table when vendors ship or retire models, or to tune tiers for this repository. Model-free dispatch rules live in [`docs/dispatch.md`](docs/dispatch.md).

Checked 2026-12-06: Claude Code 2.1.337, codex-cli 0.174.0, agy 1.5.25. Each ID is what that CLI's model flag accepts.

| Tier | Claude Code | Codex CLI | agy |
| --- | --- | --- | --- |
| `fast` | `haiku`, effort `medium` | `gpt-6-luna`, effort `medium` | `Gemini 4 Hydrogen (Medium)` |
| `default` | `sonnet`, effort `medium` | `gpt-6.1-terra`, effort `medium` | `Gemini 4 Hydrogen (Medium)` |
| `strong` | `opus`, effort `high` | `gpt-6.2-sol`, effort `high` | `Gemini 4 Neon (High)` |
| `escalation` | `fable`, effort chosen with the user | `gpt-6.2-astra`, effort `high` | `Gemini 4 Carbon (High)` |
