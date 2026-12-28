---
name: git-create-pr
description: Create one verified GitHub pull request for the current branch.
disable-model-invocation: true
---

# Git Create PR

This skill is the procedure for opening a pull request correctly, not a
permission to open one. Opening a PR is at the agent's discretion — see the
default posture in `.agents/docs/git-guideline/safety-boundary.md` and
"Draft-first pull requests" in `.agents/docs/git-guideline/pull-requests.md`. The
description must cover exactly the commits on this branch and no other task's
context. Read both documents before acting. Do not merge,
approve, close, or reopen: those are human-review checkpoints. Enabling
auto-merge is one too, except as the "Arming auto-merge" section of
`pull-requests.md` allows: after a fresh-agent review, and only when
`.agents/bin/check-auto-merge` passes. Do not edit
reviewers or change labels as part of this skill (except the plan-fallback
`draft` label in "Draft-first pull requests").

## Inspect

1. Read `.agents/docs/git-guideline/safety-boundary.md`,
   `.agents/docs/git-guideline/pull-requests.md` and
   `.agents/docs/git-guideline/pr-evidence.md`. If
   `.github/pull_request_template.md` exists, read and follow it; otherwise
   use the minimal body described below.
2. Run `git branch --show-current`, `git status --short`, `git status -sb`,
   `git remote get-url origin`, and `gh repo view --json defaultBranchRef`.
3. Stop if there is no current branch or `origin`, if the current branch is
   the repository default branch, if it has no upstream, if local commits are
   not pushed, if the branch has no committed diff against the default branch,
   or if an open PR already uses this head branch. Tell the user the exact
   condition; use `$git-push` only when they ask to push.
4. Report uncommitted files as excluded from the PR. Do not stage, commit,
   stash, discard, or otherwise modify them.

## Draft and create

1. Draft the title and body solely from the committed branch diff. Use the PR
   template when present. Otherwise include a concise `## Summary`, an
   optional `## Visual evidence`, a `## Merge danger` section, and a
   `## Verification` section:
   - **Summary**: keep prose brief; for non-trivial changes, include one
     minimal visual that makes the change clear (a pseudocode or `diff`
     sketch, a call/component/file tree, or a Mermaid diagram). Skip visuals
     for trivial edits.
   - **Merge danger**: state **Door** (`two-way` or `one-way`, with a brief
     note when one-way or hard to revert) and **Blast radius** (short scope
     of impact, e.g. `docs-only`, `auth-flow`, `ci-hooks`).
   - **Verification**: prefer **Before / After** pairs for bug fixes or
     behavior changes (failing → passing test output, command output, or
     screenshots).
2. Mark a checklist item only when its evidence is available. Leave optional
   visual evidence blank when none is needed; do not write `N/A` or an
   explanation. Follow the visual-evidence SOP for any attachment and never
   commit files under `docs/temp/`.
3. Create the PR as a draft with `gh pr create --draft`, explicitly setting its
   base to the repository default branch and its head to the current branch.
   Pass the drafted body via a temporary file so real Markdown line breaks are
   kept. If the repository's plan does not support draft pull requests, follow
   the fallback and ready-transition rules in "Draft-first pull requests"
   (`.agents/docs/git-guideline/pull-requests.md#draft-first-pull-requests`).

## Verify

1. Run `gh pr view --json url,title,baseRefName,headRefName,state,isDraft,labels`.
2. Confirm that the returned URL, title, base, head, and open state match the
   intended PR and that `isDraft` is `true` (or that `labels` includes the
   plan-fallback `draft` label when drafts are unavailable). Report them, the
   uncommitted files excluded (if any), and the verification evidence.
