#!/usr/bin/env bash
# State tests for the `sync` job of the friday-behind.yml seed, and for
# friday-propagate --unattended, which it runs.
#
# The step's own `run:` block is taken from the workflow and run as the runner
# would, in a workspace holding a clone of a scratch kit (`friday/`) and of a
# scratch consumer (`consumer/`), each with a local bare origin. A shim `gh`
# records the calls and keeps the open pull requests. No network.
# WORKFLOW_UNDER_TEST=<path> and PROPAGATE_UNDER_TEST=<path> run other copies;
# the suite must fail for one that loses a guard.
set -uo pipefail
[ "$#" -le 1 ] || { echo "usage: $0 [retained-output-directory]" >&2; exit 2; }

source_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
base=${1:-${TMPDIR:-/tmp}}
mkdir -p "$base"
root=$(cd "$base" && mktemp -d "$PWD/friday-sync-workflow-test.XXXXXX")
echo "sandboxes: $root"
wf=${WORKFLOW_UNDER_TEST:-$source_root/payload/.github/workflows/friday-behind.yml}
unset FRIDAY_PRODUCER GH_TOKEN GH_DENY

fails=0; total=0; n=0
check() { # name, command that must succeed
  total=$((total + 1))
  if eval "$2"; then echo "ok   $1"; else
    echo "FAIL $1"; printf '%s\n' "${out:-}" | sed 's/^/     /' | tail -12; fails=$((fails + 1)); fi
}

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid

# The shim gh: the default branch, the open pull requests by head branch, and
# the refusal GitHub gives when Actions may not create pull requests.
shim="$root/shim"; mkdir -p "$shim"
cat > "$shim/gh" <<'SHIM'
#!/usr/bin/env bash
printf '%s\n' "$*" | sed -n 1p >> "$GH_STATE/calls"
head=""; body=""; state=""; prev=""
for a in "$@"; do
  case "$prev" in --head) head=$a ;; --body) body=$a ;; --state) state=$a ;; esac
  prev=$a
done
# `gh pr` asks about the repository it stands in, so it must be the consumer.
if [ "$1" = pr ]; then
  case "$(git remote get-url origin 2>/dev/null)" in
    */consumer.git) ;;
    *) echo "shim gh: pr outside the consumer: $PWD" >&2; exit 1 ;;
  esac
fi
case "$1 $2" in
  "api repos/o/r") echo "${GH_DEFAULT_BRANCH:-main}" ;;
  "pr list") [ "$state" = open ] || { echo "shim gh: pr list without --state open" >&2; exit 1; }
    if grep -qxF "$head" "$GH_STATE/open" 2>/dev/null; then echo "https://example.invalid/pull/1"; fi ;;
  "pr create")
    if [ -n "${GH_DENY:-}" ]; then
      echo "pull request create failed: GraphQL: GitHub Actions is not permitted to create or approve pull requests (createPullRequest)" >&2
      exit 1
    fi
    printf '%s\n' "$head" >> "$GH_STATE/open"; printf '%s' "$body" > "$GH_STATE/body"
    echo "https://example.invalid/pull/1" ;;
  *) echo "shim gh: unexpected: $*" >&2; exit 1 ;;
esac
SHIM
chmod +x "$shim/gh"

