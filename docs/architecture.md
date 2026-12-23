# Architecture

> **中文摘要**：Friday 的架構：payload 收納哪些檔案、一個改動如何從 Friday 走到 consumer（誰做哪一步）、
> seed 為何刻意落後、缺少的 seed 如何只提供一次，以及它在各情況下怎麼更新、新檔案該做成 core 還是 seed、各個工具何時執行、
> managed core／seeds／overlays 的所有權劃分，以及設計取捨。本文件只有英文版。

Friday is a repository: the baseline. It holds the **payload** (`payload/`), the
files a project receives; the tools that move it; and the tests that prove the
tools. A project that took the payload is a **consumer**. The payload is copied
into the consumer, never linked to Friday's checkout, so a consumer has no
dependency on Friday's filesystem.

## What the payload holds

[`bin/managed-core.txt`](../bin/managed-core.txt) classifies every payload file,
and a file it does not name fails the tools. There are three kinds of file:

| Kind | Which files | Rule |
| --- | --- | --- |
| **Managed core** | twenty-three files: the policy documents under `.agents/docs`, the tier-to-model table `.agents/model-routing.md`, `.agents/bin/setup.sh`, `.agents/bin/check-auto-merge`, the two guards, the `agy` adapter and the checker, the three Git hooks, the four Git Skills with the `agents/openai.yaml` of `github-pr-verify`, and the `secret-scan.yml` workflow | Compared byte for byte. A consumer keeps them identical to a release; each change reaches it in a release. |
| **Seeds** | `AGENTS.md`, `CLAUDE.md`, `.agents/AGENTS.md`, `.agents/protected-paths.conf`, `.agents/auto-merge`, `.gitignore`, `.gitleaks.toml`, `.claude/settings.json`, `.codex/hooks.json`, `.agents/hooks.json`, `.github/workflows/friday-behind.yml`, `.github/rulesets/main.json` (the `!` entries of the list) | Copied once into a new project. From then on they are the project's: never compared, never overwritten. A seed a consumer lacks is offered once by `friday-propagate` (see below). |
| **The consumer's own overlays** | whatever else a project adds: its Skills, its documents, `.agents/hooks/check-project-agent-integration.sh`, the optional `.agents/model-routing.local.md` | Friday never touches them and never lists them. |

The runtime hook links and the `.claude/skills/<name>` links are made in each
clone by `setup.sh`; they are not payload files.

## How a change reaches a consumer

After the install, nothing reaches a consumer's `main` unless a person merges
it there. A change travels as a release and then as a pull request:

1. **A change merges into Friday's `main`** through a reviewed pull request.
   Its changelog entry goes under `## Unreleased`.
