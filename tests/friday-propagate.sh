#!/usr/bin/env bash
# End-to-end tests for bin/friday-propagate, against #29's acceptance list.
#
# A scratch kit (bin/ + payload/ in a Git repository of its own, on main) and
# scratch consumers, each with a local bare origin, run the real script. A
# shim `gh` on PATH records each pull request instead of opening one, and can
# run a command the first time it is called -- which is how a Friday commit
# "made while the run is going" is simulated between two consumers.
# Sandboxes are left in place under the printed directory.
set -uo pipefail
[ "$#" -le 1 ] || { echo "usage: $0 [retained-output-directory]" >&2; exit 2; }

source_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
. "$source_root/tests/lib/sandbox.sh"
make_sandbox "${1:-${TMPDIR:-/tmp}}" friday-propagate-test
root=$sandbox
echo "sandboxes: $root"

fails=0
total=0
ok()   { total=$((total + 1)); echo "ok   $1"; }
fail() { total=$((total + 1)); echo "FAIL $1"; fails=$((fails + 1)); }
check() { local name=$1; shift; if "$@"; then ok "$name"; else fail "$name"; fi; }
gq() { git -c user.name=t -c user.email=t@example.invalid "$@"; }

# Hermetic: no global or system Git config, and a fixed identity, so the
# suite behaves the same on a CI runner with no user.name as on a laptop.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid

# The shim gh: logs the PR it was asked to open, prints a URL, and runs
# $GH_SHIM_ONCE the first time only.
shim="$root/shim"
mkdir -p "$shim"
cat > "$shim/gh" <<'EOF'
#!/usr/bin/env bash
log=${GH_SHIM_LOG:?}
n=$(( $(ls "$log" 2>/dev/null | wc -l) + 1 ))
mkdir -p "$log"
printf '%s\n' "$@" > "$log/$n.args"
if [ "$n" = 1 ] && [ -n "${GH_SHIM_ONCE:-}" ]; then bash -c "$GH_SHIM_ONCE" >/dev/null 2>&1; fi
if [ -n "${GH_SHIM_FAIL:-}" ]; then echo "gh: the stand-in refused" >&2; exit 1; fi
echo "https://example.invalid/pull/$n"
# Like gh 2.108: a hint on standard error beside an answer that succeeded.
[ -z "${GH_SHIM_HINT:-}" ] || printf 'hint: to wait for this, use:\n    gh event listen\n' >&2
EOF
chmod +x "$shim/gh"

n=0
new_case() {
  n=$((n + 1)); case_dir="$root/$n"; kit="$case_dir/kit"
  mkdir -p "$kit/bin"
  cp "${PROPAGATE_UNDER_TEST:-$source_root/bin/friday-propagate}" "$kit/bin/friday-propagate"
  cp "$source_root/bin/friday-lock" "$source_root/bin/managed-core.txt" "$kit/bin/"
  cp -R "$source_root/payload" "$kit/payload"
  git init -q -b main "$kit" && gq -C "$kit" add -A && gq -C "$kit" commit -q -m "payload v1"
  # A bare origin for the kit, with main and its first release on it: a run
  # refuses a release that origin does not hold.
  git init -q --bare -b main "$kit.git"
  gq -C "$kit" remote add origin "$kit.git"
  gq -C "$kit" tag -a v1.0.0 -m "release v1.0.0"
  gq -C "$kit" push -q origin main refs/tags/v1.0.0
  export GH_SHIM_LOG="$case_dir/gh"
  unset GH_SHIM_ONCE GH_SHIM_HINT GH_SHIM_FAIL
}
# A consumer at the kit's current payload, committed, with a bare origin.
new_consumer() {
  local c="$case_dir/$1"
  git init -q --bare -b main "$c.git"
  git init -q -b main "$c"
  while IFS= read -r rel; do
    case "$rel" in ''|'#'*|'!'*) continue ;; esac
    mkdir -p "$c/$(dirname "$rel")"; cp -p "$kit/payload/$rel" "$c/$rel"
  done < "$kit/bin/managed-core.txt"
  bash "$kit/bin/friday-lock" write "$c" >/dev/null
  gq -C "$c" add -A && gq -C "$c" commit -q -m "chore: adopt v1"
  gq -C "$c" remote add origin "$c.git" && gq -C "$c" push -q origin main
}
# Cut a release on the kit's current commit, and publish it to the kit's origin.
release() { gq -C "$kit" tag -a "$1" -m "release $1" && gq -C "$kit" push -q origin "refs/tags/$1"; }
m1() { grep -v -e '^#' -e '^!' -e '^[[:space:]]*$' "$kit/bin/managed-core.txt" | sed -n "${1}p"; }
bump() { printf '\n# %s\n' "$2" >> "$kit/payload/$1"; gq -C "$kit" commit -qam "payload: $2"; }
run() { PATH="$shim:$PATH" bash "$kit/bin/friday-propagate" "$@" > "$case_dir/run.log" 2>&1; }
on_branch() { git -C "$1" show "$2:$3"; }
lock_commit() { git -C "$1" show "$2:.friday-lock.json" | jq -r .friday.commit; }

# 1. An uncommitted edit under payload/ does not reach a consumer.
new_case; new_consumer c1
a=$(m1 1); b=$(m1 3)
bump "$a" v2; release v1.1.0; v2=$(git -C "$kit" rev-parse HEAD)
printf '\n# UNCOMMITTED\n' >> "$kit/payload/$a"
printf '\n# UNCOMMITTED\n' >> "$kit/payload/$b"
run "$case_dir/c1"
br="chore/sync-managed-core-v1.1.0"
check "uncommitted: the sync branch exists" git -C "$case_dir/c1" rev-parse -q --verify --quiet "$br"
check "uncommitted: the moved file carries the committed content" \
  bash -c "! git -C '$case_dir/c1' show '$br:$a' | grep -q UNCOMMITTED && git -C '$case_dir/c1' show '$br:$a' | grep -q 'v2'"
check "uncommitted: a file changed only in the working tree is not carried" \
  bash -c "! git -C '$case_dir/c1' show '$br:$b' | grep -q UNCOMMITTED"

# 2. A Friday commit made mid-run changes neither what a later consumer
#    receives nor what its lock records, and branch, lock and PR body agree.
new_case; new_consumer c1; new_consumer c2
a=$(m1 1)
bump "$a" v2; release v1.1.0; v2=$(git -C "$kit" rev-parse HEAD)
export GH_SHIM_ONCE="printf '\n# v3\n' >> '$kit/payload/$a' && git -C '$kit' -c user.name=t -c user.email=t@example.invalid commit -qam 'payload: v3'"
run "$case_dir/c1" "$case_dir/c2"
unset GH_SHIM_ONCE
br="chore/sync-managed-core-v1.1.0"
check "mid-run: the kit really did move during the run" bash -c "[ \"\$(git -C '$kit' rev-parse HEAD)\" != '$v2' ]"
check "mid-run: the second consumer gets the pinned content" \
  bash -c "git -C '$case_dir/c2' show '$br:$a' | grep -q v2 && ! git -C '$case_dir/c2' show '$br:$a' | grep -q v3"
check "mid-run: the second consumer's lock records the pinned commit" \
  bash -c "[ \"\$(git -C '$case_dir/c2' show '$br:.friday-lock.json' | jq -r .friday.commit)\" = '$v2' ]"
check "names agree: the first consumer's lock records the branch's commit" \
  bash -c "[ \"\$(git -C '$case_dir/c1' show '$br:.friday-lock.json' | jq -r .friday.commit)\" = '$v2' ]"
check "names agree: each PR body names the same commit" \
  bash -c "grep -q '$v2' '$GH_SHIM_LOG/1.args' && grep -q '$v2' '$GH_SHIM_LOG/2.args'"
check "after the run: both consumers are back on main" \
  bash -c "[ \"\$(git -C '$case_dir/c1' branch --show-current)\" = main ] && [ \"\$(git -C '$case_dir/c2' branch --show-current)\" = main ]"

# 3. A consumer file edited after the clean check is refused, not overwritten.
#    The edit lands the moment the sync branch is checked out, through the
#    consumer's own post-checkout hook.
new_case; new_consumer c1
a=$(m1 1)
bump "$a" v2; release v1.1.0
cat > "$case_dir/c1/.git/hooks/post-checkout" <<EOF
#!/bin/sh
case "\$(git symbolic-ref --short -q HEAD)" in chore/sync-managed-core-*)
  [ -e "$case_dir/edited" ] || { printf '\n# CONCURRENT EDIT\n' >> "$a"; touch "$case_dir/edited"; } ;;
esac
EOF
chmod +x "$case_dir/c1/.git/hooks/post-checkout"
run "$case_dir/c1"
check "concurrent edit: the run refuses the consumer" grep -q 'REFUSED' "$case_dir/run.log"
check "concurrent edit: the edit is still there" grep -q 'CONCURRENT EDIT' "$case_dir/c1/$a"
check "concurrent edit: no pull request was opened" bash -c "[ ! -e '$GH_SHIM_LOG/1.args' ]"

# 4. The run refuses a Friday checkout that is not on main.
new_case; new_consumer c1
bump "$(m1 1)" v2
git -C "$kit" switch -q -c feature
run "$case_dir/c1"; rc=$?
check "not on main: refused" bash -c "[ $rc != 0 ] && grep -q \"run from Friday's main\" '$case_dir/run.log'"

if command -v sha256sum >/dev/null; then sha() { sha256sum | cut -d' ' -f1; }; else sha() { shasum -a 256 | cut -d' ' -f1; }; fi

# 5. Detection reads the pinned tree too: a change only in Friday's working
#    tree is not a reason to call a consumer behind.
new_case; new_consumer c1
printf '\n# UNCOMMITTED\n' >> "$kit/payload/$(m1 1)"
run --dry-run "$case_dir/c1"
check "detection: an uncommitted Friday edit reads in sync" grep -q 'in sync — nothing to carry' "$case_dir/run.log"

# 6. A hook is carried with its executable mode.
new_case; new_consumer c1
bump .agents/githooks/pre-push v2; release v1.1.0
run "$case_dir/c1"
check "mode: a carried hook is 100755 on the sync branch" \
  bash -c "[ \"\$(git -C '$case_dir/c1' ls-tree 'chore/sync-managed-core-v1.1.0' -- .agents/githooks/pre-push | cut -d' ' -f1)\" = 100755 ]"

# 7. HEAD moved back to main after the branch was made -- by another run, or
#    here a post-checkout hook -- stops the run before anything is written.
new_case; new_consumer c1
bump "$(m1 1)" v2; release v1.1.0
cat > "$case_dir/c1/.git/hooks/post-checkout" <<EOF
#!/bin/sh
case "\$(git symbolic-ref --short -q HEAD)" in chore/sync-managed-core-*)
  [ -e "$case_dir/moved" ] || { touch "$case_dir/moved"; git checkout -q main; } ;;
esac
EOF
chmod +x "$case_dir/c1/.git/hooks/post-checkout"
main_before=$(git -C "$case_dir/c1" rev-parse main)
run "$case_dir/c1"
check "HEAD moved: refused" grep -q "REFUSED — HEAD is 'main'" "$case_dir/run.log"
check "HEAD moved: main gained no commit" bash -c "[ \"\$(git -C '$case_dir/c1' rev-parse main)\" = '$main_before' ]"
check "HEAD moved: nothing was written to main's tree" bash -c "[ -z \"\$(git -C '$case_dir/c1' status --porcelain)\" ]"

# 8. An edit to a managed file that is not being carried, landing after the
#    checks (here from post-index-change, fired by propagate's own `git add`),
#    is not written into the lock: the lock records what the commit holds.
new_case; new_consumer c1
a=$(m1 1); other=$(m1 3)
bump "$a" v2; release v1.1.0
# The hook fires on every index write, the first at `checkout -b`. It edits
# only once propagate has staged the carried file -- past every check, before
# the lock is written.
cat > "$case_dir/c1/.git/hooks/post-index-change" <<EOF
#!/bin/sh
[ -e "$case_dir/edited" ] && exit 0
git diff --cached --quiet -- "$a" && exit 0
touch "$case_dir/edited"; printf '\n# UNSTAGED EDIT\n' >> "$other"
EOF
chmod +x "$case_dir/c1/.git/hooks/post-index-change"
run "$case_dir/c1"
br="chore/sync-managed-core-v1.1.0"
check "unstaged edit: the sync branch was opened" git -C "$case_dir/c1" rev-parse -q --verify --quiet "$br"
check "unstaged edit: the edit really happened" grep -q 'UNSTAGED EDIT' "$case_dir/c1/$other"
lock_hash=$(git -C "$case_dir/c1" show "$br:.friday-lock.json" | jq -r --arg k "$other" '.managed_core[$k]')
committed_hash=$(git -C "$case_dir/c1" show "$br:$other" | sha)
check "unstaged edit: the lock records the committed content, not the edit" test "$lock_hash" = "$committed_hash"