# --- the workflow, read statically ---
job() { awk -v j="  $1:" '$0 == j {p=1; next} p && /^  [^ #]/ {p=0} p' "$wf"; }
# The lines of every `run:` value, or of the step named <name> only.
runs() { # [name]
  awk -v want="${1:-}" '
    /^      - / { name = $0; sub(/^      - (name: )?/, "", name) }
    block && /^ *$/ { if (sel) print ""; next }
    block { match($0, /^ */); if (RLENGTH > ind) { if (sel) print substr($0, ind + 3); next } block = 0 }
    /^ *(- )?run:/ {
      match($0, /^ */); ind = RLENGTH; sel = (want == "" || name == want)
      v = $0; sub(/^ *(- )?run: */, "", v)
      if (v ~ /^[|>]/) block = 1; else if (sel) print v
    }' "$wf"
}
# The `with:` block of the sync job's checkout into <path>.
with_of() { # <path>
  job sync | awk -v want="path: $1" '
    /^      - / { if (found) exit; buf = ""; inw = 0; next }
    /^        with:$/ { inw = 1; next }
    inw && /^          [^ ]/ { sub(/^ +/, ""); buf = buf $0 "\n"; if ($0 == want) found = 1; next }
    { inw = 0 }
    END { if (found) printf "%s", buf }'
}
# The `env:` block of the sync job's step <name>.
env_of() { # <name>
  job sync | awk -v want="      - name: $1" '
    /^      - / { sel = ($0 == want); ine = 0; next }
    sel && /^        env:$/ { ine = 1; next }
    ine && /^          [^ ]/ { sub(/^ +/, ""); print; next }
    { ine = 0 }'
}
token='GH_TOKEN: ${{ github.token }}'
bot='github-actions[bot]'
mail='41898282+github-actions[bot]@users.noreply.github.com'
out=""
check "sync checks out the consumer: main, all history, keeps the token" \
  '[ "$(with_of consumer)" = "$(printf "ref: main\npath: consumer\nfetch-depth: 0")" ]'
check "sync checks out Friday: main, all history, no token" \
  '[ "$(with_of friday)" = "$(printf "repository: \${{ env.FRIDAY_REPO }}\nref: main\npath: friday\nfetch-depth: 0\npersist-credentials: false")" ]'
check "the branch step has the token" '[ "$(env_of "Require main as the default branch")" = "$token" ]'
check "the sync step has the token and a Git identity" \
  '[ "$(env_of "Open the sync pull request")" = "$(printf "%s\n" "$token" "GIT_AUTHOR_NAME: $bot" "GIT_AUTHOR_EMAIL: $mail" "GIT_COMMITTER_NAME: $bot" "GIT_COMMITTER_EMAIL: $mail")" ]'
check "off by default: sync runs only when FRIDAY_SYNC_PR is on" \
  '[ "$(job sync | grep -E "^    if:")" = "    if: vars.FRIDAY_SYNC_PR == '\''on'\''" ]'
check "sync runs after behind"      'job sync | grep -qx "    needs: behind"'
check "behind has no condition of its own" '! job behind | grep -qE "^    (if|needs|permissions):"'
check "run blocks are found"        '[ "$(runs | wc -l)" -gt 10 ]'
check "no \${{ }} inside a run block" '! runs | grep -qF "\${{"'
runs "Open the sync pull request" > "$root/step.sh"
runs "Require main as the default branch" > "$root/branch-step.sh"
check "the two sync steps are found" '[ -s "$root/step.sh" ] && [ -s "$root/branch-step.sh" ]'
check "the script is told which release" 'grep -qF -- "--unattended --tag \"\$tag\" ../consumer" "$root/step.sh"'

