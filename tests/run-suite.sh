#!/usr/bin/env bash
# Behaviour tests for .github/run-suite.sh, which decides whether a suite runs
# in CI. Each case clones a scratch repository the way actions/checkout does: the
# merge commit of a pull request, one commit deep.
#
# SCRIPT_UNDER_TEST=<path> runs another copy of the script, so a mutated copy
# can be shown to fail this test.
set -uo pipefail
[ "$#" -le 1 ] || { echo "usage: $0 [retained-output-directory]" >&2; exit 2; }

source_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
script="${SCRIPT_UNDER_TEST:-$source_root/.github/run-suite.sh}"
reader=readme-parity
. "$source_root/tests/lib/sandbox.sh"
make_sandbox "${1:-${TMPDIR:-/tmp}}" run-suite-test
root=$sandbox
echo "sandboxes: $root"

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid

fails=0
total=0
check() {
  local name=$1
  shift
  total=$((total + 1))
  if "$@"; then echo "ok   $name"; else echo "FAIL $name"; cat "$root/out"; fails=$((fails + 1)); fi
}

src=$root/src
git init -q -b main "$src" || exit 1
mkdir -p "$src/.github" "$src/tests" "$src/docs/sub"
cp "$script" "$src/.github/run-suite.sh"
# What a suite prints: that it ran, its arguments, and which files it sees.
cat > "$src/tests/plain.sh" <<'SUITE'
echo "ran $*"
[ ! -e docs/sub/a.md ] || echo "sees docs"
[ ! -e README.md ] || echo "sees README"
[ ! -e AGENTS.md ] || echo "sees AGENTS"
exit "${SUITE_EXIT:-0}"
SUITE
cp "$src/tests/plain.sh" "$src/tests/$reader.sh"
for f in docs/sub/a.md docs/data.json README.md AGENTS.md code.sh; do echo one > "$src/$f"; done
git -C "$src" add . && git -C "$src" commit -q -m base || exit 1

# start <name>, change files under $src, finish <name>: a merged pull request,
# cloned to $root/<name>.
start() { git -C "$src" checkout -q -b "$1" main || exit 1; }
finish() {
  git -C "$src" add -A && git -C "$src" commit -q -m "$1" \
    && git -C "$src" checkout -q -b "merge-$1" main \
    && git -C "$src" merge -q --no-ff -m merge "$1" \
    && git clone -q --depth 1 -b "merge-$1" "file://$src" "$root/$1" || exit 1
}
run() { # <clone> <event> <suite> [argument...]
  local sha event=$2
  cd "$root/$1" || exit 1
  shift 2
  sha=$(git rev-parse HEAD)
  GITHUB_ACTIONS=true GITHUB_EVENT_NAME=$event GITHUB_SHA=$sha \
    bash .github/run-suite.sh "$@" > "$root/out" 2>&1
}
says()    { grep -q "$1" "$root/out"; }
silent()  { ! says "$1"; }
ran()     { (run "$@") && says '^ran' && silent '^sees docs' && silent '^sees README'; }
skipped() { (run "$@") && says '^skipped: ' && silent '^ran'; }
reads()   { (run "$@") && says '^ran' && says '^sees docs' && says '^sees README'; }
fails_()  { ! (SUITE_EXIT=3 run "$@") && says '^ran'; }
outside() { ! (cd "$root/$1" && env -u GITHUB_ACTIONS bash .github/run-suite.sh plain) > "$root/out" 2>&1; }

start docs; echo two > "$src/docs/sub/a.md"; echo two > "$src/README.md"; echo new > "$src/docs/b c.md"; finish docs
check "only documents: a suite that does not read them is skipped" skipped docs pull_request plain
check "only documents: a suite that reads them runs, and sees them" reads docs pull_request "$reader"
check "the same change on a push runs the suite" ran docs push plain

start code; echo two > "$src/code.sh"; echo two > "$src/docs/sub/a.md"; finish code
check "code and documents: a suite that reads them sees them" reads code pull_request "$reader"
check "code and documents: the suite runs, without the documents" ran code pull_request plain a b
check "it gets its arguments" says '^ran a b$'
check "a file that is not a document stays" says '^sees AGENTS'
start failing; echo two > "$src/code.sh"; finish failing
check "a failing suite fails the job" fails_ failing pull_request plain

start stuck; echo two > "$src/code.sh"; finish stuck
chmod a-w "$root/stuck/docs/sub"
stuck() { ! (run stuck pull_request plain) && silent '^ran'; }
check "when a document cannot be removed, the job fails and the suite does not run" stuck
chmod u+w "$root/stuck/docs/sub"

start moved; git -C "$src" mv code.sh docs/code.md; finish moved
check "code renamed to a document runs the suite" ran moved pull_request plain
start deleted; rm "$src/code.sh"; finish deleted
check "a deleted file of code runs the suite" ran deleted pull_request plain
start rules; echo two > "$src/AGENTS.md"; finish rules
check "AGENTS.md is not a document" ran rules pull_request plain
start data; echo two > "$src/docs/data.json"; finish data
check "a file under docs/ that is not Markdown runs the suite" ran data pull_request plain
start lost; echo two > "$src/docs/sub/a.md"; finish lost
git -C "$root/lost" remote set-url origin "file://$root/nowhere"
check "when the base cannot be read, the suite runs" ran lost pull_request plain

start outside; echo two > "$src/code.sh"; finish outside
check "outside GitHub Actions it refuses" outside outside
check "and deletes nothing" test -e "$root/outside/docs/sub/a.md"

echo
if [ "$fails" -gt 0 ]; then echo "$fails of $total failed"; exit 1; fi
echo "all $total passed"