# 9. main on the remote gained a commit that edits a managed file. The first
#    check saw the local main; the run pulls, and must notice the drift rather
#    than carry its change on top and launder the edit into the lock.
new_case; new_consumer c1
bump "$(m1 1)" v2; release v1.1.0
git clone -q "$case_dir/c1.git" "$case_dir/elsewhere"
printf '\n# EDITED ON THE REMOTE\n' >> "$case_dir/elsewhere/$(m1 3)"
gq -C "$case_dir/elsewhere" commit -qam "docs: edit a managed file" && gq -C "$case_dir/elsewhere" push -q origin main
run "$case_dir/c1"
check "remote drift: refused after the pull" grep -q "after pulling main the consumer reads 'drifted'" "$case_dir/run.log"
check "remote drift: no pull request was opened" bash -c "[ ! -e '$GH_SHIM_LOG/1.args' ]"
check "remote drift: the consumer is back on main" bash -c "[ \"\$(git -C '$case_dir/c1' branch --show-current)\" = main ]"

# 10. A file that joined the managed core: refused when the consumer has its
#     own version of it, and carried as a lock-only change when it matches.
reclassify() { sed -i.orig 's|^!\.agents/AGENTS\.md$|.agents/AGENTS.md|' "$kit/bin/managed-core.txt"; gq -C "$kit" commit -qam "payload: make .agents/AGENTS.md managed"; release v1.1.0; }
new_case; new_consumer c1
cp "$kit/payload/.agents/AGENTS.md" "$case_dir/c1/.agents/AGENTS.md"
printf '# Our own routing table\n' > "$case_dir/c1/.agents/AGENTS.md"
gq -C "$case_dir/c1" commit -qam "docs: our own routing" && gq -C "$case_dir/c1" push -q origin main
reclassify
run "$case_dir/c1"
check "joined, own version: refused" grep -q 'REFUSED — joined the managed core, and this repository has its own version: .agents/AGENTS.md' "$case_dir/run.log"
check "joined, own version: kept" grep -q 'Our own routing table' "$case_dir/c1/.agents/AGENTS.md"
new_case; new_consumer c1
cp "$kit/payload/.agents/AGENTS.md" "$case_dir/c1/.agents/AGENTS.md"
gq -C "$case_dir/c1" add -A && gq -C "$case_dir/c1" commit -qm "docs: take the seed as is" && gq -C "$case_dir/c1" push -q origin main
reclassify
run "$case_dir/c1"
check "joined, matching: a lock-only sync is opened" bash -c "[ -e '$GH_SHIM_LOG/1.args' ]"
check "joined, matching: the lock now records it" \
  bash -c "git -C '$case_dir/c1' show 'chore/sync-managed-core-v1.1.0:.friday-lock.json' | jq -e '.managed_core | has(\".agents/AGENTS.md\")' >/dev/null"

# 10b. A file that joins the core in a directory the consumer lacks is carried,
#      and git is not asked about a path under a directory that is not there.
new_case; new_consumer c1
mkdir -p "$kit/payload/.agents/newbin"; printf '#!/usr/bin/env bash\n' > "$kit/payload/.agents/newbin/extra.sh"
printf '.agents/newbin/extra.sh\n' >> "$kit/bin/managed-core.txt"
gq -C "$kit" add -A && gq -C "$kit" commit -qm "payload: add .agents/newbin/extra.sh"; release v1.1.0
run "$case_dir/c1"; rc=$?
check "new nested directory: the run succeeds and opens the sync" bash -c "[ $rc = 0 ] && [ -e '$GH_SHIM_LOG/1.args' ]"
check "new nested directory: the file is carried" \
  bash -c "git -C '$case_dir/c1' show 'chore/sync-managed-core-v1.1.0:.agents/newbin/extra.sh' >/dev/null"
check "new nested directory: no 'could not open directory' warning" bash -c "! grep -q 'could not open directory' '$case_dir/run.log'"

# 11. friday-lock itself comes from the pin: a commit that changes it mid-run
#     does not change what a later consumer's lock records.
new_case; new_consumer c1; new_consumer c2
bump "$(m1 1)" v2; release v1.1.0; v2=$(git -C "$kit" rev-parse HEAD)
export GH_SHIM_ONCE="sed -i.orig 's/^friday_commit() {\$/friday_commit() { echo 0000000000000000000000000000000000000000; return; /' '$kit/bin/friday-lock' && git -C '$kit' -c user.name=t -c user.email=t@example.invalid commit -qam 'tooling: change friday-lock'"
run "$case_dir/c1" "$case_dir/c2"
unset GH_SHIM_ONCE
check "pinned lock: the kit's friday-lock really changed mid-run" grep -q '0000000000000000000000000000000000000000' "$kit/bin/friday-lock"
check "pinned lock: the second consumer's lock still records the pin" \
  bash -c "[ \"\$(git -C '$case_dir/c2' show 'chore/sync-managed-core-v1.1.0:.friday-lock.json' | jq -r .friday.commit)\" = '$v2' ]"

# --- releases ----------------------------------------------------------------

# 12. The default pins the newest tag by version, not by name or by main's HEAD.
new_case; new_consumer c1
a=$(m1 1); b=$(m1 3)
bump "$a" v2; release v1.9.0
bump "$b" v3; release v1.10.0; v3=$(git -C "$kit" rev-parse HEAD)
run "$case_dir/c1"
check "default tag: the branch carries the newest release by version" \
  git -C "$case_dir/c1" rev-parse -q --verify --quiet chore/sync-managed-core-v1.10.0
check "default tag: the consumer's lock records that release" \
  bash -c "[ \"\$(git -C '$case_dir/c1' show chore/sync-managed-core-v1.10.0:.friday-lock.json | jq -r .friday.tag)\" = v1.10.0 ]"
check "default tag: the lock keeps the commit as the record" \
  test "$(lock_commit "$case_dir/c1" chore/sync-managed-core-v1.10.0)" = "$v3"
check "default tag: the pull request title names the release" \
  grep -qxF 'chore(agents): sync the managed core to Friday v1.10.0' "$GH_SHIM_LOG/1.args"
check "default tag: the commit subject names the release" \
  bash -c "[ \"\$(git -C '$case_dir/c1' log -1 --format=%s chore/sync-managed-core-v1.10.0)\" = 'chore(agents): sync the managed core to Friday v1.10.0' ]"

# 13. --tag pins the one named, and what main holds past it is left behind.
new_case; new_consumer c1
a=$(m1 1); b=$(m1 3)
bump "$a" v2; release v1.1.0
bump "$b" v3; release v1.2.0
run --tag v1.1.0 "$case_dir/c1"
br=chore/sync-managed-core-v1.1.0
check "--tag: the named release is carried, the newer one is not" \
  bash -c "git -C '$case_dir/c1' rev-parse -q --verify --quiet '$br' >/dev/null && ! git -C '$case_dir/c1' rev-parse -q --verify --quiet chore/sync-managed-core-v1.2.0 >/dev/null"
check "--tag: the content is the named release's" \
  bash -c "git -C '$case_dir/c1' show '$br:$a' | grep -q v2 && ! git -C '$case_dir/c1' show '$br:$b' | grep -q v3"
check "--tag: the lock records the named release" \
  bash -c "[ \"\$(git -C '$case_dir/c1' show '$br:.friday-lock.json' | jq -r .friday.tag)\" = v1.1.0 ]"

# 14. Nothing is carried without a release, or from one that is not there.
new_case; new_consumer c1
bump "$(m1 1)" v2
gq -C "$kit" tag -d v1.0.0 >/dev/null; git -C "$kit.git" tag -d v1.0.0 >/dev/null
run "$case_dir/c1"; rc=$?
check "no tag: refused" bash -c "[ $rc != 0 ] && grep -q 'no release tag' '$case_dir/run.log'"
check "no tag: nothing written to the consumer" \
  bash -c "[ -z \"\$(git -C '$case_dir/c1' branch --list 'chore/*')\" ] && [ -z \"\$(git -C '$case_dir/c1' status --porcelain)\" ] && [ ! -e '$GH_SHIM_LOG/1.args' ]"

new_case; new_consumer c1
bump "$(m1 1)" v2; release v1.1.0
run --tag v9.9.9 "$case_dir/c1"; rc=$?
check "missing --tag: refused" bash -c "[ $rc != 0 ] && grep -q 'no such release tag: v9.9.9' '$case_dir/run.log'"
check "missing --tag: nothing written to the consumer" \
  bash -c "[ -z \"\$(git -C '$case_dir/c1' branch --list 'chore/*')\" ] && [ ! -e '$GH_SHIM_LOG/1.args' ]"

# 15. A tag on a commit main does not contain is refused.
new_case; new_consumer c1
git -C "$kit" switch -q -c elsewhere
bump "$(m1 1)" v2; release v2.0.0
git -C "$kit" switch -q main
run --tag v2.0.0 "$case_dir/c1"; rc=$?
check "tag off main: refused, and nothing written to the consumer" \
  bash -c "[ $rc != 0 ] && grep -q 'is not on Friday.s main' '$case_dir/run.log' && [ -z \"\$(git -C '$case_dir/c1' branch --list 'chore/*')\" ] && [ ! -e '$GH_SHIM_LOG/1.args' ]"

# 16. A payload change on main with no tag is not carried, and the run says so.
new_case; new_consumer c1
a=$(m1 1); b=$(m1 3)
bump "$a" v2; release v1.1.0
bump "$b" UNRELEASED
run "$case_dir/c1"
br=chore/sync-managed-core-v1.1.0
check "unreleased: the note says main is ahead of the release" \
  grep -q 'main has payload changes not yet released; only v1.1.0 is carried' "$case_dir/run.log"
check "unreleased: the released change is carried and the unreleased one is not" \
  bash -c "git -C '$case_dir/c1' show '$br:$a' | grep -q v2 && ! git -C '$case_dir/c1' show '$br:$b' | grep -q UNRELEASED"
new_case; new_consumer c1
bump "$(m1 1)" v2; release v1.1.0
run "$case_dir/c1"
check "released: carried with no note when main holds nothing past the release" \
  bash -c "git -C '$case_dir/c1' rev-parse -q --verify --quiet chore/sync-managed-core-v1.1.0 >/dev/null && ! grep -q 'not yet released' '$case_dir/run.log'"

# 17. The pull request lists the payload commits between the old release and
#     the new one -- and only those.
new_case; new_consumer c1
a=$(m1 1)
bump "$a" first; release v1.1.0; first=$(git -C "$kit" log -1 --format=%h)
printf 'notes\n' > "$kit/NOTES"; gq -C "$kit" add NOTES; gq -C "$kit" commit -qm "docs: not a payload commit"
bump "$a" second; release v1.2.0; second=$(git -C "$kit" log -1 --format=%h)
run "$case_dir/c1"
body="$GH_SHIM_LOG/1.args"
check "pr body: lists the first payload commit since the old release" grep -qxF -- "- $first payload: first" "$body"
check "pr body: lists the second, and leaves out a commit that moved no payload" \
  bash -c "grep -qxF -- '- $second payload: second' '$body' && ! grep -q 'not a payload commit' '$body'"
check "pr body: names the release it was listed from" grep -q 'since `v1.0.0`' "$body"

# ... from the consumer's commit when its lock has no tag, and says so when
# neither can be found.
new_case; new_consumer c1
jq 'del(.friday.tag)' "$case_dir/c1/.friday-lock.json" > "$case_dir/lock" && cp "$case_dir/lock" "$case_dir/c1/.friday-lock.json"
gq -C "$case_dir/c1" commit -qam "chore: an old-style lock" && gq -C "$case_dir/c1" push -q origin main
bump "$(m1 1)" only; release v1.1.0; only=$(git -C "$kit" log -1 --format=%h)
run "$case_dir/c1"
check "pr body: a lock with no tag lists from its commit" grep -qxF -- "- $only payload: only" "$GH_SHIM_LOG/1.args"