# --- the step, run ---
# A kit at release v1.0.0, a consumer in sync with it that holds every seed,
# and the runner's workspace.
setup() {
  n=$((n + 1)); d="$root/$n"; kit="$d/kit"; ws="$d/ws"; state="$d/gh"
  mkdir -p "$kit/bin" "$ws" "$state"; : > "$state/calls"
  cp "${PROPAGATE_UNDER_TEST:-$source_root/bin/friday-propagate}" "$kit/bin/friday-propagate"
  cp "$source_root/bin/friday-lock" "$source_root/bin/managed-core.txt" "$kit/bin/"
  cp -R "$source_root/payload" "$kit/payload"
  git init -q -b main "$kit" && git -C "$kit" add -A && git -C "$kit" commit -q -m "payload v1"
  git init -q --bare -b main "$kit.git"
  git -C "$kit" remote add origin "$kit.git"
  git -C "$kit" tag -a v1.0.0 -m "release v1.0.0"
  git -C "$kit" push -q origin main refs/tags/v1.0.0
  git init -q --bare -b main "$d/consumer.git"
  git init -q -b main "$d/seed-consumer"
  cp -R "$kit/payload/." "$d/seed-consumer/"
  bash "$kit/bin/friday-lock" write "$d/seed-consumer" >/dev/null
  git -C "$d/seed-consumer" add -A -f && git -C "$d/seed-consumer" commit -q -m "chore: adopt v1"
  git -C "$d/seed-consumer" push -q "$d/consumer.git" main
}
# Friday releases a change to <file> as v1.1.0.
release_change() {
  printf '\n# a change\n' >> "$kit/payload/$1"
  git -C "$kit" commit -qam "payload v2" && git -C "$kit" tag -a v1.1.0 -m "release v1.1.0" \
    && git -C "$kit" push -q origin main refs/tags/v1.1.0
}
managed=.agents/docs/agent-rules.md
branch=chore/sync-managed-core-v1.1.0
# A new run on a new runner: fresh checkouts of both origins.
workspace() {
  n=$((n + 1)); ws="$d/ws$n"; mkdir -p "$ws"
  git clone -q "$kit.git" "$ws/friday" && git clone -q "$d/consumer.git" "$ws/consumer"
}
run() { # sets rc and out
  workspace
  out=$(cd "$ws" && PATH="$shim:$PATH" GH_STATE="$state" GH_TOKEN=x GITHUB_REPOSITORY=o/r \
        bash -e "$root/step.sh" 2>&1)
  rc=$?
}
heads() { git -C "$d/consumer.git" for-each-ref --format='%(refname:strip=2)' refs/heads | tr '\n' ' '; }
creates() { grep -c '^pr create' "$state/calls"; }

setup; release_change "$managed"; run
check "behind: green"                   '[ "$rc" -eq 0 ]'
check "behind: one pull request"        '[ "$(creates)" -eq 1 ]'
check "behind: the sync branch is pushed, main is not moved" \
  '[ "$(heads)" = "$branch main " ] && ! git -C "$d/consumer.git" show "main:$managed" | grep -q "a change"'
check "behind: the branch carries the change" 'git -C "$d/consumer.git" show "$branch:$managed" | grep -q "a change"'
check "behind: the body says the checks wait for approval" 'grep -qF "\"Approve workflows to run\"" "$state/body"'
check "behind: the consumer's tree stays clean" '[ -z "$(git -C "$ws/consumer" status --porcelain)" ]'
tip=$(git -C "$d/consumer.git" rev-parse "$branch")
run
check "second run: green"               '[ "$rc" -eq 0 ]'
check "second run: says it is open"     'printf "%s" "$out" | grep -q "already open: https://example.invalid/pull/1"'
check "second run: no second pull request, branch untouched" \
  '[ "$(creates)" -eq 1 ] && [ "$(git -C "$d/consumer.git" rev-parse "$branch")" = "$tip" ]'
# A person closed the pull request and kept the branch.
mv "$state/open" "$state/closed"
run
check "closed pull request, branch kept: the run fails, none is opened" \
  '[ "$rc" -ne 0 ] && printf "%s" "$out" | grep -q "already exists" && [ "$(creates)" -eq 1 ]'
# The same state on a person's machine is refused, as before.
workspace
out=$(PATH="$shim:$PATH" GH_STATE="$state" bash "$ws/friday/bin/friday-propagate" "$ws/consumer" 2>&1); rc=$?
check "without --unattended: the existing branch is still refused" \
  '[ "$rc" -eq 1 ] && printf "%s" "$out" | grep -q "REFUSED — branch .$branch. already exists"'

setup; run
check "in sync: green, nothing pushed, no pull request" \
  '[ "$rc" -eq 0 ] && [ "$(heads)" = "main " ] && [ "$(creates)" -eq 0 ]'

setup; release_change .github/workflows/secret-scan.yml; run
check "workflow file changed: green"    '[ "$rc" -eq 0 ]'
check "workflow file changed: nothing pushed, no pull request" '[ "$(heads)" = "main " ] && [ "$(creates)" -eq 0 ]'
check "workflow file changed: the log names it" \
  'printf "%s" "$out" | grep -q "workflow file, which GITHUB_TOKEN cannot push: .github/workflows/secret-scan.yml"'
