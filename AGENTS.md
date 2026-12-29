# Agent Instructions

Friday is the shared baseline for projects. Everything under `payload/`
**ships**: `install.sh` copies all of it into a new consumer, and
`bin/friday-propagate` carries later changes to the **managed core** of
existing ones as pull requests. A managed-core change reaches every consumer.
A consumer-owned file reaches new installs only; see below.

Git and GitHub operations here follow
[`payload/.agents/docs/git-guideline/`](payload/.agents/docs/git-guideline/):
the same rules this repository ships, and the authority on them.

## Changing the payload

Each step ends on the condition that says it is done.

1. **Add or remove a file in both places.** These are
   [`bin/managed-core.txt`](bin/managed-core.txt) (either a managed entry or
   a `!`-prefixed consumer-owned one), which `install.sh` and `friday-lock`
   both read, and the `expected` inventory at the top of
   `tests/install-smoke.sh`, kept by hand on purpose as the independent check.
   Both tools refuse a payload they cannot account for. The smoke test fails in step 3 when its inventory and
   the payload disagree, and it names the path and the direction. Done when,
   with the change in place, neither of these appears:

   ```text
   bin/friday-lock check <any consumer>     → classified neither managed nor consumer-owned
   bash install.sh --working-tree --check <empty git repo> → undeclared payload file
   ```

