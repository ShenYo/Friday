# Collaborative Git Safety Boundary

> **中文摘要**：commit 與 push（非 default branch）由 agent 自行判斷，不需逐次
> 授權；真正的門檻是三件事：破壞性／不可回復的操作永久禁止、需要人工審核的
> 操作（PR merge、直接推 default branch）一律交回使用者（auto-merge 只在
> `check-auto-merge` 通過且 fresh agent review 無未解 finding 時由 agent 開啟）、以及每個
> commit/push/PR 都必須有清楚且**不混雜**的 context。agent 開啟的 PR 先開成 draft，
> 待 review 與檢查完成或需要 owner 決定時才轉為 ready。commit/push 前必須檢查
> 有無敏感資訊。

This boundary applies to every agent and tool in this repository. It prevents
unintended and untraceable operations; it is not a security boundary against an
actor that can bypass local hooks or use the user's credentials.

## Default posture

Ordinary version control is part of doing the work, not a separate permission.

- Read-only Git and GitHub inspection is allowed whenever it is relevant.
- **Committing is at the agent's discretion.** Commit when a logical unit of
  work is complete, without asking first.
- **Pushing a non-default branch is at the agent's discretion.** Push when the
  branch is in a state someone else could usefully read.
- Opening a pull request is at the agent's discretion — open it as a draft under
  [Draft-first pull requests](pull-requests.md#draft-first-pull-requests).
- The gate is the three sections below: traceability, human-review checkpoints,
  and the permanent prohibitions. An operation that clears all three needs no
  further permission.

Discretion is not licence to batch up unrelated work. The traceability rules
are the condition on which that discretion rests.

## Traceability: one task's context per commit

This is the requirement that makes agent discretion safe. A reader six months
from now must be able to tell what each commit was for and why, without
reconstructing the conversation that produced it.

- **One commit carries one task's context.** Never combine changes that belong
  to different tasks, requests, or investigations in a single commit, even when
  they are small and even when they sit in the same working tree.
- **Say what changed and why.** The message explains the reason the change
  exists. The diff already shows the mechanism. Follow
  [`git-commit.md`](git-commit.md) for the format.
- **If the working tree holds unrelated work, stage selectively.** Stage the
  files for this task only, or split into separate commits. Do not run a
  blanket `git add -A` across a mixed tree, and do not describe a mixed commit
  with the message of whichever task happens to be in focus.
- **If the tree cannot be separated cleanly, stop and say so** rather than
  committing a mixture. A commit nobody can attribute is worse than an
  uncommitted change.
- **A push inherits the same requirement.** Do not push a branch whose commits
  mix task contexts, and state which branch and which commits are going out.
- **A pull request states its own scope.** Its description covers exactly the
  commits on that branch and nothing else. If the branch accumulated unrelated
  commits, that is a problem to resolve before opening the PR, not to explain
  away in the description.

## Check for sensitive information before committing and pushing

Run this check every time, before staging a commit and before pushing.

- Read the staged diff and confirm it contains no credential, API key, access
  or refresh token, private key, certificate, password, connection string with
  embedded credentials, session cookie, or personal identifier that the
  repository does not already carry on purpose.
- Treat generated and copied files with particular suspicion: `.env` and its
  variants, local configuration, editor and tool state, build output, logs,
  database dumps, HAR and network captures, and fixtures recorded from a real
  system.
- Before pushing, confirm the same for every commit being pushed, not only the
  most recent one.
- **If anything sensitive is present, stop. Do not commit and do not push.**
  Report exactly which file and which kind of value, without reproducing the
  value itself.
- **If a secret has already been committed or pushed, say so immediately and
  treat it as compromised.** The agent cannot clean it up: removing it from
  history requires rewriting and force-pushing, both permanently prohibited
  below. The owner's path is to rotate the credential first, then decide about
  history.

A secret that never enters the index is the only case this check can fully
resolve, which is why it runs before staging rather than after.

A `pre-commit` hook enforces this one mechanically: see [the enforcement
layers](enforcement.md#runtime-guardrails-and-verification-limits). It reports the rule and the file and never echoes the matched value. It
recognises common credential formats, so treat it as a net under the check
rather than a replacement for reading the diff.

## Human-review checkpoints

These are not destructive, and some are reversible. They are reserved for a
person because automated review cannot substitute for the judgement they carry.
The user must name the operation and its exact target in the current turn.

| Checkpoint | Why it is reserved |
| --- | --- |
| Merging a pull request | However many checks a PR passed, the final decision to integrate is a person's. No combination of green CI, review bots, or agent analysis substitutes for it. |
| Enabling auto-merge | This is the same decision taken in advance and delegated to CI, so it is reserved for the same reason as merging, with one exception: the agent arms it under [Arming auto-merge](pull-requests.md#arming-auto-merge), where the base branch's rules keep the owner's approval of the latest push decisive. |
| Pushing directly to the default branch | A direct push bypasses the PR checkpoint above, so leaving it open would make that checkpoint optional in practice. Enforced by `pre-push`. |
| Closing or reopening a pull request | It changes the state of a shared review artifact that others may be acting on. |
| Changing branch protection, required checks, or repository settings | These define the checkpoints themselves. |
| Pushing a tag, or publishing a GitHub Release | No agent may delete a tag, so a pushed tag is one the agent cannot take back, and a release tag is also the name consumers take a release by. A GitHub Release is published under that name for people to read, and an agent cannot delete one either. An agent pushes a tag, including through `--tags`, `--follow-tags` or `push.followTags`, only when the user names the tag and the commit in the current turn; it never pushes one on its own judgement. The same holds for publishing, editing or uploading to a GitHub Release (`gh release create`, `gh release edit`, `gh release upload`, or the same through the API): only when the user names the release and its tag in the current turn. Friday's guard and `pre-push` do not check this row: it is enforced by instruction. |

**An agent must not approve a pull request containing its own work.** Approval
is the review act; an author approving their own change satisfies the
checkpoint without anyone having reviewed it. An independent reviewing agent
that did not author or direct the change under review may approve. Note the
limit: this row is enforced by instruction, not by the runtime guard, because
the guard sees a command and cannot tell an author from an independent
reviewer. See [the verification limits](enforcement.md#what-neither-layer-enforces).

## Permanent agent-prohibited operations

These destroy work or cannot be undone. They are prohibited for every agent in
every runtime, independent of hooks or other enforcement, and **an explicit
user request does not authorize an agent to perform them**. Identify the exact
target and command, then ask the user to run it directly.

| Category | Operations |
| --- | --- |
| History rewriting | force push, including `--force-with-lease` and a `+` refspec; `git reset --hard`, `--merge` and `--keep`; `git filter-branch`; any history rewrite of a pushed branch |
| Discarding local work | `git clean`; `git stash clear` and `git stash drop`; `git worktree remove`; `git restore` and `git checkout -- <path>` over uncommitted changes; `git checkout -f`, `git switch -f` and `git switch --discard-changes` |
| Deleting refs | deleting a local or remote branch (`git branch -d`, `-D`, `git push --delete`, `git push <remote> :<ref>`, `git push --mirror`, `git push --prune`); deleting a tag locally or remotely; `git update-ref -d` |
| Dropping what can still be recovered | `git reflog expire`; `git gc --prune=now` |
| Deleting files | recursive deletion (`rm -r*`, `find -delete`); `git rm`; patch-based deletion, including Codex `apply_patch` deletion |
| Detaching a remote | removing or rewriting a Git remote URL |
| Destroying remote state | deleting a GitHub repository or a GitHub Release (`gh release delete`); a GitHub API `DELETE` request |

In Claude Code, the guard turns these into a permission prompt, so the person
decides there: `git branch -d|-D`, `git tag -d`, `git worktree remove` and
`git rm` without `-f`/`--force` and without `-r`, and `git remote set-url|remove|rm`, each
written plainly, in the `default`, `acceptEdits` or `auto` permission mode.
Before calling one, the agent states the intent, why it is needed and what it
checked; before `git worktree remove`, it lists the worktree's ignored files
(`git -C <worktree> status --short --ignored`), which go with it and which Git
cannot restore. Everywhere else, Codex and `agy` included, the person runs it.

The guard cannot see whether a file has uncommitted changes, so it refuses
`git restore <path>` and `git checkout [<commit>] -- <path>` always, and
`git checkout` with a path that starts with a dot. A `git checkout … --` that
`xargs` completes counts as well. `git restore --staged <path>` only unstages and
stays free, and so do `--ours` and `--theirs`, which settle a conflict. To read
an older version, use `git show <commit>:<path>`.

Deleting a merged branch is routine housekeeping and still sits here, because
an agent cannot reliably tell a merged branch from one that only looks merged,
and the mistake costs unpushed work. So the person decides: in the prompt, or by
running it where the CLI cannot ask.

## Draft-first pull requests

Read [Draft-first pull requests](pull-requests.md#draft-first-pull-requests) before you open a pull request, push to one, mark it ready or return it to draft.

## Arming auto-merge

Read [Arming auto-merge](pull-requests.md#arming-auto-merge) before you arm or disarm auto-merge; do not arm from this page.

## The server-side ruleset

Read [The server-side ruleset](enforcement.md#the-server-side-ruleset) before you set up, apply, check or rely on the default branch's ruleset.

## What neither layer enforces

Read [What neither layer enforces](enforcement.md#what-neither-layer-enforces) before you rely on a guard or hook to stop something, or change one.
