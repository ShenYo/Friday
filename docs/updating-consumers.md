# Updating consumers

> **中文摘要**：如何讓既有 consumer 跟上某個 release：手動調和的流程、用
> `friday-lock` 查看 consumer 的狀態，以及維護者用 `friday-propagate`
> 把變更以 pull request 帶到各個 consumer。本文件只有英文版。

## Updating an existing consumer

An existing consumer is brought up to a release by `bin/friday-propagate`, which
opens the pull request (see [Staying current](../ADOPTING.md#staying-current)). Doing it by
hand is a reviewed reconciliation, not an installer upgrade: `--managed-only`
is for adopting the managed core, and a managed file that moved is a `CONFLICT`
there, never overwritten. Preview which files differ, against the release you
mean to take:

```sh
FRIDAY=~/.Friday
TARGET='/absolute/path/to/consumer'

bash "$FRIDAY/install.sh" --managed-only --check --release vX.Y.Z "$TARGET"
```

Read every `CONFLICT` and reconcile it in a reviewed consumer change. Sync
only the twenty-seven managed-core paths listed under
[Ownership](./architecture.md#ownership-managed-core-seeds-and-overlays), taking each from the release
(`git -C "$FRIDAY" show "vX.Y.Z:payload/$rel" > "$TARGET/$rel"`, and keep the
mode of the Git hooks and scripts). Preserve consumer seeds, runtime
integration, and overlays; do not copy a whole `.agents/` directory. Then run
`bash .agents/bin/setup.sh` in the consumer (`--check` first to preview) to wire
the clone, and `bash "$FRIDAY/bin/friday-lock" write "$TARGET"` to refresh the
lock.

Propagation offers a seed a consumer lacks, once, and never touches a seed that exists. A
seed the consumer's `origin/main` does not have, and its lock's `seeds_offered` does not list,
is written into the sync pull request (or a seeds-only pull request, on `chore/friday-seeds-<tag>`,
when nothing else is behind), under its own heading with its release's Capability and Action
text. It is yours after merge. To decline it, delete the file from the branch before merging:
the lock records the offer, so it is not offered again. A seed whose release marks it required
says not to decline it instead ([the mark](../CHANGELOG.md#seed-changes)). A lock from before the field gets every
missing seed offered once, and so does a fresh `--managed-only` install, which records none
(`seeds_offered: []`); over an existing lock it keeps the seeds that lock already lists. Delete
from the branch any it does not want, unless the body marks it required. `--dry-run` and
`--status` list what would be offered.

To decide that, a run and a `--dry-run` fetch each consumer's `origin main` (updating its
`origin/main` and `FETCH_HEAD`); when the fetch fails, an `in sync` consumer is skipped with a
note and a `behind` one is refused. The branch is cut only from a local `main` equal to that
`origin/main`. A seed is written only as a new file in real directories: a file, link or
submodule where a parent directory belongs, or anything already at the path (ignored or
untracked), refuses the consumer before anything is written.

A release that *changes* a seed needs a hand edit the sync does not make, because propagation
never overwrites a seed. Its changelog entry has a `### Seed changes` section (capability, who
is affected, action, check), in the format [`CHANGELOG.md`](../CHANGELOG.md#seed-changes) sets
out, and `friday-propagate` copies that section into the pull request body. Make the edit in the
same pull request, then run the check the section names. When the body says `Seed changes: none`,
nothing needs reconciling by hand.

After reconciliation, verify the consumer rather than treating the installer
as an update engine:

```sh
(cd "$TARGET" && bash .agents/hooks/check-collaborative-git.sh)
bash "$FRIDAY/bin/friday-lock" check "$TARGET"
git -C "$TARGET" diff --check
```

The checker runs a consumer extension when one exists. Review the resulting
consumer diff and create one atomic consumer commit under that repository's
own rules. Friday has no force mode, manifest, auto-sync, or automatic
reconciliation.

## Knowing where a consumer stands

`install.sh` writes `.friday-lock.json` into the target: the Friday commit it
was installed from, the release tag that names that payload when there is one
(always, for a release install; `null` when a `--working-tree` payload matches
no release), and the sha256 of every managed-core file as installed.

[`bin/friday-lock`](../bin/friday-lock) reads it back. Only a payload consumer
has one. A repository that wants one of the payload's hooks without adopting
the payload keeps its own copy, and Friday does not track it.

```sh
bin/friday-lock check <target>     # or run it from inside the consumer
bin/friday-lock write <target>     # refresh after a reviewed reconciliation
```

`check` compares the consumer with the Friday checkout it runs from, so on a
checkout whose payload is ahead of the release the consumer took, it reads
`behind`: Friday has moved on, not the install went wrong. To check a consumer
against the release it took, name it: `FRIDAY_TREE=vX.Y.Z bin/friday-lock check
<target>`.

The states, and the distinction is the point:

| state | means | what to do |
| --- | --- | --- |
| `in sync` | every recorded file matches and the payload has not moved | nothing |
| `drifted` | a file in the consumer no longer matches what the lock recorded | somebody edited a managed-core file locally; reconcile it |
| `tag-moved` | the lock records a release tag, and Friday's tag of that name now points at a different payload than the lock recorded (a tag this clone lacks is reported as not verified, not as moved) | trust the commit in the lock, not the tag; find out who moved it, then `friday-lock write` |
| `behind` | Friday's payload moved since the lock was written, or a file joined the managed core (listed as `new in the payload`) | take the change in a reviewed commit, then `friday-lock write` |
| `retired` | the lock records a file Friday no longer manages | delete it or keep it as the consumer's own, deliberately, then `friday-lock write`. On a consumer with nothing else to carry, `friday-propagate` names it and touches nothing. When it does carry a change, its pull request names the file, and merging that pull request records it as the consumer's own unless it is deleted on that branch first |
| `ahead` | the consumer holds a payload Friday has not merged yet | do **not** copy the payload over it |
| `diverged` | two payload lines exist, neither containing the other | check out the Friday branch you mean to carry |

**`behind` is decided by content, never by comparing commits.** A Friday commit
that only touches a README moves no payload hash and so raises nothing. So a
`behind` always means there are files to take.

[`bin/managed-core.txt`](../bin/managed-core.txt) is the single source of truth
for which files are managed and which are consumer-owned. A payload file listed
as neither fails the tool loudly rather than shipping unchecked
([history](./history.md#2026-10-22-the-git-hooks-were-missing-from-the-managed-core-list)).

## Carrying a change out to consumers

A managed-core change has to reach every consumer, and doing that from memory
leaves stale counts behind
([history](./history.md#2026-10-22-the-git-hooks-were-missing-from-the-managed-core-list)).

Run it from a `main` that matches `origin/main`; step 4 of
[`AGENTS.md`](../AGENTS.md#changing-the-payload) says how to confirm that. The
run pins the commit a release tag names (see [Releases](./releases.md#releases)) and carries only that
commit's tree, so an uncommitted payload edit, a payload change merged to
`main` but not yet released, or a Friday commit made while it runs, cannot
reach a consumer.

```sh
bin/friday-propagate --dry-run ~/Github_Folks/pet_care ~/Desktop/Finance_App_Project
bin/friday-propagate           ~/Github_Folks/pet_care ~/Desktop/Finance_App_Project
```

Per consumer it asks [`friday-lock`](../bin/friday-lock) where that repository
stands, and **only when it is `behind`** branches from its `main`, copies the
managed-core files whose content actually moved, refreshes the lock, commits,
pushes and opens a pull request.

It refuses rather than guesses:

| situation | what happens |
| --- | --- |
| `in sync` | nothing, quietly |
| `drifted` | **refused** — somebody edited a managed-core file there; copying over it would destroy the edit and the reason for it |
| working tree not clean | **refused**, not stashed around |
| a consumer file changes after that check, before it is written | **refused**, the change left in place |
| pulling the consumer's `main` brings drift, or changes what has to be carried | **refused**, back on `main`, nothing written |
| HEAD leaves the sync branch before the write or the commit | **refused**, and it says where HEAD is |
| `retired` only | **refused**, the retired files named; deleting them is the owner's call |
| a file joined the managed core and the consumer's copy differs from the release's | carried when it is byte-identical to the copy in the release its lock records; **refused**, the file named, when it was edited, is a link or untracked, or that release cannot be read (judged again after the pull). By hand, in the consumer's own pull request: move its own content elsewhere, replace the file with the release's copy, merge, run again |
| Friday not on `main` | **refused**, before any consumer is read |
| no release tag, or the tag is not on `main`, not annotated, or not on `origin` | **refused**, before any consumer is read |
| `tag-moved` | **refused** — the lock's release label can no longer be trusted; a person reconciles it |
| the branch already exists | **refused** |
| `gh` fails after the push | reported as a failure with the command to finish by hand, never counted as opened |

**It never merges.** The human review checkpoint is the one control in this
platform that has never been bypassed, and a propagation tool is a poor place
to start.

To see where every consumer stands after a release, without changing anything,
run `bin/friday-propagate --status <consumer>...`. It prints one row per consumer: the release tag
(checked on `origin`), the `friday-lock` state read from the consumer's `origin/main` (after a
`git fetch`, which updates `origin/main` and `FETCH_HEAD` and is the only write), the open sync pull request with its URL, and the seeds it would be offered (`SEEDS TO OFFER`, or `none`). A consumer on
a feature branch is marked `on <branch>, not main`; a path that cannot be read is a row with the
reason. Exit status: `0` all in sync with no seed to offer, `3` something is not in sync or has
a seed to offer (its lock state can still read `in sync`), `2` a tool error or an
unreadable row.

### Merging the sync pull requests

The person who reviews them can merge them all with one command and one
confirmation, instead of opening each repository. Run it yourself, in your own
terminal, with your own `gh` login; an agent does not run it. Read the pull
requests first: typing the release tag is your approval of them. The terminal
is not proof of a person: an agent with a pseudo-terminal could answer. The rule
forbids it; nothing in the script stops it.

```sh
bin/friday-merge-syncs <consumer>...
bin/friday-merge-syncs --tag vX.Y.Z <consumer>...
```

For each consumer it takes the open pull request into `main` from the
repository's own branch that `friday-propagate` makes for that release
(`chore/sync-managed-core-<tag>`, or `chore/friday-seeds-<tag>`), never a
fork's, and checks its head commit. It tells `gh` the repository (`-R`) from
the clone's `origin` URL, ssh (with or without a user) or https, resolving an ssh host alias with
`ssh -G`; a consumer whose `origin` names no repository is refused. A pull
request is `ready` only when every managed file is byte-identical to the
release, mode included, the lock records that release and agrees, `main` has
not changed a managed file or the lock since the branch was cut, it is not a
draft, GitHub calls it mergeable, and it has checks that have all passed, ended
neutral or been skipped. A cancelled run does not count beside a newer finished
one with its workflow name and check name; an older failure stays a failure,
since it may come from another event (`push` beside `pull_request`). Two
workflows with a check of the same name stay two checks. A pull request with no
checks is not ready.

`--ignore-check <name>` (repeatable, before the paths) is for a check known to
fail for a reason outside the pull request, such as an outside service that
refuses the account that opened it, and named by the person who runs the
command. It is not for a failing test.

```sh
bin/friday-merge-syncs --ignore-check '<check name>' <consumer>...
```

The name is matched exactly and whole against a check's name or a status
context. A named check that failed or is still pending does not make the pull
request not ready, and its row says `IGNORED checks:` with each one and its
workflow. Every other rule stays; when the named checks are the only checks it
is not ready, since nothing vouches for it, and beside an ignored check that did
not pass another check must have succeeded (skipped or neutral is not enough). A named check that stops passing between the table and
the merge refuses that merge. A name that matched no check is said, so that a
typing mistake is seen. There is no default list, environment variable or file.

Files changed beyond the managed files, the lock and the offered seeds are
listed, with their diff, for you to read; they do not make it not ready. So is
the lock when something other than the fields the sync writes (`friday.repo`,
`commit`, `tag`, `synced`, `managed_core`, `seeds_offered`) changed in it.
Control characters in what is shown, the bidirectional ones included, are
replaced by `?`.

It then prints a table and asks once. What you typed before the question is
thrown away. Typing the release tag squash-merges the ready ones, each bound to
the head commit that was checked, after its head and checks are read again;
anything else merges nothing. Unless standard input and standard output are both
a terminal it merges nothing, so do not pipe or redirect it; no flag or
environment variable skips the question. A failed merge is named and the others
go on. A change to a consumer's `main` between the check and the merge is not
seen.

Exit status: `0` every consumer named is merged or `in sync`; `3` at least one
is not (not ready, no pull request, not confirmed, no terminal); `2` a tool
error, an unreadable consumer or a failed merge, which wins over `3`.

### Checking and syncing from the consumer

A consumer does not need the owner, or a Friday checkout, to learn whether it is
behind or to take a release: `.agents/bin/friday-check` reads the difference and
`.agents/bin/friday-sync` opens the sync pull request for that one repository,
through the release's own `friday-propagate`. Nothing runs on a schedule. How to
use them, their exit statuses and the trust they need are in
[Staying current](../ADOPTING.md#in-the-consumer-check-then-sync);
`tests/friday-update.sh` proves them locally with a stand-in `gh`.

### Why this is a local command and not a CI bot

The consumers are private and sit in two other accounts than Friday's, so a
CI-hosted bot needs a cross-repository token with write access to all of them,
living in a secret. A developer machine's `gh` already has that access — scoped to a
person rather than to an always-on workflow — and the end result is identical:
pull requests a human still merges. [Issue #7](https://github.com/ShenYo/Friday/issues/7)
covers the CI-hosted variant if the consumers ever go public or a token is issued.
A consumer's own owner needs no cross-repository token:
[Checking and syncing from the consumer](#checking-and-syncing-from-the-consumer).