new_case; new_consumer c1
jq '.friday.tag = null | .friday.commit = "0000000000000000000000000000000000000000"' "$case_dir/c1/.friday-lock.json" > "$case_dir/lock" \
  && cp "$case_dir/lock" "$case_dir/c1/.friday-lock.json"
gq -C "$case_dir/c1" commit -qam "chore: an unknown commit" && gq -C "$case_dir/c1" push -q origin main
bump "$(m1 1)" only; release v1.1.0
run "$case_dir/c1"
check "pr body: an unresolvable starting point is said, not guessed" \
  grep -q 'could not be found in Friday, so what changed since is not listed' "$GH_SHIM_LOG/1.args"

# 18. --tag the older of two releases with equal payload: the lock records the
#     one that was named, not the newer one that merely carries the same content.
new_case; new_consumer c1
bump "$(m1 1)" v2; release v1.1.0
printf 'notes\n' > "$kit/NOTES"; gq -C "$kit" add NOTES; gq -C "$kit" commit -qm "docs: notes"; release v1.1.1
run --tag v1.1.0 "$case_dir/c1"
check "equal-content tags: the lock records the tag that was named" \
  bash -c "[ \"\$(git -C '$case_dir/c1' show chore/sync-managed-core-v1.1.0:.friday-lock.json | jq -r .friday.tag)\" = v1.1.0 ]"

# 19. A consumer whose lock records a tag that has since moved is not touched.
new_case; new_consumer c1
a=$(m1 1)
bump "$a" v2; release v1.1.0
gq -C "$kit" tag -f -a v1.0.0 -m "moved" >/dev/null
gq -C "$kit" push -q -f origin refs/tags/v1.0.0  # origin agrees, so only the consumer's lock sees the move
run "$case_dir/c1"; rc=$?
check "tag moved: reported by name, and the run is not clean" \
  bash -c "[ $rc != 0 ] && grep -q 'TAG MOVED — this lock records release v1.0.0' '$case_dir/run.log' && grep -q 'refused=1' '$case_dir/run.log'"
check "tag moved: nothing was written to the consumer" \
  bash -c "[ -z \"\$(git -C '$case_dir/c1' branch --list 'chore/*')\" ] && [ -z \"\$(git -C '$case_dir/c1' status --porcelain)\" ] && [ ! -e '$GH_SHIM_LOG/1.args' ]"

# 20. Two tags on one commit: the one named is the one the lock records.
new_case; new_consumer c1
bump "$(m1 1)" v2; release v1.1.0; release v1.1.1
run --tag v1.1.0 "$case_dir/c1"
check "one commit, two tags: the lock records the tag that was named" \
  bash -c "[ \"\$(git -C '$case_dir/c1' show chore/sync-managed-core-v1.1.0:.friday-lock.json | jq -r .friday.tag)\" = v1.1.0 ]"

# 21. A release is exactly vMAJOR.MINOR.PATCH.
new_case; new_consumer c1
bump "$(m1 1)" v2; release v1.1.0
bump "$(m1 3)" v3; release v1.2.0-rc1
run "$case_dir/c1"
check "pre-release: the default skips a newer pre-release tag" \
  git -C "$case_dir/c1" rev-parse -q --verify --quiet chore/sync-managed-core-v1.1.0
new_case; new_consumer c1
bump "$(m1 1)" v2; release v1.2.0-rc1; release v1x
run --tag v1.2.0-rc1 "$case_dir/c1"; rc=$?
check "pre-release: --tag naming one is refused, nothing written" \
  bash -c "[ $rc != 0 ] && grep -q 'not a release tag' '$case_dir/run.log' && [ -z \"\$(git -C '$case_dir/c1' branch --list 'chore/*')\" ] && [ ! -e '$GH_SHIM_LOG/1.args' ]"
run --tag v1x "$case_dir/c1"; rc=$?
check "malformed: --tag naming one is refused" bash -c "[ $rc != 0 ] && grep -q 'not a release tag' '$case_dir/run.log'"
new_case; new_consumer c1
bump "$(m1 1)" v2; release v1.2.0-rc1
gq -C "$kit" tag -d v1.0.0 >/dev/null; git -C "$kit.git" tag -d v1.0.0 >/dev/null
run "$case_dir/c1"; rc=$?
check "pre-release only: counts as no release" bash -c "[ $rc != 0 ] && grep -q 'no release tag' '$case_dir/run.log'"

# 21b. The default is the highest release tag on origin, not among the local tags
#      (#82): a fork that fetched upstream's tags must not carry upstream's release.
new_case; new_consumer c1
bump "$(m1 1)" v2; release v1.1.0
bump "$(m1 3)" v3; gq -C "$kit" tag -a v1.9.0 -m "only here, e.g. fetched from upstream"
mkdir -p "$case_dir/gitwrap"
cat > "$case_dir/gitwrap/git" <<EOF
#!/bin/bash
for a in "\$@"; do [ "\$a" = ls-remote ] && echo "\$*" >> "$case_dir/ls-remote.log"; done
exec $(command -v git) "\$@"
EOF
chmod +x "$case_dir/gitwrap/git"
PATH="$case_dir/gitwrap:$PATH" run "$case_dir/c1"; rc=$?
check "origin default: a higher local-only tag is ignored, the highest on origin is carried" \
  bash -c "[ $rc = 0 ] && git -C '$case_dir/c1' rev-parse -q --verify --quiet chore/sync-managed-core-v1.1.0 && ! git -C '$case_dir/c1' rev-parse -q --verify --quiet chore/sync-managed-core-v1.9.0"
check "origin default: origin is listed with exactly one ls-remote call" \
  bash -c "[ \"\$(grep -c -e '--tags' '$case_dir/ls-remote.log')\" = 1 ]"
rm -f "$case_dir/ls-remote.log"
PATH="$case_dir/gitwrap:$PATH" run --tag v1.1.0 "$case_dir/c1"
check "--tag: origin is asked with exactly one ls-remote call too" \
  bash -c "[ \"\$(grep -c -e '--tags' '$case_dir/ls-remote.log')\" = 1 ]"
# The highest tag on origin is not in this checkout: refused, told to fetch, no fallback.
new_case; new_consumer c1
bump "$(m1 1)" v2; release v1.1.0
gq -C "$kit" tag -d v1.1.0 >/dev/null
run "$case_dir/c1"; rc=$?
check "origin default: a highest origin tag missing locally is refused with 'fetch', no fallback to a lower tag" \
  bash -c "[ $rc != 0 ] && grep -q 'no such release tag: v1.1.0' '$case_dir/run.log' && grep -q 'fetch' '$case_dir/run.log' && [ -z \"\$(git -C '$case_dir/c1' branch --list 'chore/*')\" ] && [ -z \"\$(git -C '$case_dir/c1' status --porcelain)\" ] && [ ! -e '$GH_SHIM_LOG/1.args' ]"
# origin has no release tag, though this checkout has one: refused, naming origin.
new_case; new_consumer c1
bump "$(m1 1)" v2; gq -C "$kit" tag -a v1.1.0 -m "only here"
git -C "$kit.git" tag -d v1.0.0 >/dev/null
run "$case_dir/c1"; rc=$?
check "origin default: no release tag on origin is refused, naming origin, nothing written" \
  bash -c "[ $rc != 0 ] && grep -q 'origin.* has no release tag' '$case_dir/run.log' && [ -z \"\$(git -C '$case_dir/c1' branch --list 'chore/*')\" ] && [ -z \"\$(git -C '$case_dir/c1' status --porcelain)\" ] && [ ! -e '$GH_SHIM_LOG/1.args' ]"
# origin unreadable: refused, nothing written.
new_case; new_consumer c1
bump "$(m1 1)" v2; release v1.1.0
git -C "$kit" remote set-url origin "$case_dir/nonexistent.git"
run "$case_dir/c1"; rc=$?
check "origin default: unreadable origin is refused, nothing written" \
  bash -c "[ $rc != 0 ] && grep -q 'cannot read origin' '$case_dir/run.log' && [ -z \"\$(git -C '$case_dir/c1' branch --list 'chore/*')\" ] && [ -z \"\$(git -C '$case_dir/c1' status --porcelain)\" ] && [ ! -e '$GH_SHIM_LOG/1.args' ]"

# 22. The pinned tag must be annotated, and origin must hold that very tag.
new_case; new_consumer c1
bump "$(m1 1)" v2
gq -C "$kit" tag v1.1.0 && gq -C "$kit" push -q origin refs/tags/v1.1.0
run "$case_dir/c1"; rc=$?
check "lightweight tag: refused, nothing written" \
  bash -c "[ $rc != 0 ] && grep -q 'not an annotated tag' '$case_dir/run.log' && [ -z \"\$(git -C '$case_dir/c1' branch --list 'chore/*')\" ] && [ ! -e '$GH_SHIM_LOG/1.args' ]"
new_case; new_consumer c1
bump "$(m1 1)" v2
gq -C "$kit" tag -a v1.1.0 -m "local only"
run --tag v1.1.0 "$case_dir/c1"; rc=$?
check "tag not on origin: refused, nothing written" \
  bash -c "[ $rc != 0 ] && grep -q 'is not on origin' '$case_dir/run.log' && [ -z \"\$(git -C '$case_dir/c1' branch --list 'chore/*')\" ] && [ ! -e '$GH_SHIM_LOG/1.args' ]"
new_case; new_consumer c1
bump "$(m1 1)" v2; release v1.1.0
bump "$(m1 1)" v3
gq -C "$kit" tag -f -a v1.1.0 -m "moved locally" >/dev/null
run "$case_dir/c1"; rc=$?
check "origin's tag elsewhere: refused, nothing written" \
  bash -c "[ $rc != 0 ] && grep -q \"origin's v1.1.0 points at a different tag object\" '$case_dir/run.log' && [ -z \"\$(git -C '$case_dir/c1' branch --list 'chore/*')\" ] && [ ! -e '$GH_SHIM_LOG/1.args' ]"

# 23. --tag needs a value.
new_case; new_consumer c1
bump "$(m1 1)" v2; release v1.1.0
run --tag "" "$case_dir/c1"; rc1=$?
l1=$(cat "$case_dir/run.log")
run --tag; rc2=$?
check "--tag with no value dies with usage" \
  bash -c "[ $rc1 = 2 ] && [ $rc2 = 2 ] && printf '%s' '$l1' | grep -q 'usage:' && grep -q 'usage:' '$case_dir/run.log' && [ -z \"\$(git -C '$case_dir/c1' branch --list 'chore/*')\" ]"

# 24. The pull request body carries the changelog's "Seed changes" section when
#     the range touches a seed, and says in one line that none did otherwise.
#     A seed is a `!` entry of managed-core.txt. Propagation still writes none.
seed_entry() { # <version> <marker>: a changelog entry with a Seed changes section
  mkdir -p "$kit/docs/changelog"
  cat >> "$kit/docs/changelog/v1.md" <<EOF
## $1 (2026-01-01)

- A change.

### Seed changes

- **Capability:** cap-$2
- **Who is affected:** who-$2
- **Action:** act-$2
- **Check:** chk-$2

EOF
}
new_case; new_consumer c1
a=$(m1 1)
bump "$a" first
bump AGENTS.md seedchange
seed_entry v1.1.0 one; gq -C "$kit" add -A; gq -C "$kit" commit -qm "docs: changelog"; release v1.1.0
bump "$a" second; seed_entry v1.2.0 two; gq -C "$kit" add -A; gq -C "$kit" commit -qm "docs: changelog 2"; release v1.2.0
run "$case_dir/c1"
body="$GH_SHIM_LOG/1.args"; br="chore/sync-managed-core-v1.2.0"
check "seed body: says the range changed seeds, and names AGENTS.md" \
  bash -c "grep -q 'Seed changes: this range changed consumer-owned seeds' '$body' && grep -qxF 'AGENTS.md' '$body'"
check "seed body: carries the section of the release that changed the seed" \
  bash -c "grep -qxF -- '- **Action:** act-one' '$body' && grep -qxF -- '- **Check:** chk-one' '$body' && grep -q 'From release .v1.1.0' '$body'"
check "seed body: carries the section of every release in the range, not only the last" \
  grep -qxF -- '- **Capability:** cap-two' "$body"
