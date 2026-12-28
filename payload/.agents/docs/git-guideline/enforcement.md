# Git Safety Enforcement: Ruleset, Guards and Limits

> **中文摘要**：`safety-boundary.md` 的參考頁：server-side ruleset 的設定方式、runtime guard 與
> Git hook 各擋什麼，以及兩者都擋不住、只能靠指示遵守的部分。

Reference for the [Collaborative Git Safety Boundary](safety-boundary.md).
Read it before you rely on a guard or hook to stop something, change one, or
set up the server-side ruleset.

## The server-side ruleset

The hooks are local, so a clone without them, a CI checkout or a call to the
GitHub API passes them by. The part that holds is a ruleset on the default
branch, and the owner applies it: changing branch protection is a
[checkpoint](safety-boundary.md#human-review-checkpoints). The ruleset binds the agent only where the agent works through its own
account without admin rights; where it uses an admin login, the ruleset does not
bind it (see below). The seed
`.github/rulesets/main.json` is the file, and it enforces what this document
assumes of the default branch:

- **No deletion** and **no force push** (`deletion`, `non_fast_forward`): the
  [prohibitions](safety-boundary.md#permanent-agent-prohibited-operations),
  on the server.
- **Changes arrive through a pull request** (`pull_request`): a direct push is
  a [checkpoint](safety-boundary.md#human-review-checkpoints). The ruleset does not make the merge a person's: that rule
  is instruction-only, and once the owner has approved, an account with write
  access can merge.
- **One approving review, from the code owner**, stale approvals dismissed on
  push, the last push approved by someone other than its author, and every
  review thread resolved. An agent's own approval of its own work therefore
  does not count.

The file has no required status checks, because they differ per repository.
Add the rule to `rules` before applying, with the names your workflows report:

```json
{ "type": "required_status_checks",
  "parameters": { "strict_required_status_checks_policy": false,
                  "do_not_enforce_on_create": false,
                  "required_status_checks": [ { "context": "<job name>", "integration_id": 15368 } ] } }
```

`15368` is GitHub Actions. Code-owner review needs `.github/CODEOWNERS`, which
Friday does not ship because it names a person: add a single line, `* @your-login`.

`bypass_actors` holds the repository admin role in `pull_request` mode, so the
owner can still merge by hand. An account that is an admin of the repository
bypasses the ruleset the same way. So the ruleset binds the agent only when the
agent uses its own account without admin rights. Where the agent uses an admin
login, such as the owner's own, the ruleset does not bind it, and the safety
boundary there rests on the hooks and on instruction alone. Emptying
`bypass_actors` does not change that: the agent would still hold admin rights,
and the owner could no longer merge their own pull request.

Run these from the repository root, as the repository's admin, in your own
terminal, never from an agent session (`OWNER/REPO` is the repository):

```sh
gh api --method POST repos/OWNER/REPO/rulesets --input .github/rulesets/main.json
```

POST adds a ruleset every time, so run it once. If `gh api --paginate repos/OWNER/REPO/rulesets`
already lists one for the default branch, replace it by its ID instead:
`gh api --method PUT repos/OWNER/REPO/rulesets/ID --input .github/rulesets/main.json`.

Check that it is in force. The first command reads the ruleset back and must
print nothing; the second lists the rules GitHub applies to the branch:

```sh
ID=$(gh api --paginate repos/OWNER/REPO/rulesets --jq '.[] | select(.name == "'"$(jq -r .name .github/rulesets/main.json)"'") | .id')
f='{name, target, enforcement, conditions, rules, bypass_actors}'
diff <(jq -S "$f" .github/rulesets/main.json) <(gh api repos/OWNER/REPO/rulesets/$ID | jq -S "$f")
gh api "repos/OWNER/REPO/rules/branches/$(gh api repos/OWNER/REPO --jq .default_branch)" --jq '.[].type'
```

A private repository on a free GitHub plan cannot use rulesets: the API answers
`Upgrade to GitHub Pro or make this repository public`. There the hooks are all
a consumer has, and they guard against mistakes, not against anyone who skips
them. Do not claim more for such a repository.

## Runtime guardrails and verification limits

Two layers enforce parts of the
[safety boundary](safety-boundary.md). They see different things, which is
why both exist.

**The runtime guard.** Friday installs and checks a Claude Code `PreToolUse`
adapter and a Codex `PreToolUse` adapter for `Bash` and `apply_patch`. Both
invoke the shared guard, which refuses the operations in the
[prohibitions table](safety-boundary.md#permanent-agent-prohibited-operations)
and the hook-enforceable checkpoints. It sees the command string and nothing
else: it cannot read a staged diff, and `git commit -F -` passes the message on
stdin where it is invisible. The checker validates the wiring and executes the
configured launchers against allow and block payloads.

**The push-time Git hook.** `.agents/githooks/pre-push` receives the refs and
object ids Git is about to send, so it decides from what a push *does* rather
than how it was written. Deleting a ref, rewriting history, and pushing to the
default branch are refused identically whether they were spelled `--force`,
`-f`, `+refspec`, `--delete` or `:ref`; for `--mirror`, see the gap below. One
exception is for a person: in their own terminal, the hook asks for the name of the remote branch
or tag to delete, and deletes it once they type it as shown (`refs/tags/<tag>`
for a tag). It never asks when an agent
CLI's variable, such as `CLAUDECODE` or `CODEX_THREAD_ID`, is set (so a command
typed inside an agent session is refused), when there is no terminal, or for the
default branch. An agent that hid those variables and faked a terminal, or typed
into a person's open terminal, would pass, so the prohibition still
binds. The default branch is
resolved from the local remote HEAD; when that reference is missing, malformed,
or locally dangling, the hook refuses every push until it can resolve the
checkpoint. A stale one, after the remote changed its default, protects the old
branch.

**The commit-time Git hooks.** `.agents/githooks/pre-commit` and
`.agents/githooks/commit-msg`, wired through `core.hooksPath` at install, see
the staged diff and the message however it was supplied, and apply to a
person's commits as well as an agent's. `pre-commit` refuses staged content
matching known credential formats. `commit-msg` refuses a message that breaks
the format rules in [`git-commit.md`](git-commit.md), including a summary too
vague to trace to one task. The runtime guard refuses `--no-verify`, its
bundled short form, and `-c core.hooksPath`, without which either hook could be
skipped. The checker executes both in a scratch repository.

## What neither layer enforces

Independent review established this list by
probing the guard directly; treat every row here as instruction-only, and do
not assume a rule has machinery behind it because it appears in a table above.

- **Local prohibitions, in some spelling.** The guard matches command shapes,
  not operations. `git checkout <path>` without `--`, which reads like a branch
  name, a path given another way, through a pipe or beside `--ours` or
  `--theirs`, words that a pipe adds to a command, most abbreviated options, and
  other commands that move or delete a ref or drop stored objects reach a
  prohibited outcome locally without matching a pattern, and plumbing
  equivalents of a blocked porcelain command generally do too. What leaves the
  machine is covered by `pre-push` below; what stays local is not.
- **`gh` reached by an unusual spelling.** A path prefix, `\gh` and a quoted
  `gh` are now refused for every merge or arming form, and a `gh api` call
  that names `enablePullRequestAutoMerge`, `mergePullRequest` or a
  `pulls/<n>/merge` path is refused, `$n` and `${n}` spellings included. Still
  passing: `eval`, a command handed over as text in a way the guard does not
  read (below), a command name or path built from a variable,
  `gh api graphql -F query=@file`, `--input`, `-f query="$Q"`, a query built by
  `"$(cat <<'E' … )"`, `gh alias`, and
  the other REST routes to a blocked operation (deleting through
  `gh api -X delete`, or changing branch protection, collaborators or
  visibility through their endpoints). Against these, the control that holds is
  the server-side ruleset, which requires the owner's approval of the last push
  ([above](#the-server-side-ruleset)).
- **Words the guard cannot read.** A variable, brace expansion or ANSI-C escape
  that stands for a word (`git $SUB --hard`, `git re{set,} --hard`,
  `$'--\x68ard'`); a variable or substitution standing for the subcommand
  words of `gh`; a quoted value of a `gh` flag that holds both an expansion and
  a space (`gh "$A $B" pr merge 12`). A dashed program such as `git-push`, or a
  variable in the place of `git`, is read as `git` only at the start of a
  command; the dashed program also after `sudo`, `env`, `timeout` or `xargs`
  and their options, not after other programs; the variable, only before a few
  words, such as `push`, that other programs hardly use.
- **A command handed over as text.** `eval "…"`, `ssh host "…"`, and a shell
  that reads its commands from a heredoc or a pipe (`bash <<EOF`,
  `cat <<EOF | bash`), where the line is wrapped or quoted again
  (`(git reset --hard)` in the body). A heredoc body is not read by every rule:
  those on `git restore` and `git checkout`, among others, do not apply there at
  all. The quoted text given to `bash -c`, `sh -c`, `zsh -c`,
  `git -c alias.<name>=`, `git config alias.<name>`, `git rebase --exec` and
  `git submodule foreach` is read as a command, its substitutions and groups
  included, but not a text with a blank that is quoted again inside it, a text
  pieced together from several quoted and unquoted parts, a command beside an
  escaped newline in `$'…'`, an alias of a single word or one that needs the
  words after it, an alias that is already or gets another way into the
  configuration, or text given to another program or Git command.
- **What follows some constructs may go unread.** A `case` inside a quoted
  `$(…)` (`"$(case a in a) git reset --hard;; esac)"`), a heredoc inside the
  `$(…)` of another heredoc's body, `$((cat <<'E' … ) | cat)`, `$[1<<2]` and a
  `${…}` inside another before a quote (`"${x:-${y#a}it's}"`) can lose the
  guard its place, so that a wrapped or quoted command inside or after them
  passes.
- **Whether a commit actually covers one task.** A vague summary is refused
  because a lumped commit cannot be given a specific one, but a
  specific-sounding summary on a mixed commit passes.
- **Whether a value the scanner does not recognise is a secret.** It matches a
  list of credential formats, not meaning. A custom or low-entropy credential
  passes, and so does an uppercase assignment that the keyword rule misses.
- **Commits that never reach the hooks.** `core.hooksPath` is per-clone local
  config, so a fresh clone, a CI checkout, or a worktree created outside the
  installer runs no commit-time hook at all until someone re-runs it. Plumbing
  (`git commit-tree`), `cherry-pick`, and server-side commits through the API
  bypass them by construction.
- **Refs that a mirror push deletes, where the command does not say so.** The
  guard refuses `git push --mirror` and `git -c remote.<name>.mirror=true push`.
  Where the configuration holds `remote.<name>.mirror`, as in a clone made with
  `git clone --mirror`, or gets it another way than `-c`, a plain `git push`
  deletes remote refs too, and Git does not tell `pre-push` about them. A mirror
  push that rewrites a branch is still refused. The server-side ruleset protects
  the default branch.
- **The self-approval rule, as described under
  [Human-review checkpoints](safety-boundary.md#human-review-checkpoints).**

The honest summary is that the guard is a best-effort tripwire against the
ordinary spelling of a mistake. It is not a control surface, and a rule that
matters must be enforced where the semantics are known -- in a Git hook that
receives the refs or the staged content -- or accepted as instruction-only.

The Codex hook is a non-managed project runtime seed, not managed-core content;
review and trust its pinned hash before relying on it. Handler ordering,
concurrency, and fail-closed behavior under hook error are verified only where
a project records that evidence. On `agy` CLI `1.5.25`, `.agents/hooks.json`
and `.agents/hooks/agy-pretool-adapter.sh` run both project guards for
`run_command` (hook failures before valid JSON is printed — such as a missing,
disabled, or invalid `.agents/hooks.json`, a launcher shell failure, or
overrunning `agy`'s 30 s hook timeout under load — fail open on `1.5.25`);
only `run_command` is guarded; every other `agy` tool, including any that sends
input to a running command, is not. Antigravity IDE and Gemini CLI remain
unverified. These hooks are
guardrails against mistakes, not a security boundary: where a hard boundary is
needed, use the runtime's own approval controls, branch protection, and
least-privilege credentials.