2. **A release is cut.** The release pull request names the version. After it
   merges, the owner tags it, or an agent does once the owner names the tag and
   its commit; the annotated tag carries the changelog entry, and a GitHub
   Release is created from it ([Releases](./releases.md#releases)).
   Propagation carries only releases, so a change on `main` with no release
   does not reach a consumer. (`install.sh --working-tree` installs an
   unreleased checkout, but it is for developing Friday, not for updating a
   project.)
3. **`bin/friday-propagate` runs on the owner's machine**, started by the owner
   or by an agent there, against each consumer's local clone. Run it once at a
   time per consumer clone: it takes no lock, and two runs against the same
   clone can switch each other's branch. It is a Friday tool, not a file a
   consumer receives, and it runs locally rather than in CI because of the
   access it needs
   ([why](./updating-consumers.md#why-this-is-a-local-command-and-not-a-ci-bot)).
   The exception: a consumer that turns it on has its own workflow run the
   script on itself
   ([details](./updating-consumers.md#letting-the-consumer-open-its-own-sync-pull-request)).
4. **Each consumer whose managed core is behind gets one pull request**,
   unless propagation refuses it. A consumer that is in sync gets nothing,
   unless it lacks a seed it was never offered: then it gets a seeds-only pull
   request (see [Seeds lag by design](#seeds-lag-by-design)). A
   consumer is refused, with the reason printed, when it is drifted, its tree
   is dirty, the sync branch already exists, a file that joined the core
   differs there, and in the other cases
   [listed here](./updating-consumers.md#carrying-a-change-out-to-consumers).
   The pull request is on a branch that propagation creates and pushes, and
   holds the managed-core files whose content moved, any seed offered once,
   and the refreshed `.friday-lock.json`. Its body lists the Friday commits, any retired files,
   and the Seed changes sections of every release between the consumer's
   recorded release and the new one, or says `Seed changes: none`. The body says
   so instead when it cannot: when the starting point is not found in Friday it
   points to the changelog, and when a release in the range changed seeds
   without a Seed changes section it asks the maintainer.
5. **The consumer's owner reviews and merges it.** Propagation never merges,
   never force-pushes and never touches an existing branch.

Between releases, a consumer that took the `friday-behind` seed (and has
Issues enabled) is told where it stands without anyone running anything. The
workflow runs weekly, runs `friday-lock check` against Friday's latest release,
and opens or updates one issue whenever the result is not `in sync`: behind,
drifted, tag-moved, retired, ahead or diverged. That job changes no file
([details](./updating-consumers.md#being-told-you-are-behind)). A consumer may
turn on a second job that runs `friday-propagate` on itself and opens its own
sync pull request
([details](./updating-consumers.md#letting-the-consumer-open-its-own-sync-pull-request)). A consumer may
also add its own CI job that compares the managed core with the sha256s in its
lock on every pull request; that job is the consumer's overlay, not a Friday
file.

| Step | Who | Where |
| --- | --- | --- |
| Change, review, merge | an agent and the owner | Friday |
| Release: tag and GitHub Release | the owner, or an agent once the owner names tag and commit | Friday |
| Sync pull request | `friday-propagate`, run by an agent or the owner on the owner's machine, or by the consumer's own workflow when turned on | each consumer |
| Review, merge, seed edits | the consumer's owner | each consumer |
| Not-in-sync notice, and any drift check the consumer added | the consumer's CI | each consumer |

### Seeds lag by design

The managed core follows every release. A seed does not: it is copied once at
install and is the project's from then on, because projects edit their seeds
(their `AGENTS.md`, their protected paths), and overwriting
one would destroy the edit. A consumer installed at an early release therefore
keeps that release's seeds, or its own edited versions of them, while its
managed core moves on.

A release that touches a seed must say what a consumer has to do. CI's
`seed-changes` job runs `bin/friday-seed-check`, which fails when an entry
whose range changed a seed has no `### Seed changes` section with its four
fields: Capability, Who is affected, Action, Check, or when a `Required` mark there
would reach the wrong seed
([format](../CHANGELOG.md#seed-changes)). Propagation copies those sections into
the sync pull request, and the consumer's owner makes the edits in the same
pull request.

That note travels only with a sync pull request, and a sync pull request needs
a managed-core change or a seed to offer. A release that only changes existing
seeds changes no consumer's state, so a consumer that was `in sync` stays so:
propagation opens nothing, `friday-behind` stays quiet, and the Seed changes
text reaches it with the next release that moves a managed-core file.

| Case | What happens |
| --- | --- |
| The release adds a seed the consumer does not have | offered once by propagation, in the sync pull request or a seeds-only one; the lock records the offer, so a seed the consumer deletes from the branch is not offered again |
| The release changes a seed the consumer never edited | edited by hand, as the Seed changes section says |
| The release changes a seed the consumer edited | merged by hand: the consumer's version and the new seed are reconciled by the owner |
| A seed becomes managed core | `friday-lock check` reports `behind`; propagation carries the file when the consumer's copy matches the release's, or is byte-identical to the copy in the release its lock records; it refuses, naming the file, with "joined the managed core, and this repository has its own version" when the copy was edited, is a link or untracked, or its release cannot be read; this is decided again after the pull. The owner then reconciles by hand, in the consumer's own pull request: move own content to a file of its own, replace the file with the release's copy, merge, and run propagation again |

The hand steps that remain are easy to miss. Existing consumers missed added
seeds this way before propagation offered them
([#117](https://github.com/ShenYo/Friday/issues/117)).

### Core or seed: deciding for a new file

A new payload file is classified when it is added, in
[`bin/managed-core.txt`](../bin/managed-core.txt), which the tools read (a
file it does not list fails them); it is also added to the hand-kept file
inventory in `tests/install-smoke.sh`. Changing a file's kind later is
possible but can cost a consumer a reconciliation: a seed that becomes core
is refused where the consumer has its own version (the last row above), and a
core file that becomes a seed shows as `retired`. Choose by one question:
must each project be able to change this file?

- **No: make it managed core.** Every release carries it, and the lock records
  its sha256, so any edit in a consumer shows as drift.
- **Yes: make it a seed, and keep it thin.** A seed should hold only what
  differs per project: a setting, a list, or a pointer into the core. Shared
  rules belong in a core document that the seed points to. For example,
  `.agents/AGENTS.md` routes to the core documents under `.agents/docs/`, so
  most rule changes reach consumers without a hand edit.

The tier-to-model table, `.agents/model-routing.md`, is managed core, so every
consumer receives the current models through the normal release and sync pull
request, at the cost of a PATCH release whenever a model changes. A project
that needs a different model for a tier does not edit the table: it writes only
the rows it changes in `.agents/model-routing.local.md`, which is optional,
belongs to the project, and is not shipped. `dispatch.md` reads the table
first and the overlay after it. `friday-lock` reads only the payload and the
lock, so the overlay is neither classified nor compared, and it is not listed
in `bin/managed-core.txt`.

## The tools, and when each runs

| Tool | Runs | What it does |
| --- | --- | --- |
| [`install.sh`](../install.sh) | once per project, from a Friday checkout | Previews, refuses conflicts before writing, then puts a release into the project (or, with `--working-tree`, this checkout; or, with `--managed-only`, only the managed core), runs `setup.sh` (a release that ships one), writes the lock and runs the self-check. |
| [`.agents/bin/setup.sh`](../payload/.agents/bin/setup.sh) | in the consumer, from v1.1.0 on: by the install, then after every clone and every Skill change | Nothing from Friday. The wiring a clone lacks: `core.hooksPath`, the runtime hook links, the root pointers when missing, the Skill links. |
| [`bin/friday-lock`](../bin/friday-lock) | `write` by the install and by `friday-propagate`; `check` any time | Writes and reads the consumer's `.friday-lock.json`, and says whether the consumer is in sync, drifted or behind. |
| [`bin/friday-propagate`](../bin/friday-propagate) | when the maintainer has a release to carry out | Copies a release's managed-core changes into each consumer that is behind, as a pull request. It never merges. |

## Runtime wiring and scope

The two generated runtime hook links point to the consumer's copied shared
guard, so the adapters share one reviewed guard implementation without creating
a dependency on Friday's filesystem.

Friday is deliberately not a universal runtime manager. It checks static Codex
wiring. Native Codex hook behavior was measured on codex-cli 0.166.0 in a
reviewed disposable synthetic project fixture, not through a full Friday payload
installation ([measurements](./history.md#2026-11-05-runtime-behaviour-measured-on-the-codex-side)).
The measured runtime delivered Bash and `apply_patch` callbacks; exit 2 and JSON
deny blocked, while exit 1, exit 127, launch failure, signal termination, and
timeout failed open. Multiple handlers ran concurrently. A permissive project
handler did not lift the user-level refusal in the single measured F5 case.
These observations do not guarantee every consumer installation or Codex
version. In a scratch clone of a consumer, `agy` CLI (`1.5.20`–`1.5.25`)
automatically loaded both `AGENTS.md` and `.agents/AGENTS.md` (not `CLAUDE.md`)
and discovered project Skills under `.agents/skills/` (following depth-1
symlinks and honoring `disable-model-invocation: true`). For project hooks, the
consumer-owned `.agents/hooks.json` seed wires `PreToolUse` on `run_command` to
the managed-core `.agents/hooks/agy-pretool-adapter.sh` (read in place without
extra symlinks from `setup.sh`), which resolves `toolCall.args.Cwd` against
payload `cwd`, runs the adjacent `guard-collaborative-git.sh` and
`guard-protected-paths.sh` under a 25 s deadline (with whole-second rounding
and a 1 s `KILL` grace, killing the guard's process group on expiry), and
returns exit `0` with empty stdout on pass or exit `0` JSON `deny` on refusal
or error. On `agy` CLI `1.5.25`, hook failures before valid JSON is printed (a
missing, disabled, or invalid `.agents/hooks.json`, a launcher shell failure,
or overrunning `agy`'s 30 s hook timeout under load) fail open; only
`run_command` is guarded; every other `agy` tool, including any that sends
input to a running command, is not.
Antigravity IDE 2.36.0 live consumer behavior, Gemini CLI, and
Windows behavior remain unverified. Friday
does not discover arbitrary skills or install a consumer's domain workflow.

## Ownership: managed core, seeds, and overlays

The managed core is exact: existing consumers compare these twenty-three files
byte-for-byte with their reviewed Friday version.

```
.agents/docs/agent-rules.md
.agents/docs/dispatch.md
.agents/docs/testing.md
.agents/docs/scratch-files.md
.agents/docs/git-guideline/git-commit.md
.agents/docs/git-guideline/pr-evidence.md
.agents/docs/git-guideline/safety-boundary.md
.agents/model-routing.md
.agents/bin/setup.sh
.agents/bin/check-auto-merge
.agents/hooks/check-collaborative-git.sh
.agents/hooks/guard-collaborative-git.sh
.agents/hooks/guard-protected-paths.sh
.agents/hooks/agy-pretool-adapter.sh
.agents/githooks/pre-commit
.agents/githooks/commit-msg
.agents/githooks/pre-push
.agents/skills/git/commit/SKILL.md
.agents/skills/git/create-pr/SKILL.md
.agents/skills/git/github-pr-verify/SKILL.md
.agents/skills/git/github-pr-verify/agents/openai.yaml
.agents/skills/git/push/SKILL.md
.github/workflows/secret-scan.yml
```

The three [`githooks`](../payload/.agents/githooks) files are Git hooks rather
than runtime tool hooks, wired through `core.hooksPath` by
[`setup.sh`](../payload/.agents/bin/setup.sh), which the installer runs and every
clone runs again.
[`pre-commit`](../payload/.agents/githooks/pre-commit) scans staged content for
credentials, [`commit-msg`](../payload/.agents/githooks/commit-msg) enforces the
message contract, and [`pre-push`](../payload/.agents/githooks/pre-push) decides
from the refs Git is about to send, so a deletion, a history rewrite or a push
to the default branch is refused however the command was spelled. A person can
still delete a remote branch or tag by typing its name in a terminal, and the
refs that `git push --mirror` deletes never reach the hook. The first
push to a remote with no refs at all is allowed: there is no default branch to
protect, nothing to delete and no history to rewrite, and refusing it made
creating a repository impossible without bypassing the hook. They are
byte-exact like the rest of the core, so the reconciliation recipe in
[Updating an existing consumer](./updating-consumers.md#updating-an-existing-consumer)
must carry them ([history](./history.md#2026-10-22-the-git-hooks-were-missing-from-the-managed-core-list)).

The following are blank-repository seeds or runtime integration, not the
managed core. Existing consumers reconcile them manually:

```
AGENTS.md                                    root pointer
CLAUDE.md                                    root pointer for Claude Code
.agents/AGENTS.md                            shared policy router
.agents/protected-paths.conf                 protected-paths list (empty seed)
.agents/auto-merge                           auto-merge opt-out seed (on)
.gitignore                                   temporary-file ignore rule
.gitleaks.toml                               gitleaks configuration read by secret-scan.yml
.claude/settings.json                        Claude PreToolUse wiring
.claude/hooks/guard-collaborative-git.sh     generated symlink to the guard
.claude/hooks/guard-protected-paths.sh       generated symlink to the protected-paths guard
.claude/skills/<name>                        generated symlinks to .agents/skills
.codex/hooks.json                            Codex PreToolUse runtime seed
.codex/hooks/guard-collaborative-git.sh      generated symlink to the guard
.agents/hooks.json                           agy PreToolUse runtime seed (run_command)
.github/workflows/friday-behind.yml          weekly behind-notice workflow seed
.github/rulesets/main.json                   default-branch ruleset seed
```

The blank-repository Codex seed has exactly one collaborative handler and
shows `Checking collaborative Git safety boundary` while its shared guard
runs. Its hardened launcher establishes a known PATH, checks `git` and
`bash`, resolves the Git root without leaking Git diagnostics, verifies the
project-local guard is readable, then executes it. It does not include a
consumer protected-path handler. The core checker permits consumer handlers
alongside that single shared handler, but requires the shared handler exactly
once.

The Claude seed also wires the protected-paths guard under `Bash` and
`Write|Edit|MultiEdit|NotebookEdit`. Its launcher resolves the guard from the
Git root of the working directory, and falls back to the session project
(`CLAUDE_PROJECT_DIR`) only when the working directory is an unrelated
repository, so a worktree of the same repository on a branch without the guard
still fails closed. When either repository's Git common dir cannot be resolved,
it does not fall back.

Consumer overlays remain outside both lists. A consumer may add an executable
regular-file `.agents/hooks/check-project-agent-integration.sh`; when present,
the managed core checker runs it and propagates failures. Friday does not ship
that extension.

This is an explicit static allowlist,
[`bin/managed-core.txt`](../bin/managed-core.txt), which
[`install.sh`](../install.sh) reads; it is not automatic payload discovery. A new
payload file fails inventory validation until it is reviewed and added to that
list. There is no manifest or update engine in this MVP.

## Design notes

**Copy, not link.** Projects retain their own reviewed baseline and local
overlays. The install takes a release, so a project's lock names a tag and the
commit behind it, and `--release vX.Y.Z` pins one; a mutable branch, or a
checkout with edits, is not a reproducible version. Git history provides
rollback: revert the adoption commit or restore the selected release in a
reviewed change. `--check` detects content differences, not who authored them
or whether an update is safe to merge.

**Existing consumers reconcile manually.** The managed-core files are the
only byte-identical comparison set. Seeds, runtime integration, and consumer
overlays may differ by project and need manual reconciliation; `--managed-only`
leaves them alone and lists the seeds. `friday-propagate` never compares or
changes a seed that exists. A seed that is missing from a consumer's `origin/main`
and not listed in its lock's `seeds_offered` is written once, byte for byte, into the
sync pull request (or a seeds-only one, on `chore/friday-seeds-<tag>`, when the
consumer is otherwise in sync); the lock then lists every seed of the release, so a
seed the consumer deletes from the branch is not offered again. A *changed* seed
still needs the hand edit its release's Seed changes section describes.
[`.gitignore`](../payload/.gitignore) is an ordinary allowlisted seed: a target
with different content conflicts before any write. Friday's blank-repository
MVP intentionally does not parse or merge `.gitignore` marker blocks.

Before promoting changes from a consumer such as pet-care, agree the shared
file list and verify every transitive reference is shipped or explicitly
provided by the consuming project. Do not copy a whole `.agents/` directory:
domain paths, routing, runtime settings, and project overlays need separate
review. Dispatch ships split into two parts: model-free rules
(`.agents/docs/dispatch.md`) and the tier-to-model table
(`.agents/model-routing.md`), both managed core, so a core rule may rely on
tiers without naming vendor models, and a project's own rows go in the
optional `.agents/model-routing.local.md`. Test the reviewed
kit in a disposable project before adoption; this is not permission to refresh
an existing consumer or change personal settings.

**The producer slug is set in one place.** `bin/friday-lock` takes it from
`PRODUCER`, whose default is `ShenYo/Friday` and which `FRIDAY_PRODUCER`
overrides for one command; a fork changes that default once. It writes the
slug into every consumer lock and requires it when reading one; a lock naming
another producer is refused by a message that names both. The hook messages and the
links in `agent-rules.md` point at upstream `ShenYo/Friday` on purpose: they
are managed-core bytes, so following the slug would change files every
consumer carries and need a release that each one syncs.

**The payload owns no project references.** Worked examples use `#123` rather
than real issue numbers, and no file names another repository's documents,
because that coupling makes a library unportable
([history](./history.md#2026-09-08-the-payload-was-checked-for-project-references-before-the-first-commit)).

**No dependency on `rg`.** The self-check uses `grep`, and first proves the
search can find a string that is definitely present before trusting any negative
result, because a check that treats "found nothing" as success passes vacuously
when its tool is missing
([history](./history.md#2026-09-08-the-self-check-searched-with-a-tool-that-was-not-there)).