check "seed body: never writes a seed into the consumer" \
  bash -c "! git -C '$case_dir/c1' diff --name-only main '$br' | grep -q AGENTS.md"

new_case; new_consumer c1
bump "$(m1 1)" only; release v1.1.0
run "$case_dir/c1"
body="$GH_SHIM_LOG/1.args"
check "no seed body: one line says no seed changed" \
  bash -c "[ \$(grep -c '^Seed changes:' '$body') = 1 ] && grep -q '^Seed changes: none. No consumer-owned seed changed between .v1.0.0. and .v1.1.0.' '$body' && ! grep -q 'this range changed' '$body'"

new_case; new_consumer c1
bump "$(m1 1)" only; bump AGENTS.md seedchange; release v1.1.0
run "$case_dir/c1"
check "seed body: a seed moved but no entry has the section, and the body says so" \
  grep -q 'No changelog entry of a release in this range has a Seed changes section' "$GH_SHIM_LOG/1.args"

new_case; new_consumer c1
jq '.friday.tag = null | .friday.commit = "0000000000000000000000000000000000000000"' "$case_dir/c1/.friday-lock.json" > "$case_dir/lock" \
  && cp "$case_dir/lock" "$case_dir/c1/.friday-lock.json"
gq -C "$case_dir/c1" commit -qam "chore: an unknown commit" && gq -C "$case_dir/c1" push -q origin main
bump "$(m1 1)" only; release v1.1.0
run "$case_dir/c1"
check "seed body: an unresolvable starting point is said, not guessed" \
  grep -q '^Seed changes: could not be decided' "$GH_SHIM_LOG/1.args"

plain_entry() { # <version>: a changelog entry with no Seed changes section
  mkdir -p "$kit/docs/changelog"
  printf '## %s (2026-01-01)\n\n- A change.\n\n' "$1" >> "$kit/docs/changelog/v1.md"
}
commit_all() { gq -C "$kit" add -A; gq -C "$kit" commit -qm "$1" >/dev/null; }

# 25. The changelog is read from the kit's HEAD, not the tag: a section added
#     after the release was cut still reaches the body.
new_case; new_consumer c1
bump "$(m1 1)" first; bump AGENTS.md seedchange; release v1.1.0
seed_entry v1.1.0 late; commit_all "docs: a section added after the tag"
run "$case_dir/c1"
check "late section: the body carries a section added after the tag was cut" \
  grep -qxF -- '- **Action:** act-late' "$GH_SHIM_LOG/1.args"

# 26. Only releases in the range: not one the consumer already holds, and not
#     one newer than the target.
new_case
bump "$(m1 1)" first; bump AGENTS.md one; seed_entry v1.1.0 held; commit_all "docs: v1.1.0"; release v1.1.0
new_consumer c1
bump "$(m1 1)" second; bump AGENTS.md two; seed_entry v1.2.0 target; commit_all "docs: v1.2.0"; release v1.2.0
bump "$(m1 1)" third; bump AGENTS.md three; seed_entry v1.3.0 newer; commit_all "docs: v1.3.0"; release v1.3.0
run --tag v1.2.0 "$case_dir/c1"
body="$GH_SHIM_LOG/1.args"
check "range: the target's own section is carried" grep -qxF -- '- **Action:** act-target' "$body"
check "range: a release the consumer already holds is not carried" \
  bash -c "! grep -q 'act-held' '$body' && ! grep -q 'From release .v1.1.0' '$body'"
check "range: a release newer than the target is not carried" \
  bash -c "! grep -q 'act-newer' '$body' && ! grep -q 'From release .v1.3.0' '$body'"

# 27. A release's own entry is the only one it reads, and a seed-changing
#     release with no section is named even when another release's is carried.
new_case; new_consumer c1
bump "$(m1 1)" first; bump AGENTS.md one; plain_entry v1.1.0; commit_all "docs: v1.1.0"; release v1.1.0
bump "$(m1 1)" second; seed_entry v1.2.0 only; commit_all "docs: v1.2.0"; release v1.2.0
run "$case_dir/c1"
body="$GH_SHIM_LOG/1.args"
check "other's section: carried once, under the release that has it" \
  bash -c "[ \$(grep -c '^From release' '$body') = 1 ] && grep -q 'From release .v1.2.0' '$body' && grep -qxF -- '- **Action:** act-only' '$body'"
check "other's section: the seed-changing release without one is named" \
  grep -q 'Release .v1.1.0. changed seeds and its entry has no Seed changes section' "$body"
check "other's section: the none-found line is absent when a section was carried" \
  bash -c "! grep -q 'No changelog entry of a release in this range' '$body'"
check "other's section: a release that changed no seed is not named" \
  bash -c "! grep -q 'Release .v1.2.0. changed seeds' '$body'"

# 28. The seed set is the union of the `!` entries at both ends of the range.
new_case; new_consumer c1
printf 'new seed\n' > "$kit/payload/newseed.md"; printf '!newseed.md\n' >> "$kit/bin/managed-core.txt"
bump "$(m1 1)" first; commit_all "a seed joins the list"; release v1.1.0
run "$case_dir/c1"
check "union: a seed added to the list within the range counts" \
  grep -qxF 'newseed.md' "$GH_SHIM_LOG/1.args"

new_case; new_consumer c1
grep -v '^!AGENTS.md$' "$kit/bin/managed-core.txt" > "$kit/bin/mc.new" && mv "$kit/bin/mc.new" "$kit/bin/managed-core.txt"
gq -C "$kit" rm -q payload/AGENTS.md
bump "$(m1 1)" first; commit_all "a seed leaves the list, and its file goes"; release v1.1.0
run "$case_dir/c1"
check "union: a seed dropped from the list while its file changes counts" \
  grep -qxF 'AGENTS.md' "$GH_SHIM_LOG/1.args"

new_case; new_consumer c1
sed 's/^!AGENTS.md$/AGENTS.md/' "$kit/bin/managed-core.txt" > "$kit/bin/mc.new" && mv "$kit/bin/mc.new" "$kit/bin/managed-core.txt"
bump AGENTS.md promoted
bump "$(m1 1)" first; commit_all "a seed is promoted to managed core"; release v1.1.0
run "$case_dir/c1"
check "union: a seed that leaves the list for managed core is not listed as a seed never overwritten" \
  bash -c "! grep -qxF 'AGENTS.md' '$GH_SHIM_LOG/1.args' && ! grep -qF 'Seeds that moved' '$GH_SHIM_LOG/1.args'"

# 28b. When the only changed seed was promoted, its release's section is still
#      quoted: it says what is left to do by hand (#129).
new_case; new_consumer c1
sed 's/^!AGENTS.md$/AGENTS.md/' "$kit/bin/managed-core.txt" > "$kit/bin/mc.new" && mv "$kit/bin/mc.new" "$kit/bin/managed-core.txt"
bump AGENTS.md promoted
seed_entry v1.1.0 promoted; commit_all "the only changed seed is promoted"; release v1.1.0
run "$case_dir/c1"
body="$GH_SHIM_LOG/1.args"
check "promoted only: the release's Seed changes section is quoted" \
  bash -c "grep -q 'From release .v1.1.0.:' '$body' && grep -qF 'act-promoted' '$body'"
check "promoted only: the body does not say none changed, and lists no seed" \
  bash -c "grep -q '^Seed changes: the only seeds this range changed have since joined the managed core' '$body' && ! grep -q '^Seed changes: none' '$body' && ! grep -qF 'Seeds that moved' '$body'"

# 28c. One changed seed was promoted and another is still a seed: only the
#      remaining one is listed (#129).
new_case; new_consumer c1
sed 's/^!AGENTS.md$/AGENTS.md/' "$kit/bin/managed-core.txt" > "$kit/bin/mc.new" && mv "$kit/bin/mc.new" "$kit/bin/managed-core.txt"
bump AGENTS.md promoted; bump CLAUDE.md seedchange
seed_entry v1.1.0 mixed; commit_all "one seed promoted, one changed"; release v1.1.0
run "$case_dir/c1"
moved_seeds() { awk '/Seeds that moved:$/ { s = 1; next } s && /^```$/ { if (f) exit; f = 1; next } f' "$1"; }
check "promoted and changed: Seeds that moved lists the remaining seed and not the promoted one" \
  [ "$(moved_seeds "$GH_SHIM_LOG/1.args")" = CLAUDE.md ]

# 29. The changelog is read once, from main at the commit the run started on:
#     a changelog commit made while the run is going reaches neither body.
new_case; new_consumer c1; new_consumer c2
bump "$(m1 1)" first; bump AGENTS.md seedchange
seed_entry v1.1.0 orig; commit_all "docs: v1.1.0"; release v1.1.0
head_before=$(git -C "$kit" rev-parse HEAD)
export GH_SHIM_ONCE="sed 's/act-orig/act-edited/' '$kit/docs/changelog/v1.md' > '$kit/docs/changelog/v1.new' && mv '$kit/docs/changelog/v1.new' '$kit/docs/changelog/v1.md' && git -C '$kit' commit -qam 'docs: edited mid-run'"
run "$case_dir/c1" "$case_dir/c2"
unset GH_SHIM_ONCE
check "mid-run changelog: the kit really did move during the run" \
  bash -c "[ \"\$(git -C '$kit' rev-parse HEAD)\" != '$head_before' ]"
check "mid-run changelog: both bodies carry the section as the run started" \
  bash -c "grep -qxF -- '- **Action:** act-orig' '$GH_SHIM_LOG/1.args' && grep -qxF -- '- **Action:** act-orig' '$GH_SHIM_LOG/2.args'"
check "mid-run changelog: neither body carries the later edit" \
  bash -c "! grep -q 'act-edited' '$GH_SHIM_LOG/1.args' && ! grep -q 'act-edited' '$GH_SHIM_LOG/2.args'"

# 30. An entry ends at its file's end: the next file's title and intro are not
#     pasted into the body.
new_case; new_consumer c1
bump "$(m1 1)" first; bump AGENTS.md seedchange
seed_entry v1.1.0 only
printf '# Friday changelog: v2\n\nINTRO-OF-V2 text.\n' > "$kit/docs/changelog/v2.md"
commit_all "docs: two changelog files"; release v1.1.0
run "$case_dir/c1"
check "next file: the section is carried" grep -qxF -- '- **Action:** act-only' "$GH_SHIM_LOG/1.args"
check "next file: its title and intro are not" \
  bash -c "! grep -q 'Friday changelog: v2' '$GH_SHIM_LOG/1.args' && ! grep -q 'INTRO-OF-V2' '$GH_SHIM_LOG/1.args'"

# 31. The seed-note scans read the release tags on origin, not every local one
#      (#84): a fork that fetched upstream's tags and merged upstream holds an
#      upstream tag as an ancestor of its own release. Here v1.1.0 exists only in
#      this checkout, on an ancestor of the fork's v1.2.0, with a heading and a
#      Seed changes section of its own; v1.2.0 changed no section of its own.
new_case; new_consumer c1; new_consumer c2
bump AGENTS.md upstream-seed
seed_entry v1.1.0 upstream; commit_all "docs: upstream's v1.1.0"
gq -C "$kit" tag -a v1.1.0 -m "only here, fetched from upstream"
bump "$(m1 1)" fork; plain_entry v1.2.0; commit_all "docs: the fork's v1.2.0"; release v1.2.0
run "$case_dir/c1"; rc=$?
body="$GH_SHIM_LOG/1.args"
check "local-only tag: the run carries the fork's release" \
  bash -c "[ $rc = 0 ] && git -C '$case_dir/c1' rev-parse -q --verify --quiet chore/sync-managed-core-v1.2.0"
check "local-only tag: its Seed changes text does not reach the body" \
  bash -c "! grep -q 'act-upstream' '$body' && ! grep -q 'From release .v1.1.0' '$body'"
check "local-only tag: it is not the previous release, so the fork's missing section is named" \
  grep -q 'Release .v1.2.0. changed seeds and its entry has no Seed changes section' "$body"
GH_SHIM_LOG="$case_dir/gh2" run --tag v1.2.0 "$case_dir/c2"
check "local-only tag, --tag: the same holds on the explicit path" \
  bash -c "! grep -q 'act-upstream' '$case_dir/gh2/1.args' && grep -q 'Release .v1.2.0. changed seeds and its entry has no Seed changes section' '$case_dir/gh2/1.args'"


