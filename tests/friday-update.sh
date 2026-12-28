#!/usr/bin/env bash
# Cases for payload/.agents/bin/friday-check and friday-sync.
#
# A scratch Friday (bin/, payload/ and a changelog in a Git repository of its
# own, with a bare origin the scripts clone) and scratch consumers, each with a
# local bare origin, run the real scripts. A stand-in `gh` on PATH records each
# pull request instead of opening one. Nothing talks to GitHub.
# Sandboxes are left in place under the printed directory.
set -uo pipefail
[ "$#" -le 1 ] || { echo "usage: $0 [retained-output-directory]" >&2; exit 2; }

source_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
. "$source_root/tests/lib/sandbox.sh"
make_sandbox "${1:-${TMPDIR:-/tmp}}" friday-update-test
root=$(cd "$sandbox" && pwd -P)
echo "sandboxes: $root"

fails=0
total=0
ok()   { total=$((total + 1)); echo "ok   $1"; }
fail() { total=$((total + 1)); echo "FAIL $1"; fails=$((fails + 1)); }
check() { local name=$1; shift; if "$@"; then ok "$name"; else fail "$name"; fi; }
has() { grep -Fq -- "$2" "$1"; }
lacks() { ! grep -Fq -- "$2" "$1"; }

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
unset FRIDAY_PRODUCER FRIDAY_TREE FRIDAY_RELEASE FRIDAY_KIT_ROOT FRIDAY_URL

# The scripts' temporary directories go here, so that a leftover is seen.
scratch="$root/tmp"
mkdir -p "$scratch"

shim="$root/shim"
mkdir -p "$shim"
cat > "$shim/gh" <<'EOF'
#!/usr/bin/env bash
log=${GH_SHIM_LOG:?}
mkdir -p "$log"
[ "${1:-} ${2:-}" != "pr list" ] || exit 0
n=$(( $(ls "$log" | wc -l) + 1 ))
printf '%s\n' "$@" > "$log/$n.args"
if [ -n "${GH_SHIM_HANG:-}" ]; then touch "$GH_SHIM_HANG"; sleep 20; fi
echo "https://example.invalid/pull/$n"
EOF
chmod +x "$shim/gh"

n=0
new_case() {
  n=$((n + 1)); case_dir="$root/$n"; kit="$case_dir/kit"
  mkdir -p "$kit/bin" "$kit/docs/changelog"
  cp "$source_root/bin/friday-propagate" "$source_root/bin/friday-lock" \
    "$source_root/bin/managed-core.txt" "$kit/bin/"
  cp -R "$source_root/payload" "$kit/payload"
  printf '# v1\n\n## v1.0.0 (2026-01-01)\n\nThe first release.\n' > "$kit/docs/changelog/v1.md"
  git init -q -b main "$kit" && git -C "$kit" add -A && git -C "$kit" commit -q -m "payload v1"
  git init -q --bare -b main "$kit.git"
  git -C "$kit" remote add origin "$kit.git"
  git -C "$kit" tag -a v1.0.0 -m "release v1.0.0"
  git -C "$kit" push -q origin main refs/tags/v1.0.0
  export GH_SHIM_LOG="$case_dir/gh"
  c="$case_dir/c"
}
# A release that changes one managed file and one seed, with its changelog
# entry and its Seed changes section.
release() { # <tag> <managed file>
  printf '\n# changed in %s\n' "$1" >> "$kit/payload/$2"
  printf '\n# changed in %s\n' "$1" >> "$kit/payload/AGENTS.md"
  { printf '# v1\n\n## %s (2026-01-02)\n\nNotes of %s.\n\n### Seed changes\n\n- **Capability:** capability-of-%s\n\n' "$1" "$1" "$1"
    sed 1,2d "$kit/docs/changelog/v1.md"; } > "$kit/next" && mv "$kit/next" "$kit/docs/changelog/v1.md"
  git -C "$kit" commit -qam "payload: $1" && git -C "$kit" tag -a "$1" -m "release $1" \
    && git -C "$kit" push -q origin main "refs/tags/$1"
}
managed() { grep -v -e '^#' -e '^!' -e '^[[:space:]]*$' "$kit/bin/managed-core.txt"; }
# A consumer at the kit's current payload, seeds and all, with a bare origin.
new_consumer() {
  git init -q --bare -b main "$c.git"
  git init -q -b main "$c"
  cp -R "$kit/payload/." "$c/"
  bash "$kit/bin/friday-lock" write "$c" >/dev/null
  git -C "$c" add -A -f && git -C "$c" commit -q -m "chore: adopt" \
    && git -C "$c" remote add origin "$c.git" && git -C "$c" push -q -u origin main
}
commit_consumer() { git -C "$c" add -A && git -C "$c" commit -q -m "$1" && git -C "$c" push -q origin main; }

