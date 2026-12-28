# Pull Requests: Draft First and Auto-merge

> **中文摘要**：agent 開的 PR 一律先開成 draft，review 與檢查完成或需要 owner 決定時才轉 ready；
> auto-merge 只在 fresh agent review 無未解 finding 且 `check-auto-merge` 通過時開啟。

Part of the [Collaborative Git Safety Boundary](safety-boundary.md), with the
same authority. Read it before you open, update or mark ready a pull request,
and before you arm or disarm auto-merge.

## Draft-first pull requests

A non-draft pull request tells the owner that review is done and CI passed, or
that their decision is needed.

1. **Open as a draft.** An agent opens every pull request as a draft
   (`gh pr create --draft`). Where the repository's plan does not support draft
   pull requests (such as a private repository on GitHub Free, where draft pull
   requests are limited to public repositories), open a normal pull request
   with `--label draft` (creating the label first if it does not exist:
   `gh label create draft -R <owner>/<repo> --color BFD4F2 --description "Agent PR not ready for review"`).
   Under that fallback, "mark ready" below runs
   `gh pr edit <n> -R <owner>/<repo> --remove-label draft`, and "stay in /
   return to draft" keeps the label or adds it back
   (`gh pr edit <n> -R <owner>/<repo> --add-label draft`) instead of running
   `gh pr ready --undo`.
2. **Review while it is a draft.** Fresh-agent review, replies, fixes, and
   automated review threads run while the pull request stays a draft.
3. **Before marking ready, lock the head.** Record the reviewed `head` SHA, wait
   for every check on it to finish, and re-read the PR's remote `head` before
   marking ready; if it moved, stay in draft and re-verify the new head. If
   `gh pr ready`, `gh pr ready --undo`, or the fallback label edit fails, read
   back `gh pr view <n> -R <owner>/<repo> --json isDraft,labels` and confirm the
   draft/label state before deciding what happened.

   `gh pr checks` does not list a required check that never ran, so all listed
   checks passing does not show the gap. Once they finish, and again just before
   marking ready, compare them with the required checks. Rulesets and classic
   branch protection each have their own call (URL-encode `<base>`):

   ```sh
   gh api "repos/<owner>/<repo>/rules/branches/<base>?per_page=100"
   gh api "repos/<owner>/<repo>/branches/<base>" --jq .protection.required_status_checks.contexts
   ```

   If one is missing and the workflow job that runs it is on the base branch but
   not on this head, merge the base branch in, push, then re-verify and lock the
   new head. If it is missing for another reason, or still missing after that
   merge, go on to step 4; one still missing after that step's wait counts as
   still skipped. Where a call fails, a 403 included, name the comparison under
   "Not verified"; that alone does not need the owner's decision.
4. **Mark ready, wait, then pick the end state.** Unless a check already failed
   on the locked `head` (go straight to the first branch), mark ready
   (`gh pr ready <n> -R <owner>/<repo>`) and wait for the checks and review bots
   that marking ready triggers (workflows on `ready_for_review`, bots that skip
   drafts) to finish. Then take the first branch that fits:
   - **A check failed** (on the draft or after marking ready; this wins over an
     owner decision): keep the pull request a draft, or return it to draft
     (`gh pr ready <n> --undo -R <owner>/<repo>`) if it is already ready, and
     tell the owner, who decides (fix, re-run, or record a known-flaky check in
     the repository's docs).
   - **Owner must decide something, or a required check is still skipped:** post
     the closing comment naming what needs a decision, any skipped required
     check under "Not verified", and the verified head SHA; do not arm
     auto-merge; tell the owner.
   - **Consensus and every required check passed** (a skipped required check
     never counts as a pass): re-list unresolved review threads and re-read
     `head`. If a post-ready bot raised a finding, a thread is unresolved, or
     `head` moved, do not post the closing comment or arm: return to draft to
     fix and re-review, or hand to the owner without arming. Otherwise post the
     closing comment with the verified head SHA, arm auto-merge only where
     [Arming auto-merge](#arming-auto-merge) allows it, and tell the owner.
5. **Disarm on interruption.** If auto-merge is armed and then a new finding
   appears, `head` moves, a check fails, or the review loop is abandoned,
   disarm it (`gh pr merge <n> --disable-auto -R <owner>/<repo>`).

## Arming auto-merge

An agent arms auto-merge on a pull request only when both hold:

- a fresh agent, one that did not write the change, has reviewed it and the
  review ended with no must-fix or should-fix finding open. The author's own
  checks and a green CI are not that review;
- `.agents/bin/check-auto-merge <n> -R <owner>/<repo>` exits 0.

The check is what makes the exception safe. Without a ruleset that requires the
owner's approval, an armed pull request merges as soon as CI is green. It exits
0 only when all of these hold, and otherwise prints the condition that failed:

- `.agents/auto-merge`, read from the base branch of the target repository
  through the contents API and not from the local checkout, is absent (404) or
  says `on` (`off` opts the repository out; anything else, or any other error,
  fails). A change takes effect only once it is merged;
- the repository is owned by a user, not an organization (`* @<owner>` is not a
  valid CODEOWNERS owner for an organization);
- the base branch has exactly one `pull_request` rule, requiring at least one
  approving review, code-owner review, dismissal of stale approvals on push and
  approval of the last push, and that rule's ruleset is `active` with
  `current_user_can_bypass` `never`;
- `.github/CODEOWNERS` on the base branch is, apart from comments, a single
  `* @<owner>` rule;
- the acting login's `role_name` on the repository is `write`, and neither
  `GH_TOKEN` nor `GITHUB_TOKEN` is set. That check sees the environment of the
  hook process; a variable exported only in a shell profile is not visible to it;
- the repository allows auto-merge, and the pull request is open.

Any error reading these, a 403 included, is a failure: a private repository on
a free GitHub plan cannot read rulesets, so there the answer is always no. The
shared runtime guard, which the Claude Code and Codex adapters both invoke,
refuses the plain spellings at the moment of use: it allows `gh pr merge`
with `--auto` only as the whole command `gh pr merge <n> --auto --squash -R
<owner>/<repo>`, and only when the check passes; any other form with `--auto`,
or a failing check, is blocked with the check's reason, whether `gh` is typed
bare, as `\gh`, quoted, or with a path. A `gh api` call that names
`enablePullRequestAutoMerge`, `mergePullRequest` or a `pulls/<n>/merge` path is
refused whatever its method: merging and arming go through the plain
`gh pr merge <n> --auto --squash -R owner/repo` form only. `--disable-auto`
stays allowed. This is a tripwire, not a lock: the spellings that still pass
are listed under [what neither layer enforces](enforcement.md#what-neither-layer-enforces).

When the check fails, or the repository opted out, the agent does not arm: it
leaves the merge to a person and says in the pull request which condition
failed. Merging itself stays a person's.