# 32. A release tag origin holds as a different object is refused (#84, round 2).
#     origin's v1.1.0 is the fork's own release and changed no seed; this
#     checkout holds upstream's v1.1.0, a different object under the same name.
#     The run dies before any consumer is touched, naming the tag.
new_case; new_consumer c1
bump "$(m1 1)" fork; plain_entry v1.1.0; commit_all "docs: the fork's v1.1.0"; release v1.1.0
bump AGENTS.md upstream-seed; commit_all "payload: a seed change"
gq -C "$kit" tag -d v1.1.0 >/dev/null; gq -C "$kit" tag -a v1.1.0 -m "upstream's v1.1.0, same name"
bump "$(m1 1)" fork2; plain_entry v1.2.0; commit_all "docs: the fork's v1.2.0"; release v1.2.0
run "$case_dir/c1"; rc=$?
check "same name, other object: the run is refused, exit 2, naming v1.1.0" \
  bash -c "[ $rc = 2 ] && grep -q 'release tag(s) v1.1.0 here are not origin' '$case_dir/run.log' && grep -q 'Nothing was written' '$case_dir/run.log'"
check "same name, other object: no branch, no change, no pull request in the consumer" \
  bash -c "[ -z \"\$(git -C '$case_dir/c1' branch --list 'chore/*')\" ] && [ -z \"\$(git -C '$case_dir/c1' status --porcelain)\" ] && [ ! -e '$GH_SHIM_LOG/1.args' ]"

# 33. A name is matched whole: a local-only v1.1.10 is not origin's v1.1.1.
new_case; new_consumer c1
bump "$(m1 1)" fork; plain_entry v1.1.1; commit_all "docs: v1.1.1"; release v1.1.1
bump AGENTS.md upstream-seed; seed_entry v1.1.10 upstream; commit_all "docs: upstream's v1.1.10"
gq -C "$kit" tag -a v1.1.10 -m "only here"
bump "$(m1 1)" fork2; plain_entry v1.2.0; commit_all "docs: v1.2.0"; release v1.2.0
run "$case_dir/c1"
check "whole name: a local-only v1.1.10 is not read because v1.1.1 is on origin" \
  bash -c "! grep -q 'act-upstream' '$GH_SHIM_LOG/1.args' && ! grep -q 'From release .v1.1.10' '$GH_SHIM_LOG/1.args'"

# 34. The previous release is the highest release tag that is an ancestor, not
#     the first one listed: v1.2.0 changed no seed after v1.1.0 did.
new_case; new_consumer c1
bump AGENTS.md seedchange; seed_entry v1.1.0 only; commit_all "docs: v1.1.0"; release v1.1.0
bump "$(m1 1)" second; plain_entry v1.2.0; commit_all "docs: v1.2.0"; release v1.2.0
run "$case_dir/c1"
body="$GH_SHIM_LOG/1.args"
check "previous release: the section of the release that changed the seed is carried" \
  grep -qxF -- '- **Action:** act-only' "$body"
check "previous release: a release that changed no seed is not named" \
  bash -c "! grep -q 'Release .v1.2.0. changed seeds' '$body'"

# 35. R6 (#84, round 2): origin's v1.1.0 is the fork's own release and changed a
#     seed, with a Seed changes section; the local v1.1.0 is another object.
#     Silently dropping that section would blame v1.2.0 for it; the run refuses.
new_case; new_consumer c1
bump AGENTS.md fork-seed; seed_entry v1.1.0 fork; commit_all "docs: the fork's v1.1.0"; release v1.1.0
gq -C "$kit" tag -d v1.1.0 >/dev/null; gq -C "$kit" tag -a v1.1.0 -m "upstream's v1.1.0, same name"
bump "$(m1 1)" fork2; plain_entry v1.2.0; commit_all "docs: the fork's v1.2.0"; release v1.2.0
run "$case_dir/c1"; rc=$?
check "R6: the run is refused, exit 2, naming v1.1.0" \
  bash -c "[ $rc = 2 ] && grep -q 'release tag(s) v1.1.0 here are not origin' '$case_dir/run.log' && grep -q 'Nothing was written' '$case_dir/run.log'"
check "R6: nothing is written to the consumer and no pull request is opened" \
  bash -c "[ -z \"\$(git -C '$case_dir/c1' branch --list 'chore/*')\" ] && [ -z \"\$(git -C '$case_dir/c1' status --porcelain)\" ] && [ ! -e '$GH_SHIM_LOG/1.args' ]"

# 36. Two collisions are both named, and the command the refusal gives
#     replaces both local tags with origin's, so the next run is not refused.
new_case; new_consumer c1
bump "$(m1 1)" fork; plain_entry v1.1.0; commit_all "docs: the fork's v1.1.0"; release v1.1.0
bump "$(m1 1)" fork5; plain_entry v1.1.5; commit_all "docs: the fork's v1.1.5"; release v1.1.5
for t in v1.1.0 v1.1.5; do
  gq -C "$kit" tag -d "$t" >/dev/null; gq -C "$kit" tag -a "$t" -m "upstream's $t, same name"
done
bump "$(m1 1)" fork2; plain_entry v1.2.0; commit_all "docs: the fork's v1.2.0"; release v1.2.0
run "$case_dir/c1"; rc=$?
check "two collisions: both are named in one refusal" \
  bash -c "[ $rc = 2 ] && grep -q 'release tag(s) v1.1.0, v1.1.5 here are not origin' '$case_dir/run.log'"
hint=$(sed -n 's/.*replace each with origin.s: \(git .*\)\. Nothing was written\.$/\1/p' "$case_dir/run.log")
check "two collisions: the hint forces both tags from origin" \
  bash -c "printf '%s' '$hint' | grep -qF 'fetch --force origin refs/tags/v1.1.0:refs/tags/v1.1.0 refs/tags/v1.1.5:refs/tags/v1.1.5'"
eval "$hint" >/dev/null 2>&1
run "$case_dir/c1"
check "two collisions: after the hint's command, the run is not refused and opens its pull request" \
  bash -c "! grep -q 'here are not origin' '$case_dir/run.log' && [ -e '$GH_SHIM_LOG/1.args' ]"

# --- seeds are offered once (#117) -------------------------------------------
# A seed is a `!` entry of managed-core.txt. A consumer made by new_consumer has
# none of them, but its lock lists every seed as offered, as a full install
# records. `legacy` turns that lock into one from before the field existed.
seeds_of() { grep '^!' "$kit/bin/managed-core.txt" | sed 's/^!//' | LC_ALL=C sort; }
legacy() { # <consumer>: drop seeds_offered from the lock, on main and on origin
  jq 'del(.seeds_offered)' "$1/.friday-lock.json" > "$1/.lock.tmp" && mv "$1/.lock.tmp" "$1/.friday-lock.json"
  gq -C "$1" commit -qam "chore: a lock from before seeds_offered" && gq -C "$1" push -q origin main
}
changed_in() { git -C "$1" diff --name-only main "$2" | LC_ALL=C sort; }
all_seeds_byte_for_byte() { # <consumer> <branch>
  local rel
  while IFS= read -r rel; do
    git -C "$1" show "$2:$rel" 2>/dev/null | cmp -s - "$kit/payload/$rel" || { echo "differs or missing: $rel"; return 1; }
  done < <(seeds_of)
}
lock_offered_is_all_seeds() { # <consumer> <branch>
  [ "$(git -C "$1" show "$2:.friday-lock.json" | jq -c .seeds_offered)" = "$(seeds_of | jq -R . | jq -sc .)" ]
}
body_has_each_seed_and_decline() { # <body>
  local rel
  while IFS= read -r rel; do grep -qxF "### \`$rel\`" "$1" || return 1; done < <(seeds_of)
  [ "$(grep -c '^Yours after merge. To decline it, delete the file from this branch before merging: it is not offered again.$' "$1")" = "$(seeds_of | wc -l | tr -d ' ')" ]
}
# 37. A missing seed is offered, written byte for byte; the lock records the
#     offer; the body lists each seed under its own heading with the decline line.
new_case; new_consumer c1; c="$case_dir/c1"; legacy "$c"
bump "$(m1 1)" a; release v1.1.0
run "$c"
br=chore/sync-managed-core-v1.1.0; body="$GH_SHIM_LOG/1.args"
check "offer: every missing seed is on the sync branch, byte for byte as the payload holds it" \
  all_seeds_byte_for_byte "$c" "$br"
check "offer: the lock written by propagate carries seeds_offered, sorted, all seeds of the release" \
  lock_offered_is_all_seeds "$c" "$br"
check "offer: the body gives each seed its own heading and the decline line" \
  body_has_each_seed_and_decline "$body"
check "offer: the managed file that moved is still carried in the same pull request" \
  bash -c "git -C '$c' diff --name-only main '$br' | grep -qxF '$(m1 1)'"
# The consumer merges it, then declines one seed.
gq -C "$c" merge -q --no-edit "$br" && gq -C "$c" push -q origin main
git -C "$c" rm -q .agents/auto-merge && gq -C "$c" commit -qm "chore: decline a seed" && gq -C "$c" push -q origin main
bump "$(m1 1)" b; release v1.2.0
run "$c"
br=chore/sync-managed-core-v1.2.0
check "declined: a seed deleted after it was offered is not offered again" \
  bash -c "[ -e '$GH_SHIM_LOG/2.args' ] && ! git -C '$c' cat-file -e '$br:.agents/auto-merge' 2>/dev/null && ! grep -q 'Seeds offered' '$GH_SHIM_LOG/2.args'"
check "declined: the lock still lists it as offered" \
  bash -c "git -C '$c' show '$br:.friday-lock.json' | jq -e '.seeds_offered | index(\".agents/auto-merge\")' >/dev/null"

# 38. A seed that exists is never touched, whatever it holds: identical, edited,
#     or a link. The seeds that are missing are still offered.
new_case; new_consumer c1; c="$case_dir/c1"
cp "$kit/payload/AGENTS.md" "$c/AGENTS.md"
mkdir -p "$c/.agents"; printf 'my own rules\n' > "$c/.agents/protected-paths.conf"
ln -s AGENTS.md "$c/CLAUDE.md"
gq -C "$c" add -A && gq -C "$c" commit -qm "chore: own seeds" && legacy "$c"
bump "$(m1 1)" a; release v1.1.0
run "$c"
br=chore/sync-managed-core-v1.1.0; body="$GH_SHIM_LOG/1.args"
check "existing: an identical, an edited and a linked seed are not in the diff" \
  bash -c "! git -C '$c' diff --name-only main '$br' | grep -qxE 'AGENTS.md|CLAUDE.md|.agents/protected-paths.conf'"
check "existing: the edited seed and the link keep their content" \
  bash -c "[ \"\$(git -C '$c' show '$br:.agents/protected-paths.conf')\" = 'my own rules' ] && [ \"\$(git -C '$c' ls-tree '$br' CLAUDE.md | cut -d' ' -f1)\" = 120000 ]"
check "existing: a seed that is missing is offered beside them" \
  bash -c "git -C '$c' show '$br:.agents/auto-merge' | cmp -s - '$kit/payload/.agents/auto-merge'"
check "existing: the body lists the missing seed and not the ones that exist" \
  bash -c "! grep -qxF '### \`AGENTS.md\`' '$body' && ! grep -qxF '### \`.agents/protected-paths.conf\`' '$body' && grep -qxF '### \`.agents/auto-merge\`' '$body'"

# 39. A seed the lock lists is not offered, though it is missing; one it does not
#     list is. The lock is the whole record.
new_case; new_consumer c1; c="$case_dir/c1"
jq '.seeds_offered -= [".agents/auto-merge"]' "$c/.friday-lock.json" > "$c/.lock.tmp" && mv "$c/.lock.tmp" "$c/.friday-lock.json"
gq -C "$c" commit -qam "chore: one seed never offered" && gq -C "$c" push -q origin main
bump "$(m1 1)" a; release v1.1.0
run "$c"
check "recorded: only the seed missing from seeds_offered is offered" \
  bash -c "[ \"\$(git -C '$c' diff --name-only main chore/sync-managed-core-v1.1.0 | grep -vxF -e '$(m1 1)' -e .friday-lock.json)\" = .agents/auto-merge ]"