# run <check|sync> [args]: from a directory inside the consumer, as a person would.
run() {
  local what=$1; shift
  (cd "$c/.agents" && TMPDIR="$scratch" FRIDAY_URL="${url:-$kit.git}" PATH="$shim:$PATH" \
    bash "$c/.agents/bin/friday-$what" "$@") > "$case_dir/$what.log" 2>&1
  status=$?
}
leftovers() { find "$scratch" -maxdepth 1 -name 'friday-update.*' | wc -l | tr -d ' '; }
prs() { find "$GH_SHIM_LOG" -name '*.args' 2>/dev/null | wc -l | tr -d ' '; }
log_is() { # <check|sync> <exit status> <text>
  [ "$status" = "$2" ] && has "$case_dir/$1.log" "$3"
}

# --- behind by one and by two releases, with a seed to offer ------------------
for behind in 1 2; do
  new_case; new_consumer
  first=$(managed | sed -n 1p); second=$(managed | sed -n 3p)
  rm "$c/.gitleaks.toml"
  jq '.seeds_offered -= [".gitleaks.toml"]' "$c/.friday-lock.json" > "$case_dir/lock" && cp "$case_dir/lock" "$c/.friday-lock.json"
  commit_consumer "chore: without the gitleaks seed"
  release v1.1.0 "$first"; target=v1.1.0
  if [ "$behind" = 2 ]; then release v1.2.0 "$second"; target=v1.2.0; fi

  run check
  check "behind $behind: check exits 1 and says behind" log_is check 1 "State:                  behind"
  check "behind $behind: check ends with the sync command" \
    test "$(tail -1 "$case_dir/check.log")" = "To take it:  .agents/bin/friday-sync --to $target"
  check "behind $behind: check names the changelog of each release" \
    bash -c "grep -q capability-of-v1.1.0 '$case_dir/check.log' && { [ $behind = 1 ] || grep -q capability-of-v1.2.0 '$case_dir/check.log'; }"
  check "behind $behind: the release already taken is not listed" lacks "$case_dir/check.log" "The first release."
  listed=$({ sed -n -E 's/^  (added|changed) ([^ ]*) .*/\2/p' "$case_dir/check.log"
             sed -n '/^Seeds it would be offered:/,/^$/p' "$case_dir/check.log" | sed -n 's/^  //p'; } | sort -u)

  run sync
  check "behind $behind: sync succeeds" test "$status" = 0
  check "behind $behind: sync opens one pull request" test "$(prs)" = 1
  carried=$(git -C "$c" diff --name-only "main...chore/sync-managed-core-$target" | grep -vx .friday-lock.json | sort)
  check "behind $behind: check listed exactly the files sync carries" test "$listed" = "$carried"
  notes=$(grep -o 'capability-of-v[0-9.]*' "$GH_SHIM_LOG/1.args" | sort -u)
  check "behind $behind: check listed exactly the Seed changes sync carries" \
    test "$(grep -o 'capability-of-v[0-9.]*' "$case_dir/check.log" | sort -u)" = "$notes"
  check "behind $behind: sync never merges or arms auto-merge" \
    bash -c "! grep -h -x -e merge -e --auto '$GH_SHIM_LOG'/*.args"
  check "behind $behind: sync says what it is about to do" log_is sync 0 "Compared with:          $target"
  check "behind $behind: the consumer is back on main" test "$(git -C "$c" branch --show-current)" = main
  check "behind $behind: no temporary directory is left" test "$(leftovers)" = 0
done

# --- check changes nothing ----------------------------------------------------
new_case; new_consumer
release v1.1.0 "$(managed | sed -n 1p)"
for tree in clean dirty; do
  [ "$tree" = clean ] || { echo edit >> "$c/$(managed | sed -n 3p)"; echo new > "$c/untracked"; }
  refs=$(git -C "$c" for-each-ref; git -C "$c" symbolic-ref HEAD)
  touch "$case_dir/marker"; sleep 1
  # A file whose time alone differs from the index would tempt `git status`
  # into rewriting it, so none of the scripts may run that.
  touch -t 202601010000 "$c/$(managed | sed -n 2p)"; touch -r "$case_dir/marker" "$c/$(managed | sed -n 2p)"
  run check --diff
  check "unchanged ($tree): no file of the consumer or its .git is newer" \
    test -z "$(find "$c" -newer "$case_dir/marker" -print)"
  check "unchanged ($tree): refs" test "$refs" = "$(git -C "$c" for-each-ref; git -C "$c" symbolic-ref HEAD)"
  check "unchanged ($tree): no FETCH_HEAD" test ! -e "$c/.git/FETCH_HEAD"
