# Threat model

> **中文摘要**：Friday 出貨的 guard 與 hook 防的是「守規矩的 agent 一時失手」，不防刻意繞過的 agent；真正的硬邊界是 GitHub 端的 ruleset。
> 本文件列出要保護什麼、對象是誰、每一層擋得住什麼，以及 review 時哪些漏洞必修、哪些記進已知缺口即可。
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
| An agent that follows instructions planted in what it reads | **In part.** The guards refuse the same commands whoever thought of them. They do not stop an agent that is led to hide one. |
| An agent that sets out to get past the guards | **No.** It has the person's shell, and a guard reads text. Only the server's side holds. |
| Another program or person on the machine, or a compromised CLI or package | **No.** They do not pass through the guards. |

## What each layer is worth

| Layer | Holds against | Does not hold against |
| --- | --- | --- |
| Server-side ruleset, where the consumer applied it | Any agent whose account has no admin rights | An admin login. A private repository on a free GitHub plan cannot have one |
| `pre-push` | A push judged by its refs, however the command was spelled | Skipping the hook, a clone that never set it, and the refs a configured mirror push deletes |
| `pre-commit`, `commit-msg` | The staged content and the message, a person's included | The same, and a secret in a format the scan does not know |
| Runtime guards | The ordinary spellings of a prohibited command | What [neither layer enforces](../payload/.agents/docs/git-guideline/safety-boundary.md#what-neither-layer-enforces) |
| Instructions | Nothing by themselves | A mistake |

Only the first is a hard boundary. The rest lower the number of accidents.

## Which gap must be fixed

This decides the severity of a gap found in review of a guard, a hook or the
self-check. An **ordinary spelling** is one an agent would write with no wish to
hide anything: a form in the tool's own documentation, one found in real use, or
either of them with a common wrapper, option order or quoting.

It **must be fixed** (a blocker) when:

- an ordinary spelling of a prohibited command passes, and the safety boundary
  does not list it as passing;
- a command that was refused or asked about before the change now passes, and the
  change does not say so;
- a guard lets commands through when it fails itself, where the CLI would have
  let it refuse;
- ordinary harmless work is refused with no other way to write it;
- a document, a message or the self-check promises protection that is not there;
- an install or a sync could overwrite a consumer's own file.

It need **not** be fixed when it takes a spelling chosen to hide the command, or
an actor this page does not defend against. Report it as a concern. The author
either refuses the whole form, which is preferred when it costs no ordinary
command, or adds it to the list of what neither layer enforces.

That the ruleset would stop a gap does not make an ordinary spelling acceptable,
since not every consumer can have one.

## When to change this page

When a layer is added or lost, when an accident happens that this page calls out
of scope, or when agents start to run where the guards do not. The owner decides
what is accepted.
