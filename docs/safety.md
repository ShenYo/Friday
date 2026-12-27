# Safety

> **中文摘要**：guard 會拒絕哪些指令與它的限制、self-check 為什麼重要、
> Friday 自身的 branch protection 與 hooks，以及非目標與復原方式。
> 本文件只有英文版。

## Safety model and limits

What this defends against, and what it does not, is in the
[threat model](threat-model.md). This section is what the guards do.

[`guard-collaborative-git.sh`](../payload/.agents/hooks/guard-collaborative-git.sh)
runs before every Bash tool call and refuses:

- `git push --force` / `--force-with-lease` / `--mirror`, `reset --hard`, `clean`,
  `branch -D`, `stash clear|drop`, `worktree remove`,
  `remote remove|set-url`, `git rm`
- `git restore <path>`, `git checkout -- <path>` and `git checkout .`, which
  overwrite uncommitted edits; `git restore --staged <path>` stays free
- `find … -delete`, `gh repo delete`, `gh release delete|delete-asset`,
  `gh api -X DELETE`, with or without `gh` flags such as `-R` before or between
  the subcommand words (spellings that still pass are listed under
  [what neither layer enforces](../payload/.agents/docs/git-guideline/safety-boundary.md#what-neither-layer-enforces))
- the other operations in the
  [prohibitions table](../payload/.agents/docs/git-guideline/safety-boundary.md#permanent-agent-prohibited-operations),
  in their ordinary spellings
- any recursive `rm` (`-r`, `-R`, `--recursive`), parsed so that a path after
  `--` cannot smuggle one past

An agent that hits one is told to ask the user to run the command themselves.

In Claude Code, what Git can undo asks you in a permission prompt instead: `git
branch -d|-D`, `git tag -d`, `git worktree remove` without force, `git rm` without `-f`/`--force` and without `-r`,
and `git remote set-url|remove|rm`. The guard knows Claude Code by the path its
launcher runs (`.claude/hooks/`) and by the payload, and asks only in the
`default`, `acceptEdits` and `auto` permission modes; in `plan`, `dontAsk`,
`bypassPermissions` or an unknown mode it refuses. It asks only when it can read
the whole line: every command on it is one of these, written plainly, or one of
a short list that changes nothing (`cd`, `pwd`, `true`, `echo`, `cat`, `head`,
`tail`, `wc`, and `git status`, `git log --oneline`, `git worktree list`,
`git branch` and `git remote` as listings). So the prompt names every change the
line makes. Anything else beside such a command is refused: another command, a
variable (but `$?` after `echo`) or substitution, a group, a comment, a heredoc, a redirection to a
file, a forced, recursive or abbreviated option. The agent then runs that Git
command on its own line.
Codex and `agy` refuse all of these.
Claude Code Bash and Codex Bash/`apply_patch` receive static project wiring to
the shared guard. Codex runtime behavior was measured on codex-cli 0.166.0 in
reviewed, disposable synthetic hook fixtures, not in a full payload installation
([measurements](./history.md#2026-11-05-runtime-behaviour-measured-on-the-codex-side)).
The probes delivered callbacks for Bash and `apply_patch`. Exit 2 and JSON
deny blocked; exit 1, exit 127, a missing handler executable, a SIGKILLed
handler, and a timed-out handler failed open. **A Codex hook timeout allowed
the tool to run in this measurement; it did not fail closed.** Two handlers ran concurrently;
when both denied, only `PRIMARY_BLOCK` reached the model in that sample. A
permissive project handler ran alongside the user-level refusal in the measured
F5 case and did not lift it. These are runtime observations, not a guarantee
for every version or consumer installation. For `agy` CLI (`1.5.25`), the
consumer-owned `.agents/hooks.json` seed wires `PreToolUse` on `run_command` to
the managed-core adapter
[`.agents/hooks/agy-pretool-adapter.sh`](../payload/.agents/hooks/agy-pretool-adapter.sh),
which resolves the working directory physically (`cd -P` / `pwd -P` with a
non-newline sentinel on `toolCall.args.Cwd` when non-empty, joined onto payload
`cwd` if relative, denying control characters and ambiguous `symlink/..`
traversals) and runs the adjacent `.agents/hooks/guard-collaborative-git.sh`
and `.agents/hooks/guard-protected-paths.sh` there under a 25 s total deadline
started before stdin and preprocessing (recomputed right before launching each
guard and its watcher, with whole-second rounding and a 1 s `KILL` grace, up to
about 27 s worst case, below `agy`'s 30 s hook timeout). On a pass it exits `0`
with empty stdout (matched the baseline on `agy` CLI `1.5.25` with
machine-level hooks present in every run, whereas `{}` denied and `ask` added
prompts, and matches Claude Code and Codex); the adapter drains stdin via a
Bash builtin before any deny, requires `jq`, `git`, `bash`, `mktemp`, `perl`,
and `sleep` (without any of them, every `agy` `run_command` is denied),
validates that generated deny output is a single `{"decision":"deny",...}`
JSON object, makes its watcher fail closed if `sleep` fails, and turns every
refusal or internal error (including raw NUL stdin bytes, broken `jq`, missing
or non-absolute `cwd`, non-string or non-existent `Cwd`, disallowed control
characters, ambiguous `symlink/..` traversal, or guard timeout) into exit `0`
with `{"decision":"deny",...}`.
**`agy` CLI `1.5.25` fails open on user and workspace hook errors that prevent
valid JSON from being printed**: a missing, disabled, or invalid
`.agents/hooks.json`, a launcher/shell failure before JSON is emitted, or the
hook overrunning `agy`'s 30 s timeout under heavy load allows the tool call to
run (a missing or unreadable adapter is denied by the seed launcher). Only
`run_command` is guarded; every other `agy` tool, including any that sends
input to a running command, is not.
Antigravity IDE 2.36.0 live consumer behavior, Gemini CLI, and Windows
behavior remain unverified. This setup is a guardrail, not a security boundary.

The Claude Code hook definitions declare `onFailure: "block"`, because a
failing Claude hook without it fails open silently. Claude handlers under one
matcher also run concurrently, and when several block only one reason reaches
the model; none may assume it runs first or that it alone will be heard. On
Claude Code, hook sources merge rather than override, so a permissive settings
file cannot lift a guard: `claude --settings <empty>.json` is not a bypass.

The three Git skills that commit, push and open a pull request are the other
half: procedures for doing each correctly, not permission to do it. What permits
the operation is
[`safety-boundary.md`](../payload/.agents/docs/git-guideline/safety-boundary.md):
committing, pushing a non-default branch and opening a pull request are the
agent's own call, under its traceability and sensitive-information rules.

### The protected-paths guard

[`guard-protected-paths.sh`](../payload/.agents/hooks/guard-protected-paths.sh)
refuses agent writes to paths a project lists in `.agents/protected-paths.conf`
(one shell glob per line; `append-only ` allows creating a path but never
changing it). The seed ships with no entries, so nothing is protected until the
consumer adds some. It runs for Claude Code (before Bash and before
`Write`, `Edit`, `MultiEdit` and `NotebookEdit`) and for `agy` CLI `run_command`
(through `.agents/hooks.json` and `.agents/hooks/agy-pretool-adapter.sh`; only
`run_command` is guarded; every other `agy` tool, including any that sends
input to a running command, is not). Each target is judged by the
project that owns it, the nearest ancestor holding a `.git`, so a session whose
working directory moved into another repository still applies the right list.
The Claude Code launcher falls back to the session project (`CLAUDE_PROJECT_DIR`) only when
the working directory is an unrelated repository; a linked worktree of the same
repository on a branch without the guard still fails closed, and so does a
session project that is not a repository or has no guard. The Write-class
tools hand the guard the resolved path, so that check is exact. The Bash scan is
literal text: a target that is not spelled out in the command (a variable, a
language runtime, an encoded command) escapes it, and a protected path quoted in
a heredoc can raise a false alarm. A `cd` or `pushd` in the command is followed
when its destination is literal, with an environment prefix (`X=1 cd dir`),
`builtin` or `command`, or inside backticks: a relative target is judged from the working
directory and from each destination. The write forms read are `>`, `>>` and
`>|`; `tee` and `ln` (every operand, so a link to a protected file counts);
`cp`, `mv`, `install` and `sed -i` (including `-i.bak` and `--in-place=.bak`, whose backup
file is judged as well) on the last operand; and `-t DIR`, `-tDIR`, a bundle such as `-vtDIR` (only flags that take no
argument may precede the `t`: `-oroot` and `-gstaff` are not read as `-t`) or
`--target-directory=DIR`, which names DIR and DIR/each source (a source of
`ln -t` is judged too). `--` ends the options. A redirection after or glued to the operands
(`tee FILE > /dev/null`, `cp a FILE>/dev/null`) does not hide them, and quotes
are removed as the shell would, so a quoted or partly quoted operand (`"../CLAUDE notes.md"`,
`../"CLAUDE notes.md"`), also glued to a redirection (`"../CLAUDE.md">/dev/null`), is read; a backslash
escapes the next character (`it\'s`). A command is checked as written, and then again on up to two joined copies of the whole command, which approximate how the shell joins a backslash-newline continuation, so a target on the continued line (`cp a \` then `../CLAUDE.md`) is read. The copies are: (a) every continued line joined, whatever the quotes or comments, so it only adds refusals (a continuation inside single quotes, where the shell keeps the pair, is refused too, and `${#x}` still continues); (b) a line in which `#` starts a word (after a blank, `;`, `&`, `|`, `(`, `)` or at the line start) is not joined, because the shell ends a comment at the newline, so `echo x #\`, `cp a \`, `../CLAUDE.md` is read as `cp a ../CLAUDE.md`. For that test, escapes and quoted spans are removed from a copy of the line first, so a `#` inside quotes (an escaped quote `\"` inside double quotes does not end them) or after an escaped blank is not taken as a comment (and the line keeps joining). Only a space or tab before the `#` starts a comment; a carriage return, vertical tab or form feed does not, as in the shell. A copy is added only when it differs from the command as written and from the other copy. Every scan reads the concatenation line by line, except the `cd` scan below: each copy's `cd` chain is resolved on its own, from the hook's working directory, so a `cd` split across a continuation (`c\` then `d a`) is followed in the right order; the bases found in any copy all count, without duplicates. The limit on `cd` destinations below is unchanged: ten distinct relative destinations are allowed and eleven refused, as on `main`; a continuation that changes which `cd`s a copy sees can lower that number, and it fails closed. Two limits of the comment test: a `#` right after the `)` of a command substitution in the same word (`tee $(true)#z \`) is treated as a comment, so that line is not joined in copy (b) (the scan stays as permissive as `main` there, and copy (a) still joins it); and the test runs only on a line that ends in a continuation. Heredoc bodies are not modelled. ANSI-C quoting (`$'…'`) is not modelled: a `\'` inside it ends the quote for the scan, so such an operand can escape it. A long command of many lines or clauses is scanned in near-linear time (paths are
de-duplicated with one sort); if that sort fails the command is refused. On macOS awk a single clause is scanned in near-linear time: 1 MB of words joined by a continuation takes about 2 s, a 600 KB `cp` operand about 1 s and a 2 MB word of escapes about 2 s; 500,000 continued lines take about 6 s. One case is still slow, against the 30 s hook timeout: a continued line that holds a `#` and about a million backslash escapes (2 MB) takes about 20 s, because the comment test runs `gsub`, which is quadratic in its matches on BSD awk. The guard needs an awk whose `split(s, a, "")` splits into characters; with one that does not, it blocks. When the command anywhere contains a
destination the scan cannot read (`cd "$X"`, `cd -`, `cd a\ b`), even in a
heredoc body, every relative target is refused, and so it is past about ten
distinct relative destinations, nested or in sibling subshells (eleven
`(cd pkgN && …)` packages are refused; use absolute targets there). A `cd` that opens a command substitution
(`DIR=$(cd "$(dirname "$0")" && pwd)`) cannot move the shell and is skipped. It
is a guardrail against carelessness, not a security boundary.

### Why the self-check matters

[`check-collaborative-git.sh`](../payload/.agents/hooks/check-collaborative-git.sh)
verifies the runtime wiring *and* feeds the guard
safe Bash and `apply_patch` payloads, failing if a prohibited payload is not
blocked. The Codex seed uses project-local hooks supported on macOS/Linux;
Windows behavior is unverified.

That last one is the case worth having. A guard that has been neutered looks
exactly like a guard that is working, right up until it matters.

## Friday's own branch protection and hooks

Friday is public, and a GitHub ruleset on the default branch refuses its
deletion, force pushes, and changes that do not arrive through a pull request.
The review requirement on those pull requests is set server-side by the owner.

A consumer gets the same protection from a file, not from clicking it together in
settings: the seed `.github/rulesets/main.json`, which its owner applies with
`gh api` as
[the safety boundary](../payload/.agents/docs/git-guideline/safety-boundary.md#the-server-side-ruleset)
says. It adds what no hook can: the deletion, force-push and pull-request rules,
and the owner's approval, hold on the server even when a hook is skipped or never
installed, provided the agent works through its own account without admin rights;
an agent using an admin login is not bound by them. A private repository on a free GitHub plan cannot use rulesets; such a
consumer has the hooks only, which guard against mistakes, and must not be
described as more protected than that. Installing never calls GitHub or needs the ruleset.

Auto-merge follows from the ruleset. An agent arms it only after a fresh-agent
review ends with no must-fix or should-fix open, and only where the base branch's
rules guarantee that the owner's approval of the latest push still decides the
merge. The payload's `.agents/bin/check-auto-merge` checks that, and the guard
runs it when the agent types `gh pr merge <n> --auto --squash -R <owner>/<repo>`;
any other form with `--auto` is blocked. The check fails closed: when the rules
cannot be read, as on a free-plan private repository, the answer is no, and the
merge is left to a person. A repository opts out with `.agents/auto-merge` saying
`off`, read from the base branch of the target repository, so a change takes
effect only once it is merged. Merging or arming through `gh api` is refused in
its plain spellings ([what still passes](../payload/.agents/docs/git-guideline/safety-boundary.md#what-neither-layer-enforces));
the server-side ruleset, which needs the owner's approval of the last push, is the control that holds against the rest. The token check sees the hook's environment, not a shell profile's.
The conditions are in
[the safety boundary](../payload/.agents/docs/git-guideline/safety-boundary.md#arming-auto-merge).

Locally, this repository runs the payload's hooks themselves, not copies:

```sh
git config core.hooksPath payload/.agents/githooks
```

That path is the producer's. An installed consumer has the same hooks at
`.agents/githooks`, and `install.sh` wires that one.

**A clone from before this layout still points at `.githooks`**, which no longer
exists. git then finds no hook and runs none, without saying so. Check and fix
it after pulling:

```sh
git config --get core.hooksPath   # expect: payload/.agents/githooks
git config core.hooksPath payload/.agents/githooks
```

So the `pre-commit` secret scan, the `commit-msg` format check, and the
`pre-push` ref checks that consumers get also run on Friday's own commits and
pushes. A hook changed in the payload takes effect on the next commit here,
before it ships. `pre-push` decides from the refs Git is about to send, not
from the command text, so a deletion, a history rewrite, and a push to the
default branch are refused however the command was spelled: `--force`, `-f`,
a leading `+` on the refspec, `--delete` and `:ref` all reduce to the same two
tests. A person can still delete a remote branch or tag by typing its name in
their own terminal. The refs that `git push --mirror` deletes never reach the
hook; the runtime guard refuses that flag from an agent.

Two limits remain. `core.hooksPath` is per-clone configuration that is never
cloned, so a fresh clone runs no hook until someone sets it (in a consumer,
`bash .agents/bin/setup.sh` does). And the hooks are
a guard against mistakes, not a control surface: the server-side ruleset is the
part that holds when they are skipped.

## Non-goals and recovery

Friday installs entrypoints and a shared router, but it does not install a
domain glossary, issue tracker, Wayfinder map, prompt templates, judgment
rubrics, MCP configuration, consumer-specific PR verification, or personal
and vendor Skills. Consumer overlays may extend the shared baseline after
review, provided their references close within that project.

Friday also has no manifest, auto-discovery, automatic update/reconciliation,
or force mode. The existing-consumer workflow in
[Updating an existing consumer](./updating-consumers.md#updating-an-existing-consumer)
is a deliberate project change, not an automated refresh.

If preview finds a conflict, reconcile it rather than overwriting it. If an
install fails after preflight, inspect the partially created target before
retrying. Git history is the recovery mechanism: revert the reviewed consumer
adoption commit, or restore the selected pinned version in a new reviewed
consumer change. `--check` reports content and path-type differences; it does
not decide whether a merge is safe.