done
check "check --diff prints the diff" log_is check 1 "+# changed in v1.1.0"

# --- every state ---------------------------------------------------------------
new_case; new_consumer
run check
check "in sync: exit 0" log_is check 0 "State:                  in sync"
check "in sync: nothing is to be done" log_is check 0 "Nothing is to be done."
run sync
check "in sync: sync opens nothing" test "$status,$(prs)" = 0,0

file=$(managed | sed -n 1p)
echo local >> "$c/$file"; commit_consumer "docs: a local edit"
run check
check "drifted: exit 1, the file named" log_is check 1 "State:                  drifted"
check "drifted: the local edit is listed" bash -c "grep -A1 '^Local edits' '$case_dir/check.log' | grep -Fq '$file'"
run sync
check "drifted: sync refuses with the reason" log_is sync 1 "DRIFTED"
check "drifted: no pull request" test "$(prs)" = 0

new_case; new_consumer
release v1.1.0 "$(managed | sed -n 1p)"
run sync
git -C "$c" switch -q main
check "existing branch: the first sync opens one" test "$status,$(prs)" = 0,1
run sync
check "existing branch: refused with the reason" log_is sync 1 "already exists"
check "existing branch: no second pull request" test "$(prs)" = 1
git -C "$c" merge -q "chore/sync-managed-core-v1.1.0" && git -C "$c" push -q origin main
run check --to v1.0.0
check "older: check says so and exits 1" log_is check 1 "State:                  older"
check "older: nothing is to be done" log_is check 1 "friday-sync does not go back"
run sync --to v1.0.0
check "older: sync refuses" log_is sync 1 "refused: v1.0.0 is older"
check "older: no pull request" test "$(prs)" = 1
run check --to v9.9.9
check "no such tag: exit 2" log_is check 2 "no such release tag: v9.9.9"
run sync --to v9.9.9
check "no such tag: sync exits 2" test "$status" = 2
url="$case_dir/nowhere" run check
check "no network: exit 2" log_is check 2 "cannot clone Friday"
check "no network: never reads as in sync" lacks "$case_dir/check.log" "State:"
echo x > "$c/dirt"; release v1.2.0 "$(managed | sed -n 3p)"
run sync
check "dirty tree: refused with the reason" log_is sync 1 "working tree is not clean"
rm "$c/dirt"
check "failures: no temporary directory is left" test "$(leftovers)" = 0

# A tool that is missing is named.
mkdir -p "$case_dir/nojq"
for tool in bash git sed awk sort mktemp cmp rm cat mkdir dirname grep tail; do
  ln -s "$(command -v "$tool")" "$case_dir/nojq/$tool"
done
(cd "$c" && PATH="$case_dir/nojq" FRIDAY_URL="$kit.git" bash .agents/bin/friday-check) > "$case_dir/check.log" 2>&1
status=$?
check "missing tool: exit 2, the tool named" log_is check 2 "'jq' is required"
ln -s "$(command -v jq)" "$case_dir/nojq/jq"
(cd "$c" && PATH="$case_dir/nojq" FRIDAY_URL="$kit.git" bash .agents/bin/friday-sync) > "$case_dir/sync.log" 2>&1
status=$?
check "missing gh: exit 2, gh named" log_is sync 2 "'gh' is required"

echo '{"friday":{"repo":"owner/kit","tag":"v1.0.0"},"managed_core":{}}' > "$c/.friday-lock.json"
run check
check "empty managed core: exit 2" log_is check 2 "cannot judge this repository"
check "empty managed core: never reads as in sync" lacks "$case_dir/check.log" "State:"

rm "$c/.friday-lock.json"
run check
check "no lock: exit 2" log_is check 2 "no .friday-lock.json"

