# Friday

**English** · [繁體中文](./README.zh-TW.md)

> **中文摘要**：Friday 是可版控的 shared project baseline；個人層不在這裡。
> 先以 `--check` 預覽，再安裝封閉的 allowlist。衝突絕不覆寫，現有專案需經
> 人工審查後調和。

## Before you adopt Friday

- **Who it is for.** A developer or team that wants a reviewed, project-scoped
  baseline (Git policy, guards, Git skills) copied into its own repositories, and
  will review each update as a pull request. It is not a home for personal skills.
- **Two paths.** *Consume `ShenYo/Friday` releases* (the default): install the
  newest release, and take later ones as pull requests; see
  [Choose your path](./ADOPTING.md#choose-your-path). *Fork and cut your own
  releases* (advanced): see
  [Cutting releases from a fork](./ADOPTING.md#cutting-releases-from-a-fork).
- **Support.** macOS and Claude Code first. Codex is pending. Linux and Windows
  are not supported ([#124](https://github.com/ShenYo/Friday/issues/124)): CI
  runs the test suites on ubuntu for pull requests, and on macOS after a merge
  and for a pull request that changes the payload
  (Markdown aside), `bin/` or `install.sh`.
- **Prerequisites.** Git, Bash and `jq` (`friday-propagate` also needs `gh`,
  authenticated, with push access to each consumer, to open pull requests;
  the `agy` hook adapter also needs `mktemp`, `perl`, and `sleep`, and denies
  every `agy` `run_command` if any required tool is missing).
  The macOS run tests under Bash 3.2, which macOS ships, and the ubuntu run
  under Bash 5.
- **What you can rely on.** Releases are versioned `vMAJOR.MINOR.PATCH`, but
  this is not strict semantic versioning: any release that changes a
  consumer-owned seed, a PATCH included, needs a hand edit, which its Seed
  changes section gives ([rules](./docs/releases.md#releases)). Every release
  from `v1.2.0` that changes a consumer-owned seed carries a migration note in
  its changelog entry
  ([Seed changes](./CHANGELOG.md#seed-changes)); CI enforces it with
  `bin/friday-seed-check`. There is no response-time promise, and Friday is
  maintained by one person.

Friday is a portable, reviewed shared project baseline. It copies
project-scoped policy, Git skills, a shared temporary-file contract, and
Claude/Codex guard wiring into a consumer repository without depending on a
developer's personal home directory, personal skills, or vendor workflow.

It addresses three constraints at once: a closed allowlist makes bootstrap
conflict-safe, copied content keeps the baseline portable and reviewable, and
existing-consumer changes stay behind a reviewed reconciliation boundary rather
than becoming an automatic update. A developer's personal layer stays out of
it: do not place personal skills, settings, or other personal-home
dependencies in Friday's project contract. Portable outcomes belong in
project-controlled documentation, tests, or automation; optional helpers may
assist an operator, but no consumer may require them to bootstrap or satisfy the
Friday contract.

How Friday got here is in [`docs/history.md`](./docs/history.md): dated
decisions and incidents, measurements, and recent progress. This README
describes the present.

## When to use Friday

| Scenario | Friday's role | What to do |
| --- | --- | --- |
| Blank Git repository | Bootstrap the reviewed baseline | Preview, install the newest release, then preview again. |
| Existing project | Take the managed core, leave the project's own files | Run `--managed-only`, then reconcile the listed seeds by hand in a reviewed change. |
| Personal skills or preferences | Keep personal scope personal | Keep them in your personal layer; do not promote them into Friday. |
| Project-specific policy or checks | Preserve consumer ownership | Add a consumer overlay after reviewing the shared baseline. |

## Status (2026-12-29)

> **中文摘要**：managed core 現為二十七檔，最新 release 是 v1.13.0（2026-12-29）：guard 會拒絕
> `gh repo edit`，agent 必讀的 Git 規則縮短到約三分之一，既有專案導入時每一步都有指令。每個 consumer 在自己的
> `.friday-lock.json` 記錄上次同步的 release；release 改了 managed-core 檔案時，`friday-propagate` 會在落後的 consumer 各開一個 sync PR。已知限制：只有一位維護者、
> 兩個 consumer 都是維護者自己的私有 repository、新機器安裝尚未由獨立採用者 replay、
> external-runtime 收尾，以及 managed-core 更新 bot。

In place:

- The managed core: 27 files, listed in [`bin/managed-core.txt`](./bin/managed-core.txt).
  `v1.0.0` (2026-10-25) shipped the first 14; `.agents/bin/setup.sh` is the 15th,
  `.agents/hooks/guard-protected-paths.sh` the 16th, `github-pr-verify` the 17th, `.agents/bin/check-auto-merge` the 18th, `.agents/docs/dispatch.md` the 19th, `.agents/hooks/agy-pretool-adapter.sh` the 20th, and `.agents/model-routing.md`, `.agents/skills/git/github-pr-verify/agents/openai.yaml` and `.github/workflows/secret-scan.yml` the 21st to 23rd. `.agents/bin/friday-check` and `.agents/bin/friday-sync`, the 24th and 25th, let a consumer check for a release and take it. `.agents/docs/git-guideline/pull-requests.md` and `enforcement.md`, the 26th and 27th, split off the Git safety boundary.
- Released as `v1.0.0` and `v1.0.1` (2026-10-25), then `v1.1.0` and `v1.1.1`
  (2026-10-26), `v1.1.2` (2026-11-03), `v1.1.3` (2026-11-04), `v1.1.4`
  (2026-11-10), `v1.2.0` (2026-11-11), `v1.3.0` (2026-11-13), `v1.4.0` (2026-11-22), `v1.5.0` (2026-11-25), `v1.6.0` (2026-11-27), `v1.7.0` (2026-12-08), `v1.8.0` (2026-12-18), `v1.9.0` (2026-12-23), `v1.10.0` (2026-12-23), `v1.11.0` (2026-12-25), `v1.12.0` (2026-12-27) and `v1.13.0` (2026-12-29): `v1.1.0` brought `.agents/bin/setup.sh`, the `CLAUDE.md` seed and
  release-based install (`install.sh` installs a release, not the checkout). Consumers receive the managed core only as a release
  (see [Releases](./docs/releases.md#releases)). `v1.2.0` brought the
  protected-paths guard and `github-pr-verify` into the managed core. `v1.3.0` made that guard follow `cd` and `pushd` in a Bash command.
  `v1.4.0` added the `friday-behind.yml` seed workflow, which opens an issue in a consumer that is behind. `v1.5.0` tightened the
  protected-paths guard (more write spellings, line continuations) and added a default-branch ruleset seed. `v1.6.0` gated agent
  auto-merge on the new `.agents/bin/check-auto-merge` script, added the `.agents/auto-merge` opt-out seed, and kept the
  protected-paths scan linear on a long clause. `v1.7.0` added the `agy` `run_command` guard adapter, dispatch tiers
  with a model-table seed, `setup.sh` in a linked worktree, and summary and risk guidance in `create-pr`. `v1.8.0` made the consumer self-check verify `agy` hook wiring, made `friday-propagate` offer each missing seed once, moved CI tests and the `friday-behind.yml` seed to macOS only, and added an architecture overview of how changes and seeds reach consumers. `v1.9.0` moved the secret-scan workflow, the model table and one Skill file into the managed core, added the `.gitleaks.toml` seed, made agents open pull requests as drafts, kept handoffs in one file per task, and stopped the push Skill from letting a named request force-push or delete a remote ref. `v1.10.0` closed ways past the collaborative-Git guard and `pre-commit` (a flag between `gh` and its subcommand, a very long command, file names that could not be read), and let a person delete a remote ref from their own terminal. `v1.11.0` added `.agents/bin/friday-check` and `.agents/bin/friday-sync`, removed the weekly `friday-behind.yml` seed, made Claude Code ask before a Git deletion that Git can undo, and closed more ways past the collaborative-Git guard and the secret scan. `v1.12.0` made that guard refuse more ordinary spellings, made `check-auto-merge` work with `gh` 2.108, and kept the self-check right on a busy machine. `v1.13.0` made that guard refuse `gh repo edit` and pass the word "clean" in plain text after a read-only `git` command, split the Git rules into a short page and two that are read when needed, and gave a command for each step of adopting.
- Each consumer records the release it last synced to in its `.friday-lock.json`. When a release
  changes managed-core files, `friday-propagate` opens one sync PR in each consumer that is behind,
  and offers once each seed that consumer lacks; `friday-lock check` reports a consumer's own state,
  which this README does not track. `.agents/hooks.json` and `.gitleaks.toml` must be kept when
  offered, as the self-check and the secret scan need them (see [Seeds lag by design](./docs/architecture.md#seeds-lag-by-design)).
- CI is required on `main`: the test suites on ubuntu, shellcheck, and gitleaks
  ([`ci.yml`](./.github/workflows/ci.yml)).

Known limits and open work:

- One maintainer; a GitHub successor, for after their death, is chosen but not yet named (see [Lifecycle governance](./docs/releases.md#lifecycle-governance-b06)).
- Adopted so far by two private repositories of the maintainer, `pet_care` and
  Finance; no third consumer yet.
- The new-machine install has not been replayed by an independent adopter.
- External-runtime closure: Codex has limited measurements (the Codex 0.166.0 hook probes) but is not verified across consumer installs and versions; Gemini CLI and Antigravity IDE (2.36.0) behaviour Friday does not verify; `agy` CLI (`1.5.20`–`1.5.25`) loads `AGENTS.md` and `.agents/AGENTS.md` and discovers project Skills under `.agents/skills/`, and on `1.5.25` wires `run_command` to both project guards via `.agents/hooks.json` and `.agents/hooks/agy-pretool-adapter.sh` (only `run_command` is guarded; every other `agy` tool, including any that sends input to a running command, is not; hook failures before valid JSON is printed, such as a missing or invalid `.agents/hooks.json`, a launcher shell failure, or overrunning `agy`'s 30 s hook timeout under load, fail open on `1.5.25`).
- The managed-core update bot, so that a Friday release opens the consumer pull
  requests itself: [ShenYo/Friday#7](https://github.com/ShenYo/Friday/issues/7).

The agent-platform epic that groups the wider work is
[ShenYo/Friday#10](https://github.com/ShenYo/Friday/issues/10); an item above
without its own link has no open issue yet.

## Quick start

```sh
git clone https://github.com/ShenYo/Friday.git ~/.Friday   # once
git init my-project
bash ~/.Friday/install.sh --check my-project               # preview; writes nothing
bash ~/.Friday/install.sh my-project                       # the newest release
```

That installs the newest release into a blank repository. A project that already has its own
files takes `--managed-only` instead. Every step, the checks to run afterwards, and what to do
after cloning a consumer are in [Adopting Friday](./ADOPTING.md).

`~/.Friday` is a convention, not a requirement: `install.sh`, `bin/friday-lock` and
`bin/friday-propagate` find the kit from their own location, so a clone anywhere works. The
pull request body that `friday-propagate` writes tells the reviewer to run `bash ~/.Friday/bin/friday-lock check .`; substitute
your own path there.

## Documents

| Document | Read it when |
| --- | --- |
| [Adopting Friday](./ADOPTING.md) ([繁體中文](./ADOPTING.zh-TW.md)) | You are installing Friday into a new or an existing project, setting up a fresh clone of a consumer, or starting an agent in a bootstrapped project. |
| [Architecture](./docs/architecture.md) | You want to know what the payload holds, which files a consumer owns and which Friday owns, or why it is built this way. |
| [Updating consumers](./docs/updating-consumers.md) | A consumer is behind a release, you want to see where one stands, or you are carrying a change out to consumers. |
| [Safety](./docs/safety.md) | You want to know what the guard refuses and where it stops, how Friday protects its own branch, or how to recover. |
| [Releases and lifecycle](./docs/releases.md) | You are cutting a release, or want the lock, the versioning rules and who maintains Friday. |
| [Verification and tests](./docs/verification.md) | You want to prove a change with the test suites. |
| [History](./docs/history.md) | You want the dated decisions, incidents and measurements behind the present rules. |
| [Changelog](./CHANGELOG.md) | You want a release's note. |