new_case; new_consumer c1; c="$case_dir/c1"
bump "$(m1 1)" a; release v1.1.0
run "$c"
check "recorded: a lock that lists every seed offers none, though all are missing" \
  bash -c "[ -z \"\$(git -C '$c' diff --name-only main chore/sync-managed-core-v1.1.0 | grep -vxF -e '$(m1 1)' -e .friday-lock.json)\" ] && ! grep -q 'Seeds offered' '$GH_SHIM_LOG/1.args'"

# 40. An in-sync consumer with seeds to offer gets a seeds-only pull request on
#     its own branch; one with none gets nothing.
new_case; new_consumer c1; c="$case_dir/c1"; legacy "$c"
run "$c"
br=chore/friday-seeds-v1.0.0
check "seeds-only: a branch of its own holding the seeds and the lock and nothing else" \
  bash -c "[ \"\$(git -C '$c' diff --name-only main '$br' | LC_ALL=C sort)\" = \"\$(printf '%s\n' .friday-lock.json $(seeds_of | tr '\n' ' ') | LC_ALL=C sort)\" ]"
check "seeds-only: the seeds are byte for byte and the lock records them" \
  bash -c "$(declare -f seeds_of all_seeds_byte_for_byte lock_offered_is_all_seeds); kit='$kit'; all_seeds_byte_for_byte '$c' '$br' && lock_offered_is_all_seeds '$c' '$br'"
check "seeds-only: the pull request is titled for the seeds" \
  grep -qxF 'chore(agents): offer the Friday seeds this repository lacks (v1.0.0)' "$GH_SHIM_LOG/1.args"
check "seeds-only: the consumer is back on main and its main is untouched" \
  bash -c "[ \"\$(git -C '$c' branch --show-current)\" = main ] && [ \"\$(git -C '$c' rev-parse main)\" = \"\$(git -C '$c' rev-parse origin/main)\" ]"
new_case; new_consumer c1; c="$case_dir/c1"
run "$c"
check "seeds-only: an in-sync consumer with nothing to offer gets no branch and no pull request" \
  bash -c "grep -q 'in sync — nothing to carry' '$case_dir/run.log' && [ ! -e '$GH_SHIM_LOG/1.args' ] && [ -z \"\$(git -C '$c' branch --list 'chore/*')\" ]"

# 41. The body gives a seed the Capability and Action text of its release's Seed
#     changes section: the items that name it, not the others.
new_case; new_consumer c1; c="$case_dir/c1"; legacy "$c"
mkdir -p "$kit/docs/changelog"
cat > "$kit/docs/changelog/v1.md" <<'MD'
## v1.0.0 (2026-01-01)

- The first release.

### Seed changes

- **Capability:** cap-for `.agents/auto-merge` only.
- **Action:** act-for `.agents/auto-merge` only.
  A second line of the action.
- **Check:** chk-for `.agents/auto-merge`.
- **Capability:** cap-for `.agents/protected-paths.conf` only.
- **Action:** act-for `.agents/protected-paths.conf` only.
- **Capability:** cap-for `.agents/AGENTS.md` only.
- **Action:** act-for `.agents/AGENTS.md` only.
- **Capability:** cap-for `AGENTS.md` only.
- **Action:** act-for `AGENTS.md` only.
MD
gq -C "$kit" add -A; gq -C "$kit" commit -qm "docs: changelog"
run "$c"
body="$GH_SHIM_LOG/1.args"
seed_block() { awk -v h="### \`$2\`" '$0 == h { f = 1; next } /^### / { f = 0 } f' "$1"; }
check "text: a seed gets the Capability and Action that name it, with a continuation line" \
  bash -c "$(declare -f seed_block); b=\$(seed_block '$body' .agents/auto-merge); printf '%s\n' \"\$b\" | grep -qxF -- '- **Capability:** cap-for \`.agents/auto-merge\` only.' && printf '%s\n' \"\$b\" | grep -qxF -- '- **Action:** act-for \`.agents/auto-merge\` only.' && printf '%s\n' \"\$b\" | grep -qF 'A second line of the action.' && ! printf '%s\n' \"\$b\" | grep -q 'protected-paths\|chk-for'"
check "text: a path is matched whole: AGENTS.md does not take .agents/AGENTS.md's items" \
  bash -c "$(declare -f seed_block); b=\$(seed_block '$body' AGENTS.md); printf '%s\n' \"\$b\" | grep -qF 'act-for \`AGENTS.md\` only.' && ! printf '%s\n' \"\$b\" | grep -qF '.agents/'"
check "text: a seed whose release names it nowhere gets the whole section's items" \
  bash -c "$(declare -f seed_block); b=\$(seed_block '$body' CLAUDE.md); [ \"\$(printf '%s\n' \"\$b\" | grep -c '^- \*\*Action:\*\*')\" = 4 ] && printf '%s\n' \"\$b\" | grep -q '^Yours after merge'"
check "text: the quoted instruction is marked as the release's, with the file already here" \
  bash -c "$(declare -f seed_block); seed_block '$body' .agents/auto-merge | grep -qxF 'From the changelog entry of release \`v1.0.0\`; the file is already in this pull request:'"
check "text: the label does not call a text the file can correct the original" \
  bash -c "! grep -qi 'original instruction' '$body'"

# 41b. An Action that opens with "Required" marks the seed (#129): the body says
#      not to decline it, and every other seed still says how to (#129).
new_case; new_consumer c1; c="$case_dir/c1"; legacy "$c"
mkdir -p "$kit/docs/changelog"
cat > "$kit/docs/changelog/v1.md" <<'MD'
## v1.0.0 (2026-01-01)

- The first release.

### Seed changes

- **Capability:** cap-for `.agents/auto-merge`.
- **Action:** required, do not decline. If it is offered, keep it.
- **Capability:** cap-for `.agents/protected-paths.conf`.
- **Action:** Required from `v1.0.0`, keep it.
- **Capability:** cap-for `AGENTS.md`.
- **Action:** copy it if you want it; nothing about it is required.
- **Capability:** cap-for `CLAUDE.md`.
- **Action:** Requiredness: none.
- **Capability:** cap-for `.codex/hooks.json`.
- **Action:** Required-by is a header name here.
- **Capability:** cap-for `.github/rulesets/main.json`.
- **Action:** copy it if you want it.
MD
gq -C "$kit" add -A; gq -C "$kit" commit -qm "docs: changelog"
run "$c"
body="$GH_SHIM_LOG/1.args"
required_line='Yours after merge. Required: do not decline it. Keep the file in this pull request; one deleted from this branch is not offered again.'
decline_line='Yours after merge. To decline it, delete the file from this branch before merging: it is not offered again.'
says() { # <body> <seed> <line it has> <line it lacks>
  local b; b=$(seed_block "$1" "$2")
  grep -qxF -- "$3" <<< "$b" && ! grep -qxF -- "$4" <<< "$b"
}
says_q="$(declare -f seed_block says); says '$body'"
check "required: an Action opening with 'required' replaces the decline line" \
  bash -c "$says_q .agents/auto-merge '$required_line' '$decline_line'"
check "required: so does one opening with 'Required from'" \
  bash -c "$says_q .agents/protected-paths.conf '$required_line' '$decline_line'"
check "required: the word further on in the Action marks nothing" \
  bash -c "$says_q AGENTS.md '$decline_line' '$required_line'"
check "required: a longer word marks nothing" \
  bash -c "$says_q CLAUDE.md '$decline_line' '$required_line'"
check "required: nor does a hyphenated one" \
  bash -c "$says_q .codex/hooks.json '$decline_line' '$required_line'"
# Seeds are offered in managed-core.txt order: this one comes after required ones.
check "required: an optional seed offered after a required one still says how to decline" \
  bash -c "$says_q .github/rulesets/main.json '$decline_line' '$required_line'"
check "required: a seed quoted the whole section, Required Actions included, is not told how to decline" \
  bash -c "$says_q .gitleaks.toml '$required_line' '$decline_line'"

# 42. --dry-run and --status show the seeds a consumer would be offered, and
#     write nothing. A consumer with seeds to offer is not in sync.
new_case; new_consumer c1; c="$case_dir/c1"; legacy "$c"
run --dry-run "$c"
check "dry run: names the seeds it would offer and opens nothing" \
  bash -c "grep -qF '.agents/auto-merge' '$case_dir/run.log' && grep -q 'would open' '$case_dir/run.log' && [ ! -e '$GH_SHIM_LOG/1.args' ] && [ -z \"\$(git -C '$c' branch --list 'chore/*')\" ]"
PATH="$shim:$PATH" bash "$kit/bin/friday-propagate" --status "$c" > "$case_dir/run.log" 2>&1; rc=$?
check "status: a SEEDS TO OFFER column names them, and the exit is 3" \
  bash -c "grep -q 'SEEDS TO OFFER' '$case_dir/run.log' && grep -qF '.agents/auto-merge' '$case_dir/run.log' && [ $rc = 3 ]"
new_case; new_consumer c1; c="$case_dir/c1"
PATH="$shim:$PATH" bash "$kit/bin/friday-propagate" --status "$c" > "$case_dir/run.log" 2>&1; rc=$?
check "status: with nothing to offer the column says none, and the exit is 0" \
  bash -c "grep -q ' none\$' '$case_dir/run.log' && [ $rc = 0 ]"

# --- round 1 of the review of #117 -------------------------------------------
nothing_opened() { # <consumer>: no pull request, no branch left, on main
  [ ! -e "$GH_SHIM_LOG/1.args" ] && [ -z "$(git -C "$1" branch --list 'chore/*')" ] && [ "$(git -C "$1" branch --show-current)" = main ]
}
refused_saying() { grep -q 'REFUSED' "$case_dir/run.log" && grep -qF -- "$1" "$case_dir/run.log"; }
push_main() { gq -C "$1" add -A && gq -C "$1" commit -qm "$2" && gq -C "$1" push -q origin main; }
edit_lock() { jq "$2" "$1/.friday-lock.json" > "$1/.lock.tmp" && mv "$1/.lock.tmp" "$1/.friday-lock.json"; }

# 43. A long seeds_offered list, longer than a pipe holds, with the seeds first:
#     matching it through a pipe into `grep -q` fails under pipefail every time.
new_case; new_consumer c1; c="$case_dir/c1"
edit_lock "$c" '.seeds_offered += [range(20000) | "filler/\(.)"]'
push_main "$c" "chore: a long record"
PATH="$shim:$PATH" bash "$kit/bin/friday-propagate" --status "$c" > "$case_dir/run.log" 2>&1; rc=$?
check "long record: --status offers none of the listed seeds and exits 0" \
  bash -c "grep -q ' none\$' '$case_dir/run.log' && [ $rc = 0 ]"
run "$c"
check "long record: a run offers none of them" \
  bash -c "grep -q 'in sync — nothing to carry' '$case_dir/run.log' && [ -z \"\$(git -C '$c' branch --list 'chore/*')\" ]"

# 44. A release whose friday-lock predates seeds_offered: propagate sets the
#     field itself, keeping what was recorded, and a declined seed stays declined.
new_case; new_consumer c1; c="$case_dir/c1"
edit_lock "$c" '.seeds_offered = [".agents/gone-seed"]'
push_main "$c" "chore: a seed an older release offered"
sed -e 's/,seeds_offered:\$offered}/}/' -e 's/,seeds_offered:(\$ARGS.positional | sort)}/}/' "$kit/bin/friday-lock" > "$case_dir/old-lock"
cp "$case_dir/old-lock" "$kit/bin/friday-lock"
gq -C "$kit" commit -qam "bin: a friday-lock from before seeds_offered"
bump "$(m1 1)" a; release v1.1.0
check "old lock tool: the pinned friday-lock really writes no seeds_offered" \
  bash -c "! git -C '$kit' show v1.1.0:bin/friday-lock | grep -q 'seeds_offered:[(\$]'"
run "$c"
br=chore/sync-managed-core-v1.1.0
check "old lock tool: the lock holds every seed of the release and the earlier record, sorted" \
  bash -c "[ \"\$(git -C '$c' show '$br:.friday-lock.json' | jq -c .seeds_offered)\" = \"\$( { grep '^!' '$kit/bin/managed-core.txt' | sed 's/^!//'; echo .agents/gone-seed; } | LC_ALL=C sort | jq -R . | jq -sc .)\" ]"
