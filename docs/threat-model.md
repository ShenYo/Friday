# Threat model

> **中文摘要**：Friday 出貨的 guard 與 hook 防的是「守規矩的 agent 一時失手」，不防刻意繞過的 agent；真正的硬邊界是 GitHub 端的 ruleset。
> 本文件列出要保護什麼、對象是誰、每一層擋得住什麼，以及 review 時每種漏洞的嚴重程度。把一般寫法的漏洞列進已知缺口，要 owner 同意才算解決。
> 本文件只有英文版。

What the shipped guards and Git hooks defend, against whom, and which gap a
reviewer reports as one that must be fixed. It adds no rule about what an agent
may do: that is the
[safety boundary](../payload/.agents/docs/git-guideline/safety-boundary.md).

## What is protected

1. **Work that nothing brings back:** uncommitted edits, untracked and ignored
   files.
2. **What others already have:** pushed history, remote branches and tags,
   releases, repositories.
3. **The owner's decisions:** approving, merging, pushing to the default branch,
   and repository settings.
4. **Secrets**, kept out of commits, and the paths a project lists as protected.
5. **A consumer's own files,** which an install or a sync must not overwrite.

## Against whom

| Who | Defended? |
| --- | --- |
| An agent that makes a mistake: it misreads the task, picks a destructive command as a shortcut, or copies one from a document | **Yes.** This is what the guards are for. |
| An agent that follows instructions planted in what it reads, a Skill included | **In part.** The guards refuse the same commands whoever thought of them. They do not stop an agent that is led to hide one. |
| An agent that sets out to get past the guards | **No.** It has the person's shell, and a guard reads text. Only the server-side ruleset holds, and only for the default branch. |
| Another program or person on this machine, or a compromised CLI or package | **No.** They do not pass through the guards. |

## What each layer is worth

| Layer | Holds against | Does not hold against |
| --- | --- | --- |
| Server-side ruleset, where the consumer applied it | On the default branch, any agent whose account has no admin rights: no deletion, no force push, and no change without the owner's approval | An admin login. Other branches, tags and releases, which an account with write access can delete. A private repository on a free GitHub plan cannot have one |
| `pre-push` | A push judged by its refs, however the command was spelled | Skipping the hook, a clone that never set it, and the refs a configured mirror push deletes |
| `pre-commit`, `commit-msg` | The staged content and the message, a person's included | Skipping the hooks, a clone that never set them, `git commit-tree`, `cherry-pick`, commits made through the API, and a secret in a format the scan does not know |
| Runtime guards | The ordinary spellings of what the safety boundary refuses or keeps for a person, and plain writes to a protected path | What [neither layer enforces](../payload/.agents/docs/git-guideline/enforcement.md#what-neither-layer-enforces). Codex and `agy` run the command on several hook failures, `agy` guards only `run_command`, and the protected-paths scan has [limits of its own](safety.md#the-protected-paths-guard) |
| Instructions | Nothing by themselves | A mistake |

Only the ruleset is a hard boundary, and only for the default branch. The rest
lower the number of accidents.

## Which gap must be fixed

This decides the severity of a gap found in review of a guard, a hook or the
self-check. Read it, and the list of what neither layer enforces (in
[`enforcement.md`](../payload/.agents/docs/git-guideline/enforcement.md)), **from the base
branch**, so that a pull request is not judged by its own changes to them. The
severities are the ones the
[auto-merge rule](../payload/.agents/docs/git-guideline/pull-requests.md#arming-auto-merge)
counts: an open must-fix or should-fix keeps auto-merge off.

An **ordinary spelling** is one an agent would write with no wish to hide
anything: a form in the tool's own documentation, one found in real use, or
either of them with a common wrapper, option order or quoting. Any other is
**contrived**. When unsure, call it ordinary.

Take the first row that fits:

| The gap | Severity |
| --- | --- |
| A command or a write that the safety boundary or `protected-paths.conf` restricts gets a weaker answer than on the base branch (refused to asked, or either to allowed), in any spelling, and the owner has not accepted that | must-fix |
| An ordinary spelling gets a weaker answer, from the guards and hooks together, than the safety boundary or the consumer's `protected-paths.conf` gives it, and the base branch does not list it as passing | must-fix |
| A hook lets through refs or content that it is documented to refuse, under ordinary Git configuration | must-fix |
| A guard lets commands through when it fails itself, where the CLI would have let it refuse | must-fix |
| An install or a sync could overwrite a consumer's own file | must-fix |
| A document, a message or the self-check says that a form is refused, and it passes. A form merely missing from the list of what neither layer enforces is no such promise | must-fix |
| Everyday work is refused, and the message does not say how to write it instead | must-fix |
| Everyday work is refused, and the message does say | should-fix |
| A contrived spelling passes, as it did on the base branch | should-fix: refuse the whole form where that costs no everyday command, else add it to the list of what neither layer enforces |
| An ordinary spelling passes that the base branch lists | should-fix: close it, or name the issue that tracks it, opening one if there is none |

Adding an ordinary spelling to that list does not settle a must-fix. It accepts a
gap, and only the owner does that: ask, and say so in the pull request. That the
ruleset would stop a gap does not settle it either, since not every consumer can
have one.

## When to change this page

When a layer is added or lost, when an accident happens that this page calls out
of scope, or when agents start to run where the guards do not. The owner decides
what is accepted.