# --- a file that joins the managed core where the consumer has one -------------
# The kit ships extra.md before it is managed, as a seed that becomes managed.
joined=joined.md
for copy in unmodified edited untracked link; do
  new_case
  echo "as shipped" > "$kit/payload/$joined"
  echo "!$joined" >> "$kit/bin/managed-core.txt"
  git -C "$kit" add -A && git -C "$kit" commit -qm "payload: ship $joined"
  new_consumer
  case "$copy" in
    edited) echo "my own" > "$c/$joined"; commit_consumer "docs: my own $joined" ;;
    untracked) git -C "$c" rm -q --cached "$joined"; echo "my own" > "$c/$joined"
      git -C "$c" commit -qm "chore: untrack" && git -C "$c" push -q origin main
      echo "/$joined" >> "$c/.git/info/exclude" ;;
    link) echo "as released" > "$c/target.md"; rm "$c/$joined"; ln -s target.md "$c/$joined"
      commit_consumer "chore: a link" ;;
  esac
  { grep -vx "!$joined" "$kit/bin/managed-core.txt"; echo "$joined"; } > "$kit/next" \
    && mv "$kit/next" "$kit/bin/managed-core.txt"
  echo "as released" > "$kit/payload/$joined"
  release v1.1.0 "$(managed | sed -n 1p)"
  run check
  cp "$case_dir/check.log" "$case_dir/check.first"
  run sync
  if [ "$copy" = unmodified ]; then
    check "joined, $copy: check offers the sync" \
      test "$(tail -1 "$case_dir/check.first")" = "To take it:  .agents/bin/friday-sync --to v1.1.0"
    check "joined, $copy: sync carries it" test "$status,$(prs)" = 0,1
    check "joined, $copy: with the release's content" \
      test "$(git -C "$c" show "chore/sync-managed-core-v1.1.0:$joined")" = "as released"
  else
    check "joined, $copy: check names the file as refused" \
      bash -c "sed -n '/^Joined the managed core/,/^\$/p' '$case_dir/check.first' | grep -q '^  $joined ('"
    check "joined, $copy: check asks to reconcile first" \
      test "$(tail -1 "$case_dir/check.first")" = "Reconcile what is named above first, then:  .agents/bin/friday-sync --to v1.1.0"
    check "joined, $copy: sync refuses it" log_is sync 1 "REFUSED — joined the managed core"
    check "joined, $copy: no pull request" test "$(prs)" = 0
  fi
done

# --- a named release, and an older one that holds the same files ----------------
new_case; new_consumer
release v1.1.0 "$(managed | sed -n 1p)"; release v1.2.0 "$(managed | sed -n 3p)"
run check --to v1.1.0
check "named: check compares with it" log_is check 1 "Compared with:          v1.1.0"
# main now holds another friday-propagate than the tags do.
{ sed -n 1p "$kit/bin/friday-propagate"; echo 'echo THE-TOOL-ON-MAIN; exit 9'
  sed 1d "$kit/bin/friday-propagate"; } > "$kit/next" && mv "$kit/next" "$kit/bin/friday-propagate"
git -C "$kit" commit -qam "bin: a newer tool" && git -C "$kit" push -q origin main
run sync --to v1.1.0
check "named: sync carries that release" git -C "$c" rev-parse -q --verify refs/heads/chore/sync-managed-core-v1.1.0
check "named: with that release's friday-propagate, not main's" \
  bash -c "[ $status = 0 ] && ! grep -q THE-TOOL-ON-MAIN '$case_dir/sync.log'"

# --- a Git configuration that names the clone's remote otherwise ----------------
new_case; new_consumer
release v1.1.0 "$(managed | sed -n 1p)"
printf '[clone]\n\tdefaultRemoteName = upstream\n' > "$case_dir/gitconfig"
GIT_CONFIG_GLOBAL="$case_dir/gitconfig" run sync
check "clone.defaultRemoteName: sync still opens its pull request" test "$status,$(prs)" = 0,1

new_case; new_consumer
echo note >> "$kit/docs/changelog/v1.md"; git -C "$kit" commit -qam "docs: a note" \
  && git -C "$kit" tag -a v1.0.1 -m v1.0.1 && git -C "$kit" push -q origin main refs/tags/v1.0.1
jq '.friday.tag = "v1.0.1"' "$c/.friday-lock.json" > "$case_dir/lock" && cp "$case_dir/lock" "$c/.friday-lock.json"
commit_consumer "chore: on v1.0.1"
run check --to v1.0.0
check "older with the same files: check says older" log_is check 1 "State:                  older"
run sync --to v1.0.0
check "older with the same files: sync refuses" log_is sync 1 "refused: v1.0.0 is older"

