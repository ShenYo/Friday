# Adopting Friday

> **中文摘要**：`install.sh` 預設安裝最新的 release，不是這個 checkout 目前的內容；
> 新專案用 `install.sh`，既有專案用 `--managed-only` 只拿 managed core、seeds 留給專案自己
> 調和；clone 之後執行 `setup.sh`；之後由你自己（採用者）在更新過的 checkout 執行 `friday-propagate` 開 pull request，upstream 不會替你開。

## Choose your path

- **Consume `ShenYo/Friday` releases (the default).** You need nothing but the
  upstream repository: clone it, and `install.sh` installs the highest annotated
  release tag on `origin`. Later releases reach your projects as pull requests that you
  open yourself: pull your Friday checkout and run `friday-propagate` (see
  [Staying current](#staying-current)); nobody upstream opens pull requests in
  your repositories. A release that changes a seed says so in its changelog
  entry ([Seed changes](./CHANGELOG.md#seed-changes)). Apart from the fork
  section, everything below is written for this path.
- **Fork and cut your own releases (advanced).** The installer takes a release,
  never the checkout, so a fork must cut its own annotated
  `vMAJOR.MINOR.PATCH` tags on its `main` and push them to its `origin`. The
  producer slug is set in `bin/friday-lock` and takes effect only in a release
  cut after that edit, so the first fork release comes before the first
  consumer install. The steps are in
  [Cutting releases from a fork](#cutting-releases-from-a-fork).

Two ways in. A blank repository is a handful of commands. An existing project
needs one judgement call, made once, and this page exists because that call was
not written down.

## Prerequisites

Prerequisites are Git, Bash and `jq`; `friday-propagate` also needs `gh`,
authenticated, with push access to each consumer; and the `agy` hook adapter
also needs `mktemp`, `perl`, and `sleep` (without any of `jq`, `git`, `bash`,
`mktemp`, `perl`, or `sleep`, every `agy` `run_command` is denied). A consumer that takes later releases
needs an `origin` remote with a `main` branch. `.agents/bin/setup.sh` and
the `CLAUDE.md`
seed ship from `v1.1.0`; a release before that (`v1.0.0`, `v1.0.1`) has neither,
its installer wires the clone itself, and a project installed from one has no
`setup.sh` to run after a clone (there, `git config core.hooksPath
.agents/githooks` is the part a fresh clone lacks). The installer is a script in
a local Friday checkout; if there is none yet, one line gets it (the path is a
convention, not a requirement: the scripts find the kit from their own
location):

```sh
git clone https://github.com/ShenYo/Friday.git ~/.Friday
```

The commands on this page are for Bash. Where your terminal runs zsh, the macOS default, run `bash` first: an
interactive zsh does not take `#` as the start of a comment.

That checkout is a development checkout, often on a feature branch or with
uncommitted edits, so `install.sh` never installs what it holds. It installs a
release: the highest annotated tag `vX.Y.Z` on `origin`, chosen and checked the way
`friday-propagate` does (on `origin` as the same tag object, reachable from
`main`). It exports that release's tree and runs the release's own `install.sh`
on it, so what is installed does not depend on what the checkout
looks like. The lock records the release's tag and the last commit in it that changed `payload/`, which
can differ from the release's commit that the install prints. `--working-tree` installs the checkout as it
is, with a warning, for developing Friday itself.

## A blank repository

```sh
FRIDAY=~/.Friday
TARGET=<your new repo>

git -C "$TARGET" init

bash "$FRIDAY/install.sh" --check "$TARGET"   # preview; writes nothing
bash "$FRIDAY/install.sh" "$TARGET"           # the highest release on origin
bash "$FRIDAY/install.sh" --check "$TARGET"   # every file line should read IDENTICAL
```

To pin a release instead of taking the highest on `origin`, add `--release vX.Y.Z` to
the install. When no release qualifies (`origin` has none or cannot be read, or the
highest release on `origin` is not in this checkout, not annotated, or not on `main`)
the install refuses and says how to fetch or cut one; it writes nothing.

The install ends by running the payload's own self-check, so broken runtime wiring
fails now rather than the first time someone relies on the boundary.

Then verify, rather than assuming. `FRIDAY_TREE` makes `friday-lock` read the
release itself, so this checks the project's bytes against that release; a plain
`friday-lock check` reads the Friday checkout's working tree, which on a
development checkout is ahead of the release and would say `behind` about a
correct install:

```sh
# vX.Y.Z is the tag on the install's first line, "release: vX.Y.Z (commit ...)"
FRIDAY_TREE=vX.Y.Z bash "$FRIDAY/bin/friday-lock" check "$TARGET"   # expect: status: in sync
(cd "$TARGET" && bash .agents/hooks/check-collaborative-git.sh)
git -C "$TARGET" status --short
```

Review the resulting worktree diff, then decide separately whether and how to commit it
under the project's own rules.

### When an agent runs the install

This is for a blank repository. An existing project has expected seeds and
follows `--managed-only` in the next section instead. The preview and the
install are two separate decisions, and an agent takes only the first on its
own.

1. **Check the inputs.** `TARGET` is a repository root with a `.git`
   directory. `FRIDAY` is a different directory, holds `install.sh` and
   `payload/`, and is a clean checkout of `main`: `git -C "$FRIDAY"
   symbolic-ref --short HEAD` prints `main` and `git -C "$FRIDAY" status
   --porcelain` prints nothing. The checkout's own `install.sh` starts the run
   (it picks the release and hands over to the release's installer), so it
   should be the reviewed one. Stop and let the person choose if it is not.
   Nothing in `FRIDAY` runs before this holds, because the preview executes its
   `install.sh`. Also write down the release the person named, or that they
   asked for the newest. Done when the paths and the release are written down.
2. **Preview.** Run only `bash "$FRIDAY/install.sh" --check "$TARGET"` (with
   `--release vX.Y.Z` when one was named), by its full path, and report the
   `release:` line and the complete `NEW`/`IDENTICAL` result. Any `CONFLICT` or
   nonzero exit ends the workflow here. Do not edit either repository to make
   the preview pass.
3. **Ask for the install.** The preview does not authorize the write, and
   neither does the request that started the work. Install only after a new
   message from the person that names this `TARGET` and this release.
4. **Install and verify.** First confirm again that `FRIDAY` is clean and on
   `main`, and that the preview named the authorized release; if either moved,
   stop. Then run `bash "$FRIDAY/install.sh" "$TARGET"` with the same flags, the
   second preview, `FRIDAY_TREE=vX.Y.Z bash "$FRIDAY/bin/friday-lock" check "$TARGET"`
   (the tag from the `release:` line),
   `(cd "$TARGET" && bash .agents/hooks/check-collaborative-git.sh)` and
   `git -C "$TARGET" status --short`. Report each result as observed. Done when
   every one of them succeeded: the install exited 0, the second preview reads
   `IDENTICAL` on every file line, the lock check reads `status: in sync` against
   the authorized release, and the
   self-check passed. If any step fails or the install stops partway, report it
   and stop. Recovering the target is the person's decision, made from its Git
   history.

`install.sh` is the only thing that writes. The agent does not edit Friday,
its payload or the lock to get there. The release is recorded in the target's
lock, and in the target's own adoption commit, in that project's convention.

## An existing project

A project that already has its own `AGENTS.md`, `.agents/AGENTS.md`,
`.gitignore` or runtime wiring takes only the managed core:

```sh
bash "$FRIDAY/install.sh" --managed-only --check "$TARGET"   # preview; writes nothing
bash "$FRIDAY/install.sh" --managed-only "$TARGET"
```

`--managed-only` copies the managed core of the release, runs `.agents/bin/setup.sh`
and writes the lock. The seeds stay yours, whatever they hold, and the preview
lists each one so you see what is left to reconcile by hand. A fresh install records
none of them as offered (`seeds_offered: []`), so the next [propagation](#staying-current)
offers each missing one once; delete from its branch any you do not want, unless the body marks it required. Over an
existing lock, it keeps the seeds that lock already lists, so one you declined stays declined:

```
NEW .agents/docs/agent-rules.md
...
SEED AGENTS.md (yours; not touched)
SEED CLAUDE.md (missing; setup.sh creates it from Friday's seed)
SEED .agents/AGENTS.md (yours; not touched)
SEED .agents/protected-paths.conf (missing; not created)
SEED .gitignore (yours; not touched)
SEED .claude/settings.json (yours; not touched)
SEED .codex/hooks.json (identical to Friday's; not touched)
SEED .agents/hooks.json (missing; not created)
```

A `SEED` line can also read `(missing; not created)`, `(missing; setup.sh creates it from
Friday's seed)` for the two root pointers when the release ships `setup.sh`, or
`(identical to Friday's; not touched)`.

It works with the default release, with `--release vX.Y.Z`, and with
`--working-tree`. Without `--managed-only` the same project would be refused,
with a `CONFLICT` on every seed that differs: that is the right reading for a
blank repository and the wrong tool for an existing one.
The self-check still runs last, and fails until the seeds that carry the guard wiring
(`.claude/settings.json`, `.codex/hooks.json`, `.agents/hooks.json`) are the project's own and wired.

### Reading the preview

`--check` writes nothing. What it does write when you run it for real keeps the
refuse-before-writing preflight: any `CONFLICT` refuses the whole install and
nothing is written. Look only at the path on each `SEED` or `CONFLICT` line.

| Line | What it is | What to do |
| --- | --- | --- |
| `SEED AGENTS.md` | your root pointer | **expected** — keep yours; it only has to point at `.agents/AGENTS.md` ([command below](#the-pointer-and-the-ignore-entries)) |
| `SEED CLAUDE.md` | your root pointer for Claude Code | **expected** — keep yours; it only has to import `.agents/AGENTS.md`. If it is missing, `setup.sh` (v1.1.0 on) creates it from the seed |
| `SEED .agents/AGENTS.md` | your routing table | **expected** — keep yours and add Friday's routing rows to it; if it is missing, take the seed, or the self-check fails |
| `SEED .agents/protected-paths.conf` | your protected-paths list | **expected** — keep yours; if it is missing, nothing is protected until you add one (an empty copy of the seed is enough to start) |
| `SEED .gitignore` | yours | **expected** — append Friday's entries ([command below](#the-pointer-and-the-ignore-entries)) |
| `SEED .gitleaks.toml` | your gitleaks configuration | **expected** — keep yours, with the allowlist block below; the managed `secret-scan.yml` reads it, and fails until the project has one (a copy of the seed is enough to start) |
| `SEED .claude/settings.json` | your runtime wiring | **expected** — add Friday's three handlers ([below](#the-runtime-handlers)), do not replace the file; if it is missing the install's self-check fails until you do |
| `SEED .codex/hooks.json` | your Codex wiring | **expected** — add Friday's one handler, do not replace the file; the self-check fails without it |
| `SEED .agents/hooks.json` | your `agy` wiring | **expected** — add Friday's `friday-guards` group, do not replace the file; if it is missing the install's self-check fails until you do |
| `SEED .agents/auto-merge` | your auto-merge switch | **optional** — keep yours; if it is missing, that means `on`: an agent may arm auto-merge where [the conditions](#auto-merge) hold. Write `off` to opt out |
| `SEED .github/rulesets/main.json` | your branch ruleset | **optional** — take the seed if you want [the server-side ruleset](#the-server-side-ruleset); the self-check does not need it |
| `CONFLICT core.hooksPath` | another hook manager, such as husky, is already wired | **decide first** — wiring Friday's hooks replaces it, so move its checks to CI in a reviewed change, then unset it |
| `CONFLICT .git/hooks` | hooks that `core.hooksPath` would stop running | **decide first** — move what they do to CI, or drop them deliberately |
| `CONFLICT .claude/skills/<name>` | a Skill link `setup.sh` would make is blocked, or two Skills share a name | **decide first** — rename or remove the one in the way |
| **`CONFLICT` on anything else** | **the managed core** | **a real conflict** — see below |

The `SEED` lines are the files Friday seeds and then leaves to you (the full list is the `!` entries in `bin/managed-core.txt`). Everything
else it ships is the managed core, which must end up byte-identical. A managed
file that is already identical is not a conflict; it reads `IDENTICAL`.

A project's own commit-time checks (tests, lint) have no place in the managed hooks today, because an edited hook
reads `drifted`: move them to CI.

To get a seed from the release you installed, or to read it beside your own copy (`TAG` is the tag on the install's
first line):

```sh
cd "$TARGET"
TAG=vX.Y.Z
seed() {
  [ ! -e "$1" ] || { echo "exists, not overwritten: $1" >&2; return 1; }
  mkdir -p "$(dirname "$1")" && git -C "$FRIDAY" show "${TAG:?set TAG first}:payload/$1" > "$1" ||
    { rm -f "$1"; return 1; }
}
seed .agents/AGENTS.md                                    # writes a seed you do not have
git -C "$FRIDAY" show "${TAG:?set TAG first}:payload/.claude/settings.json"   # prints one, to merge by hand
```

#### The pointer and the ignore entries

After the block above has set `TARGET` and `TAG`, this adds the pointer line to your `AGENTS.md` and Friday's entries
to your `.gitignore`. It only appends what is not there yet, so running it again changes nothing. Read the diff.
An `AGENTS.md` that is a link is left alone. If your `.gitignore` already has
`docs/temp/*` and keeps a file there with a `!` line, delete the added `docs/temp/` line: it would hide that file.

```sh
add_lines() {
  cd "${TARGET:?set TARGET first}" || return 1
  [ -L AGENTS.md ] || grep -qF '.agents/AGENTS.md' AGENTS.md ||
    printf '\n%s\n' 'Read `.agents/AGENTS.md` before working in this repository.' >> AGENTS.md
  lines=$(git -C "$FRIDAY" show "${TAG:?set TAG first}:payload/.gitignore") || return 1
  [ -z "$(tail -c 1 .gitignore 2>/dev/null)" ] || echo >> .gitignore
  printf '%s\n' "$lines" | while IFS= read -r line; do
    grep -qxF -e "$line" .gitignore 2>/dev/null || printf '%s\n' "$line" >> .gitignore
  done
}
add_lines
```

If you keep your own `.gitleaks.toml`, add this block to it, or the managed scan fails on Friday's own files and stays red,
because it reads the whole history. The lock records a sha256 beside the name `secret-scan`, which reads as a key, and
`.agents/hooks/check-collaborative-git.sh` holds deliberately fake credentials for its tests:

```toml
[[allowlists]]
description = "Friday: the lock's sha256 lines, and a hook's deliberately fake test credentials"
paths = ['''^\.friday-lock\.json$''', '''(^|/)\.agents/hooks/check-collaborative-git\.sh$''']
```

If your `.gitleaks.toml` uses the older `[allowlist]` table, do not add the block beside it: gitleaks then stops with "[allowlist] is deprecated, it cannot be used alongside [[allowlists]]". Add those two paths to the `paths` of your `[allowlist]` instead.

The managed `secret-scan.yml` scans the whole Git history, so one old leaked or fixture credential keeps it red until it is
allowlisted. It runs on a push to `main` only (and on pull requests), on `ubuntu-latest`, so it uses Actions minutes in a
private repository. A project that already runs gitleaks gets a second scan.

### The runtime handlers

The self-check stops at the first thing missing, so wire all of these before you run it:

| File | Matcher | Friday's handler |
| --- | --- | --- |
| `.claude/settings.json` | `Bash` | the collaborative Git guard |
| `.claude/settings.json` | `Bash` | the protected-paths guard |
| `.claude/settings.json` | `Write\|Edit\|MultiEdit\|NotebookEdit` | the protected-paths guard, the same command |
| `.codex/hooks.json` | `^(Bash\|apply_patch)$` | the collaborative Git guard, in the only entry with this matcher |
| `.agents/hooks.json` | `run_command`, in a group `friday-guards` | the `agy` adapter |

It also needs `.agents/AGENTS.md`. For a wiring file you do not have, `seed` it. For one you have, these add
Friday's entries to it. Commit your files first, run only the lines for the files you have, each once, and read the
diff. A file `jq` cannot read, one with comments for example, stays as it is: merge that one by hand. Where your `.codex/hooks.json` already has an entry with
Friday's matcher, move Friday's handler into that entry's `hooks` array instead.

```sh
add_entries() {
  git -C "$FRIDAY" show "${TAG:?set TAG first}:payload/$1" > friday.new &&
    jq -s "$2" friday.new "$1" > merged.new &&
    { diff "$1" merged.new; mv merged.new "$1"; }
  rm -f friday.new merged.new
}
add_entries .claude/settings.json '.[1].hooks.PreToolUse += .[0].hooks.PreToolUse | .[1]'
add_entries .codex/hooks.json '.[1].hooks.PreToolUse += .[0].hooks.PreToolUse | .[1]'
add_entries .agents/hooks.json '.[1] + {"friday-guards": .[0]["friday-guards"]}'
```

### A real conflict

A CONFLICT on one of the twenty-seven managed-core files means your copy and
Friday's have diverged. Reconcile it file by file, in a reviewed commit, against
the release you are taking:

```sh
git -C "$FRIDAY" show "vX.Y.Z:payload/<path>" | diff - "$TARGET/<path>"
# Take Friday's version. Commit yours first: this writes over it.
git -C "$FRIDAY" show "vX.Y.Z:payload/<path>" > "$TARGET/<path>"
```

Take Friday's version unless you can say precisely why yours differs. If you
keep a difference, it is no longer managed core and this whole mechanism
stops being able to tell you anything about it. A hook or script must stay executable (`chmod +x`).
Then run the install again.

### What the install does for you

From `v1.1.0`, `.agents/bin/setup.sh` is part of the managed core and the install
runs it in the target (an earlier release has none, and its installer wires the
clone itself): it sets `core.hooksPath`, links the runtime guard and the Claude Code
Skills, and creates `AGENTS.md` and `CLAUDE.md` only if they are missing. It
never overwrites what it did not create, so your own pointers stay as they are.
The one thing it replaces is a dangling `.claude/skills/<name>` link that points
into `../../.agents/skills/` (the only form it writes); any other dangling link is
reported as a CONFLICT and left. To preview it on its own:

```sh
cd "$TARGET"
bash .agents/bin/setup.sh --check   # exits 1 when it would change something
```

Never copy a whole `.agents/` directory: that would overwrite the routing table
you just merged.

### Why not just let the installer merge

Because a three-way merge on a file that carries a safety boundary can produce
something neither side reviewed. Refusing and handing the decision back is the
slower, duller, correct behaviour — see `payload/.agents/docs/git-guideline/safety-boundary.md`.

## What the install checks and refuses

`--check` reports `NEW`, `IDENTICAL` or `CONFLICT` (and, with `--managed-only`,
`SEED`), exits nonzero on conflicts, and does not copy, chmod, create links, or
run the self-check. Both modes validate prerequisites, every destination, and
the target's existing hook setup (an effective `core.hooksPath`, from any config
scope, that is not `.agents/githooks`, or hooks or hook symlinks in `.git/hooks`
that wiring would bypass) before any target write. The target is the repository
root, not an `.agents/` subdirectory, and has a `.git/` directory (a linked
worktree is refused, because the install writes `core.hooksPath`, which is shared by
every worktree of a repository, and a linked worktree's branch may not carry
`.agents/githooks`; install into the main worktree).
They also check the `.claude/skills/<name>` links `setup.sh` will make, for the
Skills as they will be once the copy is done (the target's own `.agents/skills`
plus the payload's): a name two Skills share, a real file or directory in the
way, a link elsewhere, and a dangling link that the copy would make live or that
`setup.sh` did not write are all conflicts, so the install is refused rather
than stopped halfway. Unexpected destination symlinks, including ancestor
symlinks, conflict; the only links accepted are the three exact hook links (the
Claude collaborative-Git and protected-paths links, and the Codex one), a `.claude/skills/<name>` link that is already correct, and a
dangling one into `.agents/skills/` that `setup.sh` will replace.

Installation fills missing files and preserves identical content. It refuses
different content rather than overwriting it, including `.claude/settings.json`.
There is deliberately no force mode. Review and reconcile conflicts in the
target project first, then preview again. Project-specific files alongside the
payload remain local; only payload-owned hook scripts receive executable modes.
Preview compares content and path types, not executable modes. Preflight is
not a transaction: a later I/O or self-check failure can leave new files in
place, and concurrent target changes are outside this guarantee. Inspect the
result before retrying; never run concurrent installers against one target.
Friday copies its closed payload into the target; it does not copy the whole
Friday repository or link the target back to Friday.

## After adopting

```sh
FRIDAY_TREE=vX.Y.Z bash "$FRIDAY/bin/friday-lock" check "$TARGET"   # in sync, against that release
bash "$TARGET/.agents/hooks/check-collaborative-git.sh"
```

`bash "$FRIDAY/bin/friday-lock" check "$TARGET"` compares the consumer with the
Friday checkout it runs from, so it reads `in sync` only while that checkout's
payload is the release the consumer took. Once Friday has moved on it reads
`behind`, and [Staying current](#staying-current) says what brings the consumer up to the
next release.

The first commit passes through the hooks the install just wired. They want a typed subject and, for a change
this large, a body:

```sh
cd "$TARGET"
git add -- <the files you reviewed>
git commit -m "chore: adopt Friday vX.Y.Z" \
  -m "Install Friday vX.Y.Z so that Git and the agent runtimes run its hooks and guards."
```

Then put [the line for after a clone](#after-every-clone) in your project's README.

### The server-side ruleset

The hooks are local, and `gh` or the REST API passes them by. The server-side
part is a GitHub ruleset on the default branch, and a full install gives you the
file for it, `.github/rulesets/main.json` (with `--managed-only` you get it with
`seed .github/rulesets/main.json`): no deletion, no force push, changes
through a pull request, and one approving review from the code owner. It is a
seed, so you may edit it, and the install never applies it: the owner does, with
their own admin login, using the commands in
[the enforcement reference](payload/.agents/docs/git-guideline/enforcement.md#the-server-side-ruleset).
Before applying, add your required status checks and a `.github/CODEOWNERS`
file, as that section says. The ruleset binds the agent only when the agent
uses its own account without admin rights; an agent working through an admin
login, such as the owner's own, is not bound by it.

A private repository on a free GitHub plan cannot use rulesets. There you have
the hooks only, which guard against mistakes; do not claim more for it.

### Auto-merge

Once a pull request's review is done, an agent arms auto-merge, but only where
the base branch's rules make the owner's approval of the latest push decide the
merge. The payload's `.agents/bin/check-auto-merge` checks that, and the guard
runs it before it lets `gh pr merge <n> --auto --squash -R <owner>/<repo>`
through; every other form with `--auto` is blocked. To qualify, apply the ruleset
above, give `.github/CODEOWNERS` the single line `* @your-login`, allow
auto-merge in the repository's settings, and have the agent act through its own
write-access login with no `GH_TOKEN` or `GITHUB_TOKEN` set. A repository that
cannot read its rules, such as a free-plan private one, never qualifies, and the
merge stays a person's. The repository must be owned by a user, not an
organization, because the CODEOWNERS line names a user. The token check sees the
environment of the hook process; a token exported only in a shell profile is not
visible to it, so keep the profile free of both variables as well. Merging or
arming through `gh api` (`enablePullRequestAutoMerge`, `mergePullRequest`, a
`pulls/<n>/merge` path) is refused in its plain spellings, not in every spelling
([what still passes](payload/.agents/docs/git-guideline/enforcement.md#what-neither-layer-enforces));
the control that holds against the rest is the server-side ruleset, which needs the
owner's approval of the last push. Use the plain form above. To opt
out, put `off` in `.agents/auto-merge`, a seed the install creates saying `on`.
The check reads that file from the base branch of the target repository, not from
the local checkout, so a change takes effect only once it is merged. Check a pull
request yourself:

```sh
.agents/bin/check-auto-merge <n> -R <owner>/<repo>
```

## Staying current

A new Friday release reaches a consumer as a pull request, and each machine then
catches up its own clones. Find the situation that matches, and follow its
steps. `$FRIDAY` is your Friday checkout (`~/.Friday` above), and `$CONSUMER` is a
consumer repository's clone.

| Situation | Who, where | Go to |
| --- | --- | --- |
| You want to know whether your repository is behind, or to take a release | anyone, in the consumer's clone | [In the consumer](#in-the-consumer-check-then-sync) |
| Friday cut a new release | you, on the machine that runs `friday-propagate` | [1](#1-friday-cut-a-new-release) |
| A propagate pull request merged in a consumer | every machine that has that consumer's clone | [2](#2-a-propagate-pull-request-merged) |
| You are about to run `install.sh` or `friday-propagate` | the machine you run it on | [3](#3-before-running-friday-on-a-machine) |
| You are not sure where a consumer stands | any machine | [4](#4-where-does-a-consumer-stand) |

### In the consumer: check, then sync

Nothing tells a consumer on a schedule that a release is out; you ask when you
want to know, from any directory in the consumer's clone:

```sh
.agents/bin/friday-check                  # against the highest release tag
.agents/bin/friday-check --to vX.Y.Z      # against a release you name
.agents/bin/friday-check --diff           # also print the full diff
```

It prints the release this repository is on, the one compared with, the state,
the managed files the sync would add or change and those no longer managed, local
edits to managed files, the seeds it would be offered and the changelog of every
release in between, and ends with the `friday-sync` command that takes that
release, or says nothing is to be done. It changes nothing in the repository, its
Git refs or GitHub. It compares the files checked out, and reads which seeds are
missing from the last `origin/main` you fetched, so pull `main` first. Exit
status: `0` in sync, `1` there are differences, `2` an error, which is never
reported as in sync.

To take the release:

```sh
.agents/bin/friday-sync                   # or --to vX.Y.Z
```

It prints the same report, then runs that release's own `friday-propagate` on this
repository: a clean tree on `main` is needed, and it opens one sync pull request
with your `gh` login and Git identity. It asks no question, never merges, arms
auto-merge or force-pushes, refuses what `friday-propagate` refuses (a dirty tree,
an edited managed file, an existing branch) with the reason, and refuses `--to`
a release older than the one in use. Exit status: `0` done or nothing to do, `1`
refused, or the push or pull request failed (the reason is printed), `2` an
error.

Both need `git` and `jq` (the sync also `gh`, and an `origin` remote with a `main` branch) and no Friday checkout: they clone
the repository `.friday-lock.json` names (`friday.repo`, so a fork works) into a
temporary directory and remove it on exit. `FRIDAY_URL` names another URL or path
to clone from, for tests. **They run code of Friday's release tags**, so a
consumer trusts whoever can push a tag there. A consumer that does not have the
two scripts yet gets them with one sync run from a Friday checkout (step 1).

### 1. Friday cut a new release

1. Bring the checkout up to date. Do step 3 first.
2. Preview what would change in each consumer, then open the pull requests:

   ```sh
   bash "$FRIDAY/bin/friday-propagate" --dry-run ~/path/to/consumer ...
   bash "$FRIDAY/bin/friday-propagate"           ~/path/to/consumer ...
   ```

   It opens one pull request in each consumer that is behind, carrying the
   managed-core files that moved. A consumer that is already current is left
   alone. It never overwrites a seed. A seed the consumer lacks is offered
   once, in the same pull request (or a seeds-only one when nothing else moved);
   delete it from the branch to decline it (not one the body marks required), and it is not offered again. The
   pull request body carries the `### Seed changes` section of every release in
   the consumer's range ([the convention](./CHANGELOG.md#seed-changes)), says in
   one line when no seed changed, and names a release that changed seeds but has
   no section; an edit to a seed the consumer already has is yours to make by
   hand.
3. To see where each consumer stands (release tag, lock state read from its
   `origin/main`, open sync pull request, and `SEEDS TO OFFER`) without changing
   anything, run
   `bash "$FRIDAY/bin/friday-propagate" --status ~/path/to/consumer ...`. It exits
   `0` when all are in sync with no seed to offer, `3` when something is not or a
   consumer has seeds to offer (even with its lock `in sync`), `2` on a tool error
   or an unreadable row. `TAG` is the release compared with, not the one the consumer is on, and `LOCK` says how
   the consumer's `origin/main` stands against it (`behind` for one on an older release). The release a consumer
   is on is `friday.tag` in its `.friday-lock.json`.
4. Review and merge each pull request. A person does this. Then do step 2 on
   every machine.

Check: `bash "$FRIDAY/bin/friday-lock" check "$CONSUMER"` reports `in sync` after
the merge. More detail is in
[Carrying a change out to consumers](./docs/updating-consumers.md#carrying-a-change-out-to-consumers).

### 2. A propagate pull request merged

On every machine that has a clone of that consumer:

1. Pull it:

   ```sh
   git -C "$CONSUMER" switch main && git -C "$CONSUMER" pull --ff-only
   ```

2. Re-run the wiring, because a release can change the hooks or the Skill links:

   ```sh
   (cd "$CONSUMER" && bash .agents/bin/setup.sh)
   ```

   Check: `(cd "$CONSUMER" && bash .agents/bin/setup.sh --check)` reports nothing
   left to change.
3. If the pull request changed `.codex/hooks.json`, Codex skips the project's
   hooks until you trust them again: open the project in Codex, run `/hooks`, and
   trust them. A change to the hook scripts alone needs no new trust. To see that the hooks run, ask Codex to run
   `git branch -d friday-trust-probe`: the guard answers `BLOCKED:`. An answer from Git that there is no such
   branch means they do not.
4. Start a new agent session in the project, so it loads the new files.

### 3. Before running Friday on a machine

`install.sh` and `friday-propagate` always use a release, not what this
checkout holds, but they find releases through it. Fetch first:

```sh
git -C "$FRIDAY" fetch --tags origin && git -C "$FRIDAY" switch main && git -C "$FRIDAY" pull --ff-only
```

Check: `git -C "$FRIDAY" describe --tags --abbrev=0` names the newest release
on [Releases](https://github.com/ShenYo/Friday/releases).

### 4. Where does a consumer stand?

```sh
bash "$FRIDAY/bin/friday-lock" check "$CONSUMER"
```

To see several consumers at once, run `bash "$FRIDAY/bin/friday-propagate" --status <consumer>...`: a read-only table of release tag, lock state, open sync pull request and `SEEDS TO OFFER`; a consumer with seeds to offer makes it exit `3`.

`in sync` means current. Every other state, such as `behind` or `tag-moved`, and
what to do about it, is in
[Knowing where a consumer stands](./docs/updating-consumers.md#knowing-where-a-consumer-stands).

## After every clone

A teammate reads your project, not this page, so put this line in the project's README:
"After you clone, run `bash .agents/bin/setup.sh`: Git does not clone the hook setting."

`core.hooksPath` is per-clone config that is never cloned. A fresh clone or a CI
checkout runs **no commit-time hook** until someone sets it again. After cloning,
and after the project's Skills change, run:

```sh
bash .agents/bin/setup.sh   # --check to preview; in a linked worktree it never writes shared Git config
```

Run it once per clone, in the main worktree. That config is shared by every
worktree of the repository, and a relative `core.hooksPath` is resolved against
each worktree's own root, so once the main worktree is wired a linked worktree
(`git worktree add`) already runs the hooks of its own checkout. In a linked
worktree, run it only to check that, or after its branch adds, removes or renames
a Skill: it links that worktree's `.claude/skills` and the other worktree-local
files, and reads the shared config without writing it. If the repository was never
wired, the linked worktree reports `CONFLICT core.hooksPath (unset; run bash
.agents/bin/setup.sh in the main worktree <path>)`: go to that path and run it
there. In a bare repository there is no main worktree, so it instead gives the one
command to run once: `git -C <path> config core.hooksPath .agents/githooks`.

This cannot be fixed by a hook. The checker reports it as a note rather than a
failure, because a CI checkout never has it and never will.

### What setup.sh does

Run it from anywhere inside the consumer, after cloning it and again after adding, removing
or renaming a Skill. `--check` previews and writes nothing. In a linked worktree the first
item below only reads the shared `core.hooksPath` and never writes it; the others run as
in the main worktree.

It does four things:

- sets `core.hooksPath` to `.agents/githooks` (an effective value from any
  config scope that is something else is a `CONFLICT`, not overridden), and
  reports Git hooks that are missing or not executable, and hooks or hook
  symlinks in `.git/hooks` that it would bypass;
- links `.claude/hooks/guard-collaborative-git.sh` and
  `.codex/hooks/guard-collaborative-git.sh` to the shared guard, and
  `.claude/hooks/guard-protected-paths.sh` to the protected-paths guard (Claude only);
- creates the root `AGENTS.md` and `CLAUDE.md` from the seeds when they are
  missing, and leaves them alone whatever they say when they are present;
- links every Skill under `.agents/skills` (a directory holding `SKILL.md`, at
  depth 1 or 2) as `.claude/skills/<name>`, taking `<name>` from the Skill's
  `name:` frontmatter, else its directory name, so Claude Code sees them.
  Entries in `.claude/skills` that are dangling or match no Skill are
  reported as `STALE` for a person to remove (names starting with `.` are skipped).
  A Skill directory that is a symlink is not followed: one resolving outside
  `.agents/skills` is reported as `SKIPPED`, and an alias inside it, such as
  `git-commit -> git/commit`, is ignored silently.

It never overwrites, moves or deletes something it did not create. The one
exception is a dangling `.claude/skills/<name>` link that points into
`../../.agents/skills/`, the only form it writes, which it replaces; any other
dangling link is a `CONFLICT`. Anything in the way is reported as `CONFLICT <path> (<reason>)` and left alone while the
rest still runs, and the exit status is then 1; so is `--check`'s when
something would change. A second run changes nothing and says
`nothing to change`. The install runs this same script in the target, which `install.sh`
only does in the main worktree.

## Starting an agent in a bootstrapped project

> **中文摘要**：安裝會 seed root [`AGENTS.md`](./payload/AGENTS.md)、
> [`CLAUDE.md`](./payload/CLAUDE.md) 與 [`.agents/AGENTS.md`](./payload/.agents/AGENTS.md)；
> 不會生成 `GEMINI.md` 或 `setup-ai.sh`。clone 一個 consumer 之後、以及新增／移除／
> 改名 Skill 之後，執行 `bash .agents/bin/setup.sh`。先讀兩個 AGENTS，再選擇已安裝的
> 單一 runtime 啟動；各 runtime 的 trust 與原生行為仍須各自驗證。

From the target repository root, read the two installed instruction entrypoints
before asking an agent to change anything:

```sh
cd '/absolute/path/to/new-project'
sed -n '1,240p' AGENTS.md
sed -n '1,240p' .agents/AGENTS.md
```

If Claude Code is already installed, launch it from that root with `claude`.
If Codex is already installed, launch it separately from that root with
`codex`; choose the runtime you intend to use rather than treating both as an
automatic sequence. In the first prompt, ask it to read the root instructions
and report the instruction documents it loaded plus its branch, HEAD, and
working-tree status before editing.

Friday seeds a root `CLAUDE.md` that imports `.agents/AGENTS.md`, and does not
generate `GEMINI.md` or `setup-ai.sh`. Whether a Claude session actually loaded
the import is runtime behavior this guide cannot guarantee, so keep asking the
agent to report the instruction documents it loaded. Native workspace trust,
callback delivery, precedence, and other runtime behavior remain
runtime-specific evidence work. On `agy` CLI `1.5.20`–`1.5.25` (observed in a scratch
consumer clone), launching `agy` from the repository root automatically loads
`AGENTS.md` and `.agents/AGENTS.md` and discovers project Skills under
`.agents/skills/` (honoring `disable-model-invocation: true`; a Skill's
instructions are not active until it is invoked); on `1.5.25` it also runs both
project guards on `run_command` via `.agents/hooks.json` and
`.agents/hooks/agy-pretool-adapter.sh` (only `run_command` is guarded; every
other `agy` tool, including any that sends input to a running command, is not;
hook failures before valid JSON is printed, such as a missing or invalid
`.agents/hooks.json`, a launcher shell failure, or overrunning `agy`'s 30 s
hook timeout under load, fail open on `1.5.25`).
Antigravity IDE 2.36.0 live consumer behavior and Gemini CLI remain unverified
here, so this guide intentionally provides no speculative launch command for
Gemini CLI.

## Cutting releases from a fork

A fork is its own producer, and the installer runs the `bin/friday-lock` of the
release it installs. Releases up to and including `v1.3.0` hard-code
`ShenYo/Friday` in their own `bin/friday-lock`, so a consumer installed from
one of them records the upstream producer. Do this in order:

1. Clone your fork, not upstream (`git clone <your fork's URL>`), so that
   `origin` is the fork, and run every command from that checkout. The
   installer and `friday-propagate` check release tags against `origin`, and the
   installer needs a local `main`.
2. Set the producer slug (below) on a branch and merge it into the fork's
   `main` through a pull request: a release is cut on a reviewed commit on
   `main` (`docs/releases.md`), and Friday's `pre-push` hook refuses a push to
   the default branch when the hooks are wired (`docs/safety.md`).
3. Number your first release above every release tag the fork already has
   (upstream's newest is `v1.13.0`), so that its version order is unambiguous.
   Without `--release` (or `--tag` for `friday-propagate`), the installer and
   `friday-propagate` choose the highest `vMAJOR.MINOR.PATCH` tag on `origin`,
   read with one `git ls-remote --tags origin`; tags that only your checkout
   has, such as ones fetched from an upstream remote, are not considered for
   choosing the default release. If
   that tag is not in your checkout, the tool refuses and tells you to fetch
   the tags; it does not fall back to a lower one. An explicit `--release` or
   `--tag` accepts any valid release tag, old or new. With or without `--tag`,
   the seed notes `friday-propagate` puts in a pull request come only from
   release tags that are on `origin`, as the same tag object: a tag only your
   checkout has is not read, and `friday-propagate` refuses if `origin` holds a release tag as a
   different object than your checkout's; it names each one and gives the
   `git fetch --force origin refs/tags/vX:refs/tags/vX` command that replaces it with `origin`'s
   (a plain `fetch --tags` does not)
   (`bin/friday-seed-check` has no network and reads every local release tag).
   Bring in upstream changes
   later through a branch and a pull request like any change. A seed change
   that came from upstream must be written into your own changelog entry as a
   Seed changes section, because `bin/friday-seed-check` and
   `friday-propagate` read the fork's entries, by the fork's tag names and its
   top entry. When the merge brings release headings into
   `docs/changelog/v1.md` that collide with the fork's own (both have
   `## v1.4.0`, say), rename or drop upstream's colliding headings and write
   any seed change into the fork's own entry: both tools select an entry by its
   heading, so the fork's release would otherwise pick up upstream's Seed
   changes section.
4. After the release pull request merges, pull `main` and cut an annotated tag
   on the commit on `main` that holds the slug edit (normally the release
   commit, which renames the changelog entry):
   `git tag -a vX.Y.Z <commit> --cleanup=verbatim -F <file with the changelog entry>` (the tag's
   message is the entry, as `docs/releases.md` says),
   then push only the tag: `git push origin vX.Y.Z`. Cutting and pushing a
   release tag is a person's step (`docs/releases.md`). The tag must be
   annotated, on `main`, and the same tag object on `origin`. Once the fork
   enables Actions, merging the release pull request does this step
   (`docs/releases.md`). In a fork without any release tag, the required
   `tests` check can stay red until the first one is on `origin`.
5. Install from that checkout, for example `bash install.sh --check <target>`
   and then `bash install.sh <target>`.

A fork's consumer locks must name the fork. The producer slug is set once, as
the default of `PRODUCER` near the top of `bin/friday-lock`. A lock that names
another producer is refused, with a message naming both.

Change the default before the fork's first consumer is installed. A consumer
whose lock already names another producer, upstream included, is refused from
then on. To move one over, first check it against the producer it records
(`FRIDAY_PRODUCER=<that producer> bin/friday-lock check <consumer>`). When
that reads `in sync` or `behind`, run `bin/friday-lock write <consumer>`;
`behind` only means the fork's payload has moved on, and the next propagation
carries that. When it reads `drifted`, settle the drifted files first: writing
takes the files as they are for the new baseline, so drift written over is no
longer reported. For any other status, do what that status's own message
says, then check again before writing. `FRIDAY_PRODUCER` overrides the default
for one command; do not export it from a shell profile.

The hook messages in `payload/.agents/githooks/` and the links in
`payload/.agents/docs/agent-rules.md` point at upstream `ShenYo/Friday` on
purpose. They are managed-core bytes: making them follow the slug would change
files every consumer carries, and so need a release that every consumer then
syncs. The clone command in `install.sh`'s error text names upstream too; it
is not copied to consumers, so a fork may edit it.

## What adoption does not give you

Read `payload/.agents/docs/git-guideline/enforcement.md` before relying on
any of this. It lists what nothing enforces — `gh` and REST API routes, git
plumbing, per-clone `core.hooksPath`, and more. These are guardrails against
mistakes, not a security boundary.
