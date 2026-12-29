# Releases and lifecycle

> **中文摘要**：release 與 lock 的關係、release 的版本規則與發行流程，
> 以及 Friday 的生命週期治理（B06）。本文件只有英文版。

## Releases and the lock

A **release** is an annotated tag `vMAJOR.MINOR.PATCH` on a reviewed commit on
`main`, pushed to `origin` (see [Releases](#releases)). It is the only thing a
consumer receives: `install.sh` and `friday-propagate` both take a release,
never a branch and never whatever a checkout holds at the moment. The consumer's
`.friday-lock.json` records the release's tag, the commit that last changed the
payload, and the sha256 of each managed file as installed (see
[Knowing where a consumer stands](./updating-consumers.md#knowing-where-a-consumer-stands)).

```text
  Friday checkout (~/.Friday)                 consumer project
  +----------------------------+              +----------------------------+
  | main  --o--o--o            |              | managed core   identical   |
  |              \             |  install.sh  | seeds          yours       |
  |           [v1.1.0] --------+------------> | overlays       yours       |
  |                            |  (the tag's  | .friday-lock.json          |
  | feature branch, edits      |   tree only) |   tag, commit, sha256      |
  |   never installed, unless  |              +-------------^--------------+
  |   --working-tree           |                            |
  +-------------|--------------+          .agents/bin/setup.sh: hooks and
                |                         links, in every clone (the install
                v                         runs it too)
  bin/friday-propagate: the tag's managed-core changes become a pull request
  in each consumer that is behind; a person merges it.
  bin/friday-lock: writes the lock at install and propagate; check compares a
  consumer with its lock and with Friday.
```

## Releases

A release is an annotated tag `vMAJOR.MINOR.PATCH` on a reviewed commit on
`main`. The commit is the record; the tag is its name, and a tag can be moved
where a commit cannot. Any reviewed change on `main` may be released, the
documentation included; only a release whose payload or
[`bin/managed-core.txt`](../bin/managed-core.txt) differs gives consumers
anything to take, and `friday-propagate` leaves the others alone.

- **PATCH** for documentation-only changes, the payload's documents included.
- **MINOR** for changes to what runs: the Skills, the Git hooks and the guard
  scripts.
- **MAJOR** for a large structural change.

The release note is the entry for the release, in the file for its major version
under [`docs/changelog/`](./changelog/), which [`CHANGELOG.md`](../CHANGELOG.md)
links: what changed, and what a consumer must do. The entry's heading is
`## vX.Y.Z (YYYY-MM-DD)`, the date being the day, in Taipei time (UTC+8), on
which the release pull request was prepared or approved.

### Cutting a release

1. **Prepare the release pull request.** In the newest changelog file, rename
   `## Unreleased` to the new heading. Change release documents only:
   `docs/changelog/`, `CHANGELOG.md`, the two READMEs, the two adoption guides
   and this file. CI ([`bin/release-tag check`](../bin/release-tag)) fails a pull
   request that adds a release heading and changes anything else, or whose
   heading is malformed, not first in the newest file, or not higher than every
   one before it.
2. **The owner approves it. That is the decision to release**: merging it
   publishes, with nothing left to confirm. Merge it with squash or a merge
   commit. A rebase merge of a release pull request with several commits
   releases nothing: the run on the last one only warns.
3. **The [`Release`](../.github/workflows/release.yml) workflow does the rest.**
   On the push to `main` it makes the annotated tag on the merged commit, with
   the entry as its message, pushes that one tag, and creates the GitHub Release
   with the same text. A push whose newest file has `## Unreleased` on top, or a
   version that was in the changelog before the push, releases nothing.
4. **See that it worked.** The run is green, and the release is there:

   ```sh
   gh run list --workflow release.yml --limit 3
   gh release view vX.Y.Z
   ```

   Then carry it to the consumers: `bin/friday-propagate <consumer>...`. A
   person merges the pull requests it opens, one by one or, after reading them,
   with `bin/friday-merge-syncs <consumer>...`.

**When the run fails**, read its log. It never moves, deletes or forces a tag,
so after a passing fault run it again (`gh run rerun <run-id> --failed`): it
creates what is missing. Run it again for the release commit even when later
commits have reached `main`: a later run never cuts that release. It warns that
the version has no tag only while that version is on top; with `## Unreleased`
above it, it says there is nothing to release, without a warning.

Until the tag is out, a pull request with `## Unreleased` on top can fail
`seed-changes`, and so `tests`, when the release changed a seed: the check still
compares with the release before. Do not add a Seed changes section for it. Get
the tag out, then run the pull request's checks again.

Where the workflow cannot do it, do it by hand:

```sh
git tag -a vX.Y.Z <commit> --cleanup=verbatim -F <file with the entry>
git push origin vX.Y.Z
gh release create vX.Y.Z --notes-from-tag
```

Without `--cleanup=verbatim` Git drops every line that starts with `#`.

**A maintenance release of an older major** is cut by hand. Put the new heading
first in that major's file, above its newest, in a release pull request;
`check` accepts it when it is higher than every version of that file, and the
workflow does not publish it. After merging, run the commands above on the
merged commit.

A fork gets the workflow too, and it runs once the fork enables Actions. The
approval in step 2 is a gate only where the default branch requires it; without
that, whoever merges releases.

`install.sh` installs a release the same way: by default the highest release
tag on `origin`, chosen and checked as below, or the one named with
`--release vX.Y.Z`, which may be any valid release, old or new. When the
highest tag on `origin` is not in the local checkout, it refuses and says to
fetch the tags; it never falls back to a lower local tag. It refuses, writing
nothing, when none qualifies, and says to fetch tags or cut one. A release
older than the one that added `--working-tree` has no such flag; its own
installer runs under its old interface and installs its own tree, which is
exactly the release.

Pushing any tag, and creating, editing or uploading to a GitHub Release, are
checkpoints
([`safety-boundary.md`](../payload/.agents/docs/git-guideline/safety-boundary.md)):
an agent pushes a tag, including through `--tags` or `--follow-tags`, or
publishes a release, only when the user names the tag and its commit in the
current turn. Neither Friday's guard nor `pre-push` checks it; it is enforced
by instruction. The workflow is not an agent: it releases what the owner
approved.

`bin/friday-propagate` carries only releases: the highest tag of the exact form
`vX.Y.Z` on `origin` by default (listed with one `git ls-remote --tags origin`,
so a tag only this clone has is never the default; a pre-release such as
`v1.1.0-rc1` is never one), or the one named with `--tag vX.Y.Z`, old or new. Either way, the seed notes
and the previous release are read only from release tags that are on `origin`
as the same tag object; a tag only this clone has is not read. It also refuses,
before any consumer is touched, when `origin` lists a release tag that this clone
holds as a different object, naming each and giving the command that replaces them with
`origin`'s (`git fetch --force origin refs/tags/vX:refs/tags/vX`; a plain `fetch --tags` does not).
It refuses, before any consumer is read, when `origin` has no release tag or
cannot be read, when the highest tag on `origin` is not in the local checkout
(it does not fall back to a lower one), or when the tag is not on `main`, is
not annotated, or is not on `origin` as the same tag object. It notes, without carrying, payload
changes on `main` that no release holds yet. Each pull request lists the Friday
commits that changed `payload/` or `bin/managed-core.txt` since the release
(or, for an older lock, the commit) the consumer's lock recorded.

`friday-lock check` prints the recorded release on a `release:` line, `none`
for a lock that records no tag. `friday-lock write` records the release tag
`friday-propagate` named, or the release tag on the commit it reads, or, when
none is there, the newest release with the same payload and the same
managed-core list. If the tag of that name later points at different content,
`check` reports `status: tag-moved`: trust the commit in the lock, not the tag.
A tag this Friday clone does not have is not reported as moved, since a clone
that has not fetched it looks the same: when the recorded commit is here,
`check` prints that the tag is not found and not verified; when the commit is
missing too, nothing can be compared and it says nothing about the tag. Either
way the other checks decide the status.

## Lifecycle governance (B06)

> **中文摘要**：Friday 的 MVP 採「可審查 release（tag + commit）+ consumer 手動採用」模式：
> repository owner 負責維護；備援採 GitHub successor（人選尚未設定），並以 fork 為備案；
> 不自動同步、不強制更新，也不自動 rollback。

This section is normative for Friday's MVP lifecycle.

- The repository owner is the primary Friday maintainer, accountable for release
  review, recovery proposals, and recording the decision. The owner chose a
  [GitHub successor](https://docs.github.com/en/repositories/creating-and-managing-repositories/access-to-repositories#about-successors)
  as the backup (2026-12-23): after the owner's death that person can ask GitHub
  Support, with proof and a waiting period, to transfer or archive the repository.
  Inviting one in the account settings, and their acceptance, is **PENDING**.
  Until then, and for anyone else, the fallback is a fork, which cuts its own
  releases. Neither covers a temporary absence: releases and merges wait.
- A release is an annotated tag `vMAJOR.MINOR.PATCH` on a reviewed commit on
  `main`. A consumer's `.friday-lock.json` records the tag and, as the record it
  trusts, the commit that last changed the payload at that release, whose
  payload is the release's byte for byte; the tag is a label, and a tag that
  moves is reported by `friday-lock check` as `status: tag-moved`. Mutable
  branch names are not releases.
- A consumer owner manually adopts a reviewed release and preserves that
  consumer's seeds, runtime integration, and overlays. `friday-propagate` offers
  a missing seed once, in the pull request the owner reviews, and records the
  offer in the lock's `seeds_offered`; it never changes a seed that exists. Friday does not
  auto-sync or automatically update an existing consumer.
- When recovery is needed, the Friday maintainer proposes a reviewed rollback
  or reconciliation. The consumer owner executes the reviewed revert or
  reconciliation in that consumer repository; Friday never force-updates or
  automatically rolls back a consumer.
- Every candidate release requires a disposable-project replay before consumer
  adoption. A real new-machine replay, validation with a third genuine
  consumer, and cross-runtime closure remain **PENDING** follow-up work.

Vendor Skills, including Matt Pocock Skills, stay in the personal layer that
installs them, vendor-pristine. Friday manages only the portable project-local output contract
in [`scratch-files.md`](../payload/.agents/docs/scratch-files.md); it neither
installs nor copies vendor Skills and does not claim runtime invocation or
precedence enforcement.