2. **A changed hook runs here first.** This repository's `core.hooksPath` is
   `payload/.agents/githooks`, so the hook you edit is the one your next
   commit and push run. There is no copy to keep in step. A broken hook stops
   Friday's own commits before it can reach a consumer. Done when a commit on
   your branch has run the changed hook, and the hook is still mode 100755:
   `hooks-drift.yml` fails a payload hook that is not executable, because git
   skips such a hook without stopping the commit. A clone that has not set
   `core.hooksPath` runs no hook at all.
   [`docs/safety.md`](docs/safety.md#fridays-own-branch-protection-and-hooks)
   says how to set it.

3. **Prove it in a real install.** Run
   `bash tests/install-smoke.sh docs/temp/<purpose>/<date>`. Done when both
   `PASS:` lines print. This is the checker run that counts, because it
   self-checks inside a fresh install.

4. **After merge, propagate from a current `main`.** A run pins the commit
   checked out here at its start and takes everything from that commit's tree:
   which files are managed, their content and mode, what `friday-lock`
   compares against, and the commit each consumer's lock records. An
   uncommitted edit under `payload/`, or a Friday commit made while the run is
   going, cannot reach a consumer, and the sync branch, the lock and the pull
   request body always name one commit. The changelog's Seed changes text is
   read once, from `main` at that starting commit. It refuses to run from any
   branch but `main`. After pulling a consumer's `main` it checks it again, and
   refuses if that pull brought drift or changed what has to be carried. It looks at
   each consumer file again just before writing it, and refuses rather than
   overwrite a concurrent edit. It writes the lock from the index, so the lock
   records what the commit holds. It returns each consumer to `main`, except
   when HEAD left the sync branch or a commit did not land; then it stops and
   says where things are. `tests/friday-propagate.sh` proves each of these.

   Two things are still instruction-only. One is **one run at a time**: two
   overlapping runs on one consumer can still move each other's HEAD between
   the checks and the commit. The run detects that and stops, but it cannot
   prevent it. The other is **freshness**. A checkout behind
   `origin/main` lacks the change, so it cannot carry it: consumers read
   `in sync`, or `ahead`, which is refused, and nothing is opened. So first
   run `git switch main && git pull --ff-only`, and confirm that
   `git rev-parse HEAD` equals `git rev-parse origin/main`. Then
   `git log -1 --format=%h -- payload/` names the commit the sync branch and
   the lock will carry. For a merged pull request, that is the PR's own
   commit, not the merge commit, because git skips a merge whose `payload/`
   matches its parent's. Run `bin/friday-propagate --dry-run <consumer>…`,
   read the file list, and run it again without `--dry-run`. Set
   `FRIDAY_PROPAGATE_TRAILERS` to any attribution lines the sync commits
   should carry. Done when every consumer that was `behind` has a pull
   request. A person merges each one.

## What the files will not tell you

- **[`docs/threat-model.md`](docs/threat-model.md), read from the base branch,
  decides the severity of a gap in a guard or a hook.** Name it in the brief of
  every review of one.
- **Consumer-owned files reach new installs only.** Propagation carries managed
  core and skips every `!` entry, because a consumer reconciles its seeds by
  hand. To change one of those files (the `!` entries in
  `bin/managed-core.txt`) in existing consumers, open a pull request in each.
  The release's changelog entry must have a `### Seed changes` section (at its
  end, by convention; [`CHANGELOG.md`](CHANGELOG.md#seed-changes));
  `bin/friday-seed-check` fails CI without it, and the propagation pull request
  body carries it.
- **A change to `bin/friday-lock` is proven by `bash tests/friday-lock.sh`.**
  It builds a scratch kit and consumer for each state, including a file that
  joins or leaves the managed core. Done when it reports `all … passed` and a
  case for the change fails against the old script, which the test takes as
  `LOCK_UNDER_TEST=<path>`.
- **Run the checker inside an installed target.**
  `check-collaborative-git.sh` run from `payload/` reports
  `Claude guard link missing`, on `main` as well, because `payload/` is not an
  installation. Step 3 is the place to run it.
- **Edit `README.md` and `README.zh-TW.md` in the same commit**, and
  `ADOPTING.md` with `ADOPTING.zh-TW.md`. CI runs
  `bin/check-readme-parity.py` on both pairs: it fails when the `##`, `###` or
  fenced-block counts, the set of numbers, or the paths of the relative links
  differ, when a link path does not resolve, or when a term in
  `bin/readme-stale-terms.txt` is in either file. It does not compare link
  anchors, and it cannot check that the two say the same thing, so the anchors
  and the wording are still yours to compare.
- **A release's note lives under [`docs/changelog/`](docs/changelog/)**, one file
  per major version, linked from [`CHANGELOG.md`](CHANGELOG.md). The release's
  pull request moves the `Unreleased` entry under the new version and its date
  and changes release documents only. Merging it releases:
  `.github/workflows/release.yml` makes the annotated tag, with that entry as
  its message, and the GitHub Release ([`docs/releases.md`](docs/releases.md#releases)).
  Never arm auto-merge on it unless the user asks for that release. Pushing a
  tag or creating a release by hand stays a checkpoint: do it only when the user
  names the tag and its commit in the current turn.
- **Everything Friday needs lives in this repository, and Friday depends on
  no other repository, the personal layer included.** Consumers receive copies
  through `install.sh` and `friday-propagate`, and Friday tracks them only
  through their `.friday-lock.json`. Do not add a reference to, or a record of,
  any repository that is not a consumer, and nothing under `payload/` names a
  personal repository: a consumer must not learn which one a machine has.
- **A merged pull request can be missing its last commit.** GitHub can keep
  reporting a PR's old head for a while after a push has moved the branch, and
  a merge taken then uses the old head. Merge with the head you mean to merge,
  read from the **remote** branch:

  ```sh
  gh pr merge <n> --match-head-commit "$(git ls-remote origin refs/heads/<branch> | cut -f1)"
  ```

  It refuses when the PR's head differs from that SHA. A push after the merge
  still escapes, so afterwards run `git fetch origin` and then
  `git cherry origin/main <branch>`: it lists commits left behind. It cannot
  judge a squash merge, where every commit shows as left behind, and pull
  requests here have been squash-merged since #71 (the last merge commit is
  #66's).
- **Pull requests are tested on ubuntu.** One that changes `payload/` (Markdown
  aside), `bin/`, `install.sh` or `macos.yml` also starts
  `tests (macos-latest)`, which GitHub does not require: wait for it before
  arming auto-merge. If it ran and failed, tell the owner, who decides whether to
  merge without it. If no runner took it (the job ended `cancelled` with no
  steps, and `gh run view <run-id> -R ShenYo/Friday` says it "was not acquired by
  Runner"), re-run it once: `gh run rerun <run-id> --failed -R ShenYo/Friday`. If
  that run gets none either, or a run is still queued after an hour, stop waiting:
  cancel a queued run with `gh run cancel <run-id> -R ShenYo/Friday`, and judge
  whether the job is needed. It is optional when every suite the change can affect
  passed on a Mac at the same head; run the missing ones there. The skipped job
  then does not count as a failed check in
  [Draft-first pull requests](payload/.agents/docs/git-guideline/pull-requests.md#draft-first-pull-requests):
  finish the pull request, and say in its closing comment that the job was skipped
  and why. Where the suites cannot be run,
  tell the owner. Before proposing a tag, check that the `macOS` run on that
  commit passed; report a red one on `main` to the owner. For another change
  macOS may treat differently, one to `tests/` included, run
  `gh workflow run macos.yml -R ShenYo/Friday --ref <branch>`. A new suite in
  `tests/` also goes in the list in `ci.yml`.
- **Auto-merge follows the shipped rule.** Here, as in every consumer, an
  agent arms auto-merge only after a fresh-agent review ends with no must-fix
  or should-fix open, and only when
  [`check-auto-merge`](payload/.agents/bin/check-auto-merge) passes; the shipped
  guard enforces it. The rule and its conditions are in
  [`pull-requests.md`](payload/.agents/docs/git-guideline/pull-requests.md#arming-auto-merge).
  Friday opts out with a root `.agents/auto-merge` on its base branch (absent
  means `on`); `payload/.agents/auto-merge` is only the seed consumers receive,
  and stays `on`. The squash commit's message is the repository's default,
  set to the pull request's title and description, so a commit message on the
  branch does not reach `main`.
- **Adopting into a project that already has files** follows
  [`ADOPTING.md`](ADOPTING.md): `install.sh --managed-only` copies the managed
  core and leaves the project's seeds alone, listing them for a person to
  reconcile. It never merges, and it refuses on conflict.
