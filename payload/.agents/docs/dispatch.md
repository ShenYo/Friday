# Dispatch

> **中文摘要**：派工給 subagent 時的共用規則（不含模型名稱）：實作預設派給較便宜的
> tier、最後由 Commander 決定，四個 tier 的用途、任務與角色如何對應到 tier、review 與驗證固定走 `strong` 且限流不降級、
> `escalation` 須先徵得使用者同意、每個寫入 subagent 獨立一個 worktree 與互斥路徑、
> brief 標頭與回報契約。模型名稱只寫在 `.agents/model-routing.md`（managed core），專案的覆寫列寫在選用的 `.agents/model-routing.local.md`。

Use these rules before the **Commander** (the main session) starts
implementation or hands work to a subagent. Tasks map to a **tier**, never to a
model name. The managed
[`../model-routing.md`](../model-routing.md) is the only place tiers map to
vendor models and efforts, and it is Friday's: do not edit it in a project.
A project that needs a different model or effort writes only the rows it
changes in `.agents/model-routing.local.md`. That file is optional, belongs
to the project, and is not shipped. Read the base table first, then the
overlay. The overlay's unit is a cell, one tier in one CLI column: a cell
that holds a value replaces the base cell, and an empty cell or `-` keeps the
base value; it does not mean "no model". For example, this overlay changes
only `fast` on Claude Code; every other cell stays as the base table has it:

```markdown
| Tier | Claude Code | Codex CLI | agy |
| --- | --- | --- | --- |
| `fast` | `haiku`, effort `low` | - | - |
```

If the table cannot be read, the Commander asks the user which model and
effort to use for each tier it needs; review and verification are never
dispatched on a guessed tier.

## Who does the work