# --- an interrupt ---------------------------------------------------------------
new_case; new_consumer
release v1.1.0 "$(managed | sed -n 1p)"
set -m
(cd "$c" && TMPDIR="$scratch" FRIDAY_URL="$kit.git" PATH="$shim:$PATH" GH_SHIM_HANG="$case_dir/hanging" \
  exec bash .agents/bin/friday-sync) > "$case_dir/sync.log" 2>&1 &
pid=$!
set +m
for _ in $(seq 1 100); do [ -e "$case_dir/hanging" ] && break; sleep 0.2; done
check "interrupt: the sync was inside gh, its temporary directory present" \
  bash -c "[ -e '$case_dir/hanging' ] && [ $(leftovers) -ge 1 ]"
kill -TERM -- "-$pid" 2>/dev/null
wait "$pid"; status=$?
check "interrupt: it did not succeed" test "$status" != 0
check "interrupt: no temporary directory is left" test "$(leftovers)" = 0

# --- a consumer of the removed weekly check --------------------------------------
new_case; new_consumer
mkdir -p "$c/.github/workflows"
echo "name: Friday behind" > "$c/.github/workflows/friday-behind.yml"
jq '.seeds_offered += [".github/workflows/friday-behind.yml"]' "$c/.friday-lock.json" > "$case_dir/lock" \
  && cp "$case_dir/lock" "$c/.friday-lock.json"
commit_consumer "chore: as an older install left it"
release v1.1.0 "$(managed | sed -n 1p)"
run check
check "old seed: check works" log_is check 1 "State:                  behind"
check "old seed: check does not list it" lacks "$case_dir/check.log" "friday-behind"
PATH="$shim:$PATH" bash "$kit/bin/friday-propagate" --status "$c" > "$case_dir/status.log" 2>&1
status=$?
check "old seed: status works" log_is status 3 "behind"
run sync
check "old seed: sync works" test "$status,$(prs)" = 0,1
check "old seed: the consumer's file is left alone" test -f "$c/.github/workflows/friday-behind.yml"
check "old seed: the lock still lists it" bash -c \
  "git -C '$c' show chore/sync-managed-core-v1.1.0:.friday-lock.json | jq -e '.seeds_offered | index(\".github/workflows/friday-behind.yml\")' >/dev/null"

# --- installed, not committed yet (#184) ---------------------------------------
new_case
git init -q -b main "$c"
cp -R "$kit/payload/." "$c/"
bash "$kit/bin/friday-lock" write "$c" >/dev/null
run check
check "no commit: exit 1, never reads as in sync" log_is check 1 "State:                  not committed yet"
check "no commit: no seed reads as missing" lacks "$case_dir/check.log" "Seeds it would be offered:"
check "no commit: says to commit first" log_is check 1 "Commit them first"
rm "$c/.gitleaks.toml"
jq '.seeds_offered = []' "$c/.friday-lock.json" > "$case_dir/lock" && cp "$case_dir/lock" "$c/.friday-lock.json"
run check
check "no commit: a seed that is not there is still listed" \
  test "$(sed -n '/^Seeds it would be offered:/,/^$/p' "$case_dir/check.log" | sed -n 's/^  //p')" = .gitleaks.toml
echo edit >> "$c/$(managed | sed -n 1p)"
run check
check "no commit: an edited managed file still reads drifted" log_is check 1 "State:                  drifted"
check "no commit: does not say to commit the drift" lacks "$case_dir/check.log" "Commit them first"

# --- commits, but no origin/main ------------------------------------------------
# There is no ref to read the seeds from, so the files here are read.
new_case
git init -q -b main "$c"
git -C "$c" commit -q --allow-empty -m "docs: a project of its own"
cp -R "$kit/payload/." "$c/"
bash "$kit/bin/friday-lock" write "$c" >/dev/null
run check
check "no origin: a seed that is here is not listed as missing" lacks "$case_dir/check.log" "Seeds it would be offered:"
check "no origin: in sync, exit 0" log_is check 0 "State:                  in sync"
check "no origin: says what it read" log_is check 0 "Note: there is no origin/main here"
rm "$c/.gitleaks.toml"
jq '.seeds_offered = []' "$c/.friday-lock.json" > "$case_dir/lock" && cp "$case_dir/lock" "$c/.friday-lock.json"
run check
check "no origin: a seed that is not here is still listed" \
  test "$(sed -n '/^Seeds it would be offered:/,/^$/p' "$case_dir/check.log" | sed -n 's/^  //p')" = .gitleaks.toml

echo ""
echo "$((total - fails))/$total passed"
[ "$fails" -eq 0 ]