gq -C "$c" merge -q --no-edit "$br" && gq -C "$c" push -q origin main
git -C "$c" rm -q .agents/auto-merge && push_main "$c" "chore: decline a seed"
bump "$(m1 1)" b; release v1.2.0
run "$c"
check "old lock tool: the declined seed is not offered on the next run" \
  bash -c "[ -e '$GH_SHIM_LOG/2.args' ] && ! git -C '$c' cat-file -e 'chore/sync-managed-core-v1.2.0:.agents/auto-merge' 2>/dev/null && ! grep -q 'Seeds offered' '$GH_SHIM_LOG/2.args'"

# 45. A seed is written only as a new file in real directories.
new_case; new_consumer c1; c="$case_dir/c1"
printf 'not a directory\n' > "$c/.codex"; push_main "$c" "chore: a file named .codex"; legacy "$c"
bump "$(m1 1)" a; release v1.1.0
run --dry-run "$c"
check "parent is a file: --dry-run reports the refusal, not a pull request" \
  bash -c "grep -q 'REFUSED' '$case_dir/run.log' && ! grep -q 'would open' '$case_dir/run.log'"
run "$c"; rc=$?
check "parent is a file: refused, naming the path" refused_saying "'.codex' is tracked and is not a directory"
check "parent is a file: nothing opened, no branch, back on main, tree clean" \
  bash -c "$(declare -f nothing_opened); GH_SHIM_LOG='$GH_SHIM_LOG'; [ $rc != 0 ] && nothing_opened '$c' && [ -z \"\$(git -C '$c' status --porcelain)\" ]"
new_case; new_consumer c1; c="$case_dir/c1"; mkdir "$case_dir/outside"
ln -s ../outside "$c/.codex"; push_main "$c" "chore: .codex points outside"; legacy "$c"
bump "$(m1 1)" a; release v1.1.0
run "$c"
check "parent is a tracked link out of the repository: refused" refused_saying "'.codex' is tracked and is not a directory"
check "parent is a tracked link: nothing was written outside" bash -c "[ -z \"\$(ls -A '$case_dir/outside')\" ]"
check "parent is a tracked link: nothing opened, no branch left" nothing_opened "$c"
new_case; new_consumer c1; c="$case_dir/c1"; mkdir "$case_dir/outside"
printf '.claude\n' > "$c/.gitignore"; push_main "$c" "chore: ignore .claude"; legacy "$c"
ln -s ../outside "$c/.claude"
bump "$(m1 1)" a; release v1.1.0
run "$c"
check "parent is an ignored link: refused, and nothing written outside" \
  bash -c "grep -qF \"'.claude' is a link or a file, not a directory\" '$case_dir/run.log' && [ -z \"\$(ls -A '$case_dir/outside')\" ]"
check "parent is an ignored link: nothing opened, no branch left" nothing_opened "$c"

# 46. A seed that does not reach the index as the release holds it -- here the
#     consumer's own clean filter -- refuses and leaves nothing behind.
new_case; new_consumer c1; c="$case_dir/c1"
printf '.agents/auto-merge filter=mangle\n' > "$c/.gitattributes"; push_main "$c" "chore: a filter"; legacy "$c"
git -C "$c" config filter.mangle.clean 'sed s/o/0/g'
bump "$(m1 1)" a; release v1.1.0
run "$c"
check "filtered seed: refused" refused_saying 'not staged as the release holds it'
check "filtered seed: nothing opened, no branch, tree clean, no seed left" \
  bash -c "$(declare -f nothing_opened); GH_SHIM_LOG='$GH_SHIM_LOG'; nothing_opened '$c' && [ -z \"\$(git -C '$c' status --porcelain)\" ] && [ ! -e '$c/.agents/auto-merge' ] && [ ! -e '$c/AGENTS.md' ]"

# 47. A file already at a seed path, ignored: found before any branch is made.
ignore_seed() { printf '.agents/auto-merge\n' > "$1/.gitignore"; push_main "$1" "chore: ignore a seed path"; legacy "$1"; }
new_case; new_consumer c1; c="$case_dir/c1"; ignore_seed "$c"
printf 'mine\n' > "$c/.agents/auto-merge"
bump "$(m1 1)" a; release v1.1.0
run --dry-run "$c"
check "ignored file at a seed path: --dry-run reports the refusal, not a pull request" \
  bash -c "grep -q 'REFUSED' '$case_dir/run.log' && ! grep -q 'would open' '$case_dir/run.log'"
run "$c"
check "ignored file at a seed path: refused with what is there" \
  refused_saying '.agents/auto-merge: something is already there, ignored or untracked'
check "ignored file at a seed path: not called a later change" \
  bash -c "! grep -q 'after it was checked' '$case_dir/run.log'"
check "ignored file at a seed path: kept, nothing opened, no branch left" \
  bash -c "$(declare -f nothing_opened); GH_SHIM_LOG='$GH_SHIM_LOG'; nothing_opened '$c' && [ \"\$(cat '$c/.agents/auto-merge')\" = mine ]"

# 48. The consumer ignores a seed path: the seed is committed all the same.
new_case; new_consumer c1; c="$case_dir/c1"; ignore_seed "$c"
bump "$(m1 1)" a; release v1.1.0
run "$c"
check "ignored seed path: the offered seed is on the branch" \
  bash -c "git -C '$c' show 'chore/sync-managed-core-v1.1.0:.agents/auto-merge' | cmp -s - '$kit/payload/.agents/auto-merge'"

# 49. A file that appears at a seed path after the first look is not overwritten.
new_case; new_consumer c1; c="$case_dir/c1"; ignore_seed "$c"
bump "$(m1 1)" a; release v1.1.0
cat > "$c/.git/hooks/post-checkout" <<EOF
#!/bin/sh
case "\$(git symbolic-ref --short -q HEAD)" in chore/sync-managed-core-*)
  [ -e "$case_dir/made" ] || { touch "$case_dir/made"; printf 'CONCURRENT\n' > .agents/auto-merge; } ;;
esac
EOF
chmod +x "$c/.git/hooks/post-checkout"
run "$c"
check "late file at a seed path: refused" refused_saying 'changed in the consumer after it was checked: .agents/auto-merge'
check "late file at a seed path: kept, nothing opened, no branch left" \
  bash -c "$(declare -f nothing_opened); GH_SHIM_LOG='$GH_SHIM_LOG'; nothing_opened '$c' && [ \"\$(cat '$c/.agents/auto-merge')\" = CONCURRENT ]"

# 50. The branch is cut only from the origin/main the seeds were read from.
new_case; new_consumer c1; c="$case_dir/c1"; legacy "$c"
echo local > "$c/local.txt"; gq -C "$c" add -A && gq -C "$c" commit -qm "feat: not pushed"
bump "$(m1 1)" a; release v1.1.0
run "$c"
check "unpushed commit on main: refused, nothing opened, no branch left" \
  bash -c "$(declare -f nothing_opened); GH_SHIM_LOG='$GH_SHIM_LOG'; grep -q 'local main is not the origin/main' '$case_dir/run.log' && nothing_opened '$c'"
# origin/main records a seed as declined between the run's fetch and its pull.
new_case; new_consumer c1; c="$case_dir/c1"; legacy "$c"
bump "$(m1 1)" a; release v1.1.0
git clone -q "$c.git" "$case_dir/elsewhere"
edit_lock "$case_dir/elsewhere" '.seeds_offered = [".agents/auto-merge"]'
gq -C "$case_dir/elsewhere" commit -qam "chore: decline a seed"
real_git=$(command -v git); mkdir "$case_dir/gitshim"
cat > "$case_dir/gitshim/git" <<EOF
#!/bin/sh
case " \$* " in *" pull "*) [ -e "$case_dir/pushed" ] || { touch "$case_dir/pushed"; "$real_git" -C "$case_dir/elsewhere" push -q origin main; } ;; esac
exec "$real_git" "\$@"
EOF
chmod +x "$case_dir/gitshim/git"
PATH="$case_dir/gitshim:$shim:$PATH" bash "$kit/bin/friday-propagate" "$c" > "$case_dir/run.log" 2>&1
check "origin moved before the pull: it really did" test -e "$case_dir/pushed"
check "origin moved before the pull: refused, nothing opened, no branch left" \
  bash -c "$(declare -f nothing_opened); GH_SHIM_LOG='$GH_SHIM_LOG'; grep -q 'REFUSED' '$case_dir/run.log' && nothing_opened '$c'"

# 51. A seeds-only commit and body are worded for what happened: nothing was
#     behind and no path was named.
new_case; new_consumer c1; c="$case_dir/c1"; legacy "$c"
run "$c"
git -C "$c" log -1 --format=%B chore/friday-seeds-v1.0.0 > "$case_dir/msg"
check "seeds-only wording: the commit says neither behind nor a named path" \
  bash -c "grep -q 'managed core in sync' '$case_dir/msg' && ! grep -qE 'as behind|named each path' '$case_dir/msg'"
check "seeds-only wording: nor does the body, and it lists no moved managed file" \
  bash -c "! grep -qE 'as .?behind|named each path|whose content moved' '$GH_SHIM_LOG/1.args'"

# 52. The fetch is announced by --dry-run, and its failure does not refuse a
#     consumer that has nothing to carry.
new_case; new_consumer c1; c="$case_dir/c1"
run --dry-run "$c"
check "dry run: says it fetches origin main" grep -q 'dry run: fetches origin main' "$case_dir/run.log"
mv "$c.git" "$c.git.away"
run "$c"; rc=$?
check "in sync, fetch fails: skipped as before, with a note about the seeds" \
  bash -c "[ $rc = 0 ] && grep -q 'in sync — nothing to carry' '$case_dir/run.log' && grep -q 'seeds not checked' '$case_dir/run.log' && grep -q 'skipped=1 refused=0' '$case_dir/run.log'"

# 53. The refusals a sync has apply to a seeds-only run too.
new_case; new_consumer c1; c="$case_dir/c1"; legacy "$c"
echo scratch > "$c/scratch.txt"
run "$c"
check "seeds-only, dirty tree: refused, nothing opened" \
  bash -c "grep -q 'the working tree is not clean' '$case_dir/run.log' && [ ! -e '$GH_SHIM_LOG/1.args' ]"
new_case; new_consumer c1; c="$case_dir/c1"; legacy "$c"
git -C "$c" branch chore/friday-seeds-v1.0.0
run "$c"
check "seeds-only, branch exists: refused, nothing opened" \
  bash -c "grep -qF \"branch 'chore/friday-seeds-v1.0.0' already exists\" '$case_dir/run.log' && [ ! -e '$GH_SHIM_LOG/1.args' ]"
new_case; new_consumer c1; c="$case_dir/c1"; legacy "$c"
git -C "$c" switch -q -c feature
run "$c"
check "seeds-only, not on main: refused, nothing opened" \
  bash -c "grep -qF \"on 'feature', not main\" '$case_dir/run.log' && [ ! -e '$GH_SHIM_LOG/1.args' ]"
# --- round 2 of the review of #117 --------------------------------------------

# 54. The lock cannot be written (here: staging it fails): everything this run
#     wrote is undone, as for the other refusals, and a rerun is not turned away.
new_case; new_consumer c1; c="$case_dir/c1"; legacy "$c"
bump "$(m1 1)" a; release v1.1.0
real_git=$(command -v git); mkdir "$case_dir/gitshim"
cat > "$case_dir/gitshim/git" <<EOF
#!/bin/sh
case " \$* " in *" add -- .friday-lock.json "*) exit 1 ;; esac
exec "$real_git" "\$@"
EOF
chmod +x "$case_dir/gitshim/git"
PATH="$case_dir/gitshim:$shim:$PATH" bash "$kit/bin/friday-propagate" "$c" > "$case_dir/run.log" 2>&1; rc=$?
check "lock write fails: refused, saying it is back on main" \
  bash -c "[ $rc != 0 ] && grep -q 'could not write the lock' '$case_dir/run.log' && grep -q 'back on main' '$case_dir/run.log'"
check "lock write fails: nothing opened, no sync branch, on main" nothing_opened "$c"
check "lock write fails: the tree is clean and holds no seed" \
  bash -c "[ -z \"\$(git -C '$c' status --porcelain)\" ] && [ ! -e '$c/.agents/auto-merge' ]"
run "$c"
check "lock write fails: a rerun is not refused, and opens the pull request" \
  bash -c "! grep -q 'not main' '$case_dir/run.log' && [ -e '$GH_SHIM_LOG/1.args' ] && git -C '$c' cat-file -e 'chore/sync-managed-core-v1.1.0:.agents/auto-merge'"