check "workflow file changed: no warning, the notice issue reports it" '! printf "%s" "$out" | grep -q "^::warning::"'
workspace
out=$(PATH="$shim:$PATH" GH_STATE="$state" bash "$ws/friday/bin/friday-propagate" "$ws/consumer" 2>&1); rc=$?
check "without --unattended: a workflow file is carried, no approval line" \
  '[ "$rc" -eq 0 ] && [ "$(creates)" -eq 1 ] && ! grep -q "Approve workflows" "$state/body"'

# A workflow seed the consumer lacks would be written by the sync as well.
setup
git -C "$d/seed-consumer" rm -q .github/workflows/friday-behind.yml
# The lock must not list it as offered before, or it is not offered now.
jq 'del(.seeds_offered)' "$d/seed-consumer/.friday-lock.json" > "$d/lock" && cp "$d/lock" "$d/seed-consumer/.friday-lock.json"
git -C "$d/seed-consumer" commit -qam "drop the seed" && git -C "$d/seed-consumer" push -q "$d/consumer.git" main
run
check "workflow seed offered: green, nothing pushed" '[ "$rc" -eq 0 ] && [ "$(heads)" = "main " ] && [ "$(creates)" -eq 0 ]'
check "workflow seed offered: the log names it" \
  'printf "%s" "$out" | grep -q "GITHUB_TOKEN cannot push: .github/workflows/friday-behind.yml"'
check "workflow seed only: a warning names it" \
  'printf "%s\n" "$out" | grep -q "^::warning::.*\.github/workflows/friday-behind\.yml"'

setup; release_change "$managed"; GH_DENY=1 run; unset GH_DENY
check "creation refused: the run fails" '[ "$rc" -ne 0 ]'
check "creation refused: names the setting" \
  'printf "%s" "$out" | grep -q "Settings, Actions, General" && printf "%s" "$out" | grep -qF "Allow GitHub Actions to create and approve pull requests"'
check "creation refused: says the branch is left" 'printf "%s" "$out" | grep -qF "Branch '\''$branch'\'' is left on origin"'
run
check "after a refused creation: the next run fails on the leftover branch" \
  '[ "$rc" -ne 0 ] && printf "%s" "$out" | grep -q "already exists"'

setup; release_change "$managed"
printf '#!/bin/sh\necho "rejected by a branch rule" >&2\nexit 1\n' > "$d/consumer.git/hooks/pre-receive"
chmod +x "$d/consumer.git/hooks/pre-receive"
run
check "push rejected: the run fails and says why" \
  '[ "$rc" -ne 0 ] && [ "$(creates)" -eq 0 ] && printf "%s" "$out" | grep -q "rejected by a branch rule"'
workspace
out=$(PATH="$shim:$PATH" GH_STATE="$state" bash "$ws/friday/bin/friday-propagate" "$ws/consumer" 2>&1); rc=$?
check "without --unattended: a rejected push stays one line" \
  '[ "$rc" -eq 1 ] && printf "%s" "$out" | grep -q "push failed" && ! printf "%s" "$out" | grep -q "rejected by a branch rule"'

# The script that runs is the release's, not what main holds now.
setup; release_change "$managed"
printf '#!/usr/bin/env bash\necho MAIN-SCRIPT; exit 9\n' > "$kit/bin/friday-propagate"
git -C "$kit" commit -qam "main moves on" && git -C "$kit" push -q origin main
run
check "the release's script runs, not main's" '[ "$rc" -eq 0 ] && [ "$(creates)" -eq 1 ]'

setup
branch_run() { out=$(PATH="$shim:$PATH" GH_STATE="$state" GH_DEFAULT_BRANCH=$1 GITHUB_REPOSITORY=o/r bash -e "$root/branch-step.sh" 2>&1); rc=$?; }
branch_run main
check "default branch main: goes on"    '[ "$rc" -eq 0 ]'
branch_run trunk
check "default branch not main: fails and says so" '[ "$rc" -ne 0 ] && printf "%s" "$out" | grep -q "default branch is main"'

echo
if [ "$fails" -eq 0 ]; then echo "all $total passed"; else echo "$fails of $total FAILED"; exit 1; fi