The Commander directs: it plans, decides, integrates, and reviews what comes
back. By default implementation, long mechanical work and heavy reading go to
a subagent, on the tier [Task to tier](#task-to-tier) gives the task, normally
cheaper than the Commander's. The final call is the Commander's: when a task is
small enough that a brief and a verification would cost more than doing it, it
does it itself. It also keeps the work [Task to tier](#task-to-tier) leaves
with it. Doing a task itself does not let it certify that work. A session
working from a dispatch brief is the assignee, not the Commander: it does the
work itself.

## Tiers

| Tier | For |
| --- | --- |
| `fast` | Mechanical, small, easy to verify |
| `default` | Ordinary implementation |
| `strong` | Reasoning, high-risk work, cross-file work that still needs design, independent review |
| `escalation` | Only after the Commander itself has failed; asked of the user first, never dispatched unasked |

## Roles

| Role | Owns | Does not own |
| --- | --- | --- |
| Commander | Task framing, decisions, dependency order, integration, user communication | Bulk execution, or certifying its own work |
| Implementer | Bounded feature, fix, refactor, review, or synthesis work | Task-wide policy, or edits overlapping another assignee's |
| Worker | Search, exact mechanical work, focused checks, read-back verification | Ambiguous design decisions, or broad implementation |

A role has no tier of its own: a Worker, an Implementer, or a fresh verifier
takes the tier of the task it is given below. An Implementer whose change still
needs design returns to the Commander.

## Task to tier

Dispatch stays on the Commander's own CLI and vendor by default. Use another
vendor only when the user names it, on the same tier in
[`../model-routing.md`](../model-routing.md).

| Task | Tier |
| --- | --- |
| Pure lookup: find where something is, read it back, report | `fast` |
| Typo, rename, formatting, comments | `fast` |
| Unit tests for a clear spec | `fast` |
| Batch edits already made elsewhere; tests or checks with a known pass condition | `default` |
| Search and summarise; implement one specified feature | `default` |
| Read a large codebase or many files and summarise it | `default` |
| Debugging an unknown cause; architecture; cross-file refactor that still needs design | `strong`, kept by the Commander |
| Independent review of this session's work, PR review, fresh verification | `strong`, a fresh agent that did not write it |
| Planning, splitting, accepting results, Git and GitHub under the safety rules, talking to the user | Commander only |

When unsure, use `default`.

On a rate-limit error, retry once one tier down on the same vendor (`strong`
work never drops to `fast`), then stop and record the work as stuck. **`fast`
work, independent review, and fresh verification never step down on a rate
limit**: review and verification stay on `strong`; they wait, or stop and
record the work as stuck.

## Vendor-internal delegation

Some CLIs split a session's own work internally between a planner and an
executor (such as an Orchestrator mode) in one context and workspace. That is
the Commander's own engine, never a dispatch target:

- Choose by what the work needs: work needing a worktree, parallel runs, a
  fresh context, or independent verification is dispatched under this document.
- Never stack the two: a dispatched subagent runs a plain model, never an
  internal orchestrator, because its brief is already the plan.
- Independent review and fresh verification never go to an internal executor,
  which is not a fresh agent.

## Workspace ownership

Every assignee that writes files works in its own Git worktree on its own
branch -- one writer per worktree. A reviewer or verifier that runs tests or
writes mutants is dispatched the same way in its own worktree or throwaway
copy (such as a `git archive` directory) with workspace-write access, but the
Commander integrates nothing from it. A pure reader runs read-only with no
worktree.

- Before dispatch, give each writer its exact editable paths and its read-only
  context paths inside that worktree. Parallel writers are allowed only when
  their editable paths do not overlap.
- A worktree starts from a commit, so commit the base a writer needs before
  dispatching it.
- An assignee that needs a path outside its editable paths stops and reports
  `BLOCKED` instead of editing.
- An assignee never commits, pushes, or writes to GitHub. The Commander checks
  the report and the worktree diff, then integrates under the repository's Git
  rules.
- Removing a worktree, deleting a branch, and recursive directory deletion are
  permanently prohibited for agents under
  [`git-guideline/safety-boundary.md`](git-guideline/safety-boundary.md): after
  integrating or accepting the work, name the exact `git worktree remove` and
  `git branch -D` commands and the path of any verifier throwaway copy for a
  person to remove.

## Brief header and report contract

Open every dispatch brief with:

```markdown
- Tier: <fast|default|strong|escalation>
- Assignee: <cli> / <model from .agents/model-routing.md and its overlay>
- Worktree: <path; none for a reader; or isolation when the runtime's own subagent tool creates the worktree>
- Editable paths: <exact paths, or none>; read-only: <paths>
```

Every brief carries three parts:

1. **Goal and why**: one to three sentences giving the intent needed for small
   decisions.
2. **Acceptance criteria**: observable conditions the assignee must prove in
   its report.
3. **Report format and contract**:
   - Return conclusions and `file:line` references; omit process narration and
     file dumps.
   - When an authorized task needs a long artifact (over about 30 lines), write
     it to its proper file and return the path; report length never authorizes
     a write.
   - Never commit, push, or change GitHub: the Commander does, after checking
     the report.
   - End with **exactly one** of: `DONE`, `BLOCKED: <blocker>`, or
     `UNVERIFIED: <what and why>`.

A subagent's report is a claim: verify it against the acceptance criteria
before accepting the work. Briefs, reports, and handoffs are local scratch
artifacts under `docs/temp/` (see [`scratch-files.md`](scratch-files.md)),
never staged or committed.

## Escalation and fresh verification

- If a subtask returns wrong or `BLOCKED` once, resend it with the failure
  evidence (on the next tier up if it ran on `fast`, or to an Implementer if
  a Worker had it).
- If it returns wrong or `BLOCKED` a second time -- or after two rejected
  verifications, a shifting specification, or a high-risk decision -- the
  Commander takes it over with the full trail of attempts, errors, and diffs,
  and re-derives the approach.
- If the Commander cannot solve it either, ask the user whether to use
  `escalation`; never dispatch `escalation` unasked.
- Once a hard case yields an exact pattern, hand the repetition back to a
  Worker on its task's tier.
- Work is never certified by the context that produced it. Independent review
  and fresh verification run on a fresh `strong` agent that did not write the
  change; give it the acceptance criteria and the diff (not the author's
  narrative), and require actual command output (`UNVERIFIED` for any
  applicable check that did not run). Dispatch a reviewer or verifier that runs
  tests or writes mutants in its own worktree or throwaway copy (integrating
  nothing), and run pure inspection read-only. Pull-request review runs while
  the pull request stays a draft
  ([`safety-boundary.md`](git-guideline/safety-boundary.md#draft-first-pull-requests)).

## Commands

A writer runs in its own worktree with edits allowed; a reviewer or verifier
that runs tests or writes mutants runs the same way in its own worktree or
throwaway copy, integrating nothing. A pure reader runs read-only with no
worktree. Look up `<model>`, `<effort>`, and `<agy model>` in
[`../model-routing.md`](../model-routing.md) and its overlay (or ask the user
if the table cannot be read; never guess a tier for review or verification). Build `<copy>` from
the head commit being verified (for example,
`git archive <head> | tar -x -C <copy>`), never from the base commit with the
diff supplied only in the brief.

```sh
# Claude Code headless writer in its own Git worktree:
cd <worktree> && claude -p --model <model> --effort <effort> --permission-mode auto "$(cat <brief>)"
# Claude Code headless verifier running tests in a throwaway copy:
cd <copy> && claude -p --model <model> --effort <effort> --permission-mode auto "$(cat <brief>)"
# Claude Code headless pure reader (explicit read-only mode):
claude -p --model <model> --effort <effort> --permission-mode plan "$(cat <brief>)"

# Codex CLI writer in its own Git worktree:
codex exec -C <worktree> --sandbox workspace-write -m <model> -c model_reasoning_effort=<effort> "$(cat <brief>)"
# Codex CLI verifier running tests in a git archive copy (not a Git repo, so --skip-git-repo-check is required):
codex exec -C <copy> --skip-git-repo-check --sandbox workspace-write -m <model> -c model_reasoning_effort=<effort> "$(cat <brief>)"
# Codex CLI pure reader (explicit read-only; no tests or temp files):
codex exec --ephemeral --sandbox read-only -m <model> -c model_reasoning_effort=<effort> "$(cat <brief>)"

# agy writer (attach the prompt as -p=, or agy takes the next flag as the prompt):
cd <worktree> && agy --model '<agy model>' --mode auto -p="$(cat <brief>)"
# agy verifier running tests in a throwaway copy (TMPDIR inside copy for mktemp):
cd <copy> && mkdir -p .tmp && TMPDIR="$PWD/.tmp" agy --model '<agy model>' --mode auto -p="$(cat <brief>)"
# agy pure reader (explicit read-only mode):
agy --model '<agy model>' --mode plan -p="$(cat <brief>)"
```

Claude writers and test-running verifiers use `--permission-mode auto`
because `acceptEdits` denies shell commands in `-p`. Because `auto` modes keep
the caller's filesystem and network access, on repository content the user
does not trust run these agents interactively (with approval prompts) instead
of `-p` in `auto` mode, or in a sandbox the runtime provides
(`codex exec --sandbox workspace-write` already confines writes). Codex `exec`
runs with
no network (`gh` fails), so for a Codex reviewer the Commander puts the PR's
CI state and diff (or the commit range in `<copy>`) into the brief. It is
UNVERIFIED whether `agy` forwards `TMPDIR` to the shell that runs commands
(a long-lived `agy --hub` may run them), so the brief must also tell the
agent to `export TMPDIR=<copy>/.tmp` itself before running tests.

## Keeping models current

[`../model-routing.md`](../model-routing.md) is managed core: a Friday release
updates it, and propagation carries the change to every consumer. When a
vendor ships or retires a model, the table changes in Friday, with the check
date and CLI versions. A project that cannot wait, or that runs a different
model, records its own rows in `.agents/model-routing.local.md`.