# 55. A parent directory that becomes a link after the branch is made: found by
#     the look before the write, not only a file at the seed path itself.
new_case; new_consumer c1; c="$case_dir/c1"; legacy "$c"; mkdir "$case_dir/outside"
bump "$(m1 1)" a; release v1.1.0
cat > "$c/.git/hooks/post-checkout" <<EOF
#!/bin/sh
case "\$(git symbolic-ref --short -q HEAD)" in chore/sync-managed-core-*)
  [ -e "$case_dir/made" ] || { touch "$case_dir/made"; ln -s "$case_dir/outside" .codex; } ;;
esac
EOF
chmod +x "$c/.git/hooks/post-checkout"
run "$c"
check "parent made a link late: refused as changed after the check" refused_saying 'changed in the consumer after it was checked'
check "parent made a link late: nothing was written through it" bash -c "[ -z \"\$(ls -A '$case_dir/outside')\" ]"
check "parent made a link late: nothing opened, no branch left" nothing_opened "$c"

# 56. Local main tracks a seed path that the pull removes: it is not in the way.
new_case; new_consumer c1; c="$case_dir/c1"
mkdir -p "$c/.agents"; echo mine > "$c/.agents/auto-merge"; push_main "$c" "chore: a file at a seed path"; legacy "$c"
git clone -q "$c.git" "$case_dir/elsewhere"
git -C "$case_dir/elsewhere" rm -q .agents/auto-merge
gq -C "$case_dir/elsewhere" commit -qm "chore: remove it" && gq -C "$case_dir/elsewhere" push -q origin main
run "$c"
check "tracked at a seed path the pull removes: offered, not refused" \
  bash -c "! grep -q REFUSED '$case_dir/run.log' && git -C '$c' show 'chore/friday-seeds-v1.0.0:.agents/auto-merge' | cmp -s - '$kit/payload/.agents/auto-merge'"

# 57. A fetch that succeeds but leaves origin/main unresolved says why.
new_case; new_consumer c1; c="$case_dir/c1"
bump "$(m1 1)" a; release v1.1.0
real_git=$(command -v git); mkdir "$case_dir/gitshim"
cat > "$case_dir/gitshim/git" <<EOF
#!/bin/sh
case "\$*" in *"refs/remotes/origin/main^{commit}"*) exit 1 ;; esac
exec "$real_git" "\$@"
EOF
chmod +x "$case_dir/gitshim/git"
PATH="$case_dir/gitshim:$shim:$PATH" bash "$kit/bin/friday-propagate" "$c" > "$case_dir/run.log" 2>&1
check "origin/main unresolved: refused with a reason, not an empty tail" \
  bash -c "grep -q 'to decide which seeds to offer: origin/main does not resolve' '$case_dir/run.log'"

# 58. A consumer shaped like v1.8.0: the model table was a seed then. Its lock
#     lists the table in `seeds_offered` and not in `managed_core`, and the
#     release being carried makes it managed core with new content.
table=.agents/model-routing.md
table_was_a_seed() { # a kit whose first release (v1.1.0) holds the table as a seed, a consumer that took it
  new_case
  sed -i.orig "s|^$table\$|!$table|" "$kit/bin/managed-core.txt"
  gq -C "$kit" commit -qam "payload: the model table is a seed"; release v1.1.0
  new_consumer c1; c="$case_dir/c1"
  cp -p "$kit/payload/$table" "$c/$table"
  push_main "$c" "chore: take the model table seed"
  mv "$kit/bin/managed-core.txt.orig" "$kit/bin/managed-core.txt"
  printf '\n| new models |\n' >> "$kit/payload/$table"
  gq -C "$kit" commit -qam "payload: the model table joins the managed core"; release v1.2.0
}
table_was_a_seed
check "v1.8.0 shape: the lock lists the table as offered and not as managed" \
  bash -c "jq -e --arg f '$table' '(.seeds_offered | index(\$f)) and (.managed_core | has(\$f) | not)' '$c/.friday-lock.json' >/dev/null"
run "$c"
br="chore/sync-managed-core-v1.2.0"
check "unmodified older copy: carried, not refused" bash -c "! grep -q REFUSED '$case_dir/run.log' && [ -e '$GH_SHIM_LOG/1.args' ]"
check "unmodified older copy: the branch holds the release's table" \
  bash -c "git -C '$c' show '$br:$table' | cmp -s - '$kit/payload/$table'"
check "unmodified older copy: the lock records the table" \
  bash -c "git -C '$c' show '$br:.friday-lock.json' | jq -e --arg f '$table' '.managed_core | has(\$f)' >/dev/null"
git -C "$c" checkout -q "$br"
check "unmodified older copy: the branch reads in sync" bash -c "bash '$kit/bin/friday-lock' check '$c' | grep -q '^status: in sync'"
git -C "$c" checkout -q main
check "unmodified older copy: the body does not list the table as a seed never overwritten" \
  bash -c "! grep -qF 'Seeds that moved' '$GH_SHIM_LOG/1.args' && ! grep -q 'never overwrites' '$GH_SHIM_LOG/1.args'"
check "unmodified older copy: the body says the table was replaced over an unmodified copy" \
  bash -c "grep -qF 'This pull request replaces it with the release' '$GH_SHIM_LOG/1.args' && grep -qF '$table' '$GH_SHIM_LOG/1.args'"
check "unmodified older copy: the consumer is back on main, table untouched there" \
  bash -c "[ \"\$(git -C '$c' branch --show-current)\" = main ] && ! grep -q 'new models' '$c/$table'"

# The same, with the copy edited: refused with the file named, left as it is.
table_was_a_seed
printf '| our own row |\n' >> "$c/$table"; push_main "$c" "docs: our own model row"
run "$c"
check "edited copy: refused, the file named" refused_saying "joined the managed core, and this repository has its own version: $table"
check "edited copy: the refusal says what to do by hand" \
  bash -c "grep -q 'model-routing.local.md' '$case_dir/run.log' && grep -q 'replace the file' '$case_dir/run.log' && grep -q 'run friday-propagate again' '$case_dir/run.log'"
check "edited copy: the edit is still there" grep -q 'our own row' "$c/$table"
check "edited copy: nothing opened, no branch left" nothing_opened "$c"

# A lock whose release this checkout cannot read proves nothing about the copy.
table_was_a_seed
edit_lock "$c" '.friday.commit = "0000000000000000000000000000000000000000" | .friday.tag = null'
push_main "$c" "chore: a lock naming a release nobody can read"
run "$c"
check "unreadable release: refused, the file named" refused_saying "joined the managed core, and this repository has its own version: $table"
check "unreadable release: the reason is said" grep -q 'cannot be read here' "$case_dir/run.log"
check "unreadable release: the table is untouched, nothing opened" \
  bash -c "! grep -q 'new models' '$c/$table' && [ ! -e '$GH_SHIM_LOG/1.args' ] && [ -z \"\$(git -C '$c' branch --list 'chore/*')\" ]"

# An edit that reaches the consumer's main between the check and the pull is
# not carried over: the copy was proven unmodified before the pull, not after.
table_was_a_seed
git clone -q "$c.git" "$case_dir/elsewhere"
printf '| edited on the remote |\n' >> "$case_dir/elsewhere/$table"
gq -C "$case_dir/elsewhere" commit -qam "docs: edit the table on the remote" && gq -C "$case_dir/elsewhere" push -q origin main
run "$c"
check "edited by the pull: refused after the pull" grep -q "after pulling main" "$case_dir/run.log"
check "edited by the pull: nothing opened, the remote's edit is kept" \
  bash -c "[ ! -e '$GH_SHIM_LOG/1.args' ] && git -C '$c.git' show main:$table | grep -q 'edited on the remote'"

# 59. After the pull, a joined file is judged again. A clone that is behind may
#     not hold a file the consumer's origin has gained of its own; the pull brings
#     it in, and it must not be overwritten.
own_copy_arrives_by_the_pull() { # <file>: absent from the clone, the consumer's own on origin/main
  c="$case_dir/c1"
  git -C "$c" rm -q "$1" && jq --arg f "$1" 'del(.managed_core[$f])' "$c/.friday-lock.json" > "$c/.lock.tmp" && mv "$c/.lock.tmp" "$c/.friday-lock.json"
  gq -C "$c" commit -qam "chore: this clone does not hold $1" && gq -C "$c" push -q origin main
  git clone -q "$c.git" "$case_dir/elsewhere"
  mkdir -p "$case_dir/elsewhere/$(dirname "$1")"; printf 'the consumer own copy\n' > "$case_dir/elsewhere/$1"
  gq -C "$case_dir/elsewhere" add -A && gq -C "$case_dir/elsewhere" commit -qm "docs: our own $1" && gq -C "$case_dir/elsewhere" push -q origin main
  run "$c"
}
pull_brought_own_copy_kept() { # <file>
  check "pull brings an own $1: refused after the pull" \
    refused_saying "after pulling main: joined the managed core, and this repository has its own version: $1"
  check "pull brings an own $1: nothing opened, back on main, no branch left" nothing_opened "$c"
  check "pull brings an own $1: the consumer's copy is untouched" \
    bash -c "[ \"\$(cat '$c/$1')\" = 'the consumer own copy' ] && [ -z \"\$(git -C '$c' status --porcelain)\" ]"
}
table_was_a_seed; own_copy_arrives_by_the_pull "$table"; pull_brought_own_copy_kept "$table"
new_case; new_consumer c1; own_copy_arrives_by_the_pull .github/workflows/secret-scan.yml
pull_brought_own_copy_kept .github/workflows/secret-scan.yml

# 60. A link at the path, dangling or not, and a copy Git does not track, are
#     refused with the reason, whatever the bytes behind them are.
table_was_a_seed
git -C "$c" mv "$table" "$table.real" && ln -s model-routing.md.real "$c/$table" && git -C "$c" add "$table"
gq -C "$c" commit -qm "chore: the table is a link" && gq -C "$c" push -q origin main
run "$c"
check "link to an unmodified copy: refused, the reason said" refused_saying "$table (it is a link)"
check "link to an unmodified copy: the link is kept, nothing opened" \
  bash -c "[ -L '$c/$table' ] && [ ! -e '$GH_SHIM_LOG/1.args' ]"
table_was_a_seed
git -C "$c" rm -q "$table" && ln -s nowhere "$c/$table" && git -C "$c" add "$table"
gq -C "$c" commit -qm "chore: the table is a dangling link" && gq -C "$c" push -q origin main
run "$c"
check "dangling link: refused, the reason said" refused_saying "$table (it is a link)"
check "dangling link: the link is kept, nothing opened" \
  bash -c "[ -L '$c/$table' ] && [ ! -e '$GH_SHIM_LOG/1.args' ]"
table_was_a_seed
git -C "$c" rm -q --cached "$table" && printf '%s\n' "$table" >> "$c/.gitignore"
gq -C "$c" commit -qam "chore: ignore the table" && gq -C "$c" push -q origin main
run "$c"
check "ignored copy: refused, the reason said" refused_saying "$table (Git does not track it"
check "ignored copy: the copy is kept, nothing opened" \
  bash -c "[ -f '$c/$table' ] && ! grep -q 'new models' '$c/$table' && [ ! -e '$GH_SHIM_LOG/1.args' ]"


# What gh says on standard error stays apart from its answer (#180).
new_case; new_consumer c1; c="$case_dir/c1"
bump "$(m1 1)" v2; release v1.1.0
export GH_SHIM_HINT=1
run "$c"
check "gh hint: the pull request's URL is reported, not the hint" \
  grep -qx '  opened https://example.invalid/pull/1' "$case_dir/run.log"
PATH="$shim:$PATH" bash "$kit/bin/friday-propagate" --status "$c" > "$case_dir/run.log" 2>&1
check "gh hint: the status table holds the pull request and no hint" \
  bash -c "grep -q 'https://example.invalid/pull/2' '$case_dir/run.log' && ! grep -q -e 'hint:' -e 'gh event' '$case_dir/run.log'"
new_case; new_consumer c1; c="$case_dir/c1"
bump "$(m1 1)" v2; release v1.1.0
export GH_SHIM_FAIL=1
run "$c"
check "gh failure: what gh said is shown" grep -q 'gh: the stand-in refused' "$case_dir/run.log"
unset GH_SHIM_HINT GH_SHIM_FAIL

echo
if [ "$fails" -gt 0 ]; then echo "$fails of $total failed"; exit 1; fi
echo "all $total passed"
