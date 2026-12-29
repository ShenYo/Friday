#!/usr/bin/env bash
# Tests for bin/release-tag: what a push to main releases, and what a release
# pull request may hold.
#
# Each case builds a scratch repository with a local bare origin, and runs the
# real script in it with a stand-in gh. Nothing reaches the network.
# RELEASE_TAG_UNDER_TEST=<path> runs another copy of the script, which is how a
# mutant is tried. Sandboxes are left in place under the printed directory.
set -uo pipefail
[ "$#" -le 1 ] || { echo "usage: $0 [retained-output-directory]" >&2; exit 2; }

source_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
. "$source_root/tests/lib/sandbox.sh"
make_sandbox "${1:-${TMPDIR:-/tmp}}" release-tag-test
root=$sandbox
echo "sandboxes: $root"

fails=0
total=0
ok()   { total=$((total + 1)); echo "ok   $1"; }
fail() { total=$((total + 1)); echo "FAIL $1"; fails=$((fails + 1)); }
check() { local name=$1; shift; if "$@"; then ok "$name"; else fail "$name"; fi; }
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_ALLOW_PROTOCOL=file
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid

# The stand-in gh keeps each Release as a file of its notes in $GH_STATE. Like
# the real one with --verify-tag, it refuses a tag that origin does not have.
# GH_FAIL=1 makes `release create` fail.
mkdir "$root/shim"
cat > "$root/shim/gh" <<'SHIM'
#!/usr/bin/env bash
[ "$1" = release ] || exit 64
case "$2" in
  view) [ -f "$GH_STATE/$3" ] ;;
  create)
    tag=$3; shift 3
    notes=""; verify=0
    while [ $# -gt 0 ]; do
      case "$1" in
        --notes-file) notes=$2; shift 2 ;;
        --title) shift 2 ;;
        --verify-tag) verify=1; shift ;;
        *) exit 64 ;;
      esac
    done
    [ "${GH_FAIL:-}" != 1 ] || exit 1
    [ "$verify" = 1 ] && git ls-remote --exit-code origin "refs/tags/$tag" >/dev/null || exit 1
    [ ! -f "$GH_STATE/$tag" ] || exit 1
    cp "$notes" "$GH_STATE/$tag" ;;
  *) exit 64 ;;
esac
SHIM
chmod +x "$root/shim/gh"
export PATH="$root/shim:$PATH"

# new_repo: a repository at v1.1.0, released, with an empty Unreleased entry.
n=0
new_repo() {
  n=$((n + 1)); r="$root/$n"; o="$root/$n.git"
  export GH_STATE="$root/$n.gh"
  mkdir -p "$r/bin" "$r/docs/changelog" "$GH_STATE"
  cp "${RELEASE_TAG_UNDER_TEST:-$source_root/bin/release-tag}" "$r/bin/release-tag"
  printf '# v1\n\n## Unreleased\n\n## v1.1.0 (2026-01-01)\n\n- first.\n' > "$r/docs/changelog/v1.md"
  git init -q --bare -b main "$o"
  git init -q -b main "$r" && git -C "$r" remote add origin "$o" && commit first \
    && git -C "$r" tag -a v1.1.0 -m v1.1.0 && git -C "$r" push -q origin main v1.1.0
}
commit() { git -C "$r" add -A && git -C "$r" commit -q -m "$1"; }
# release <version> [date] [entry]: put a release heading under Unreleased's
# place, and commit.
release() {
  local f="$r/docs/changelog/v1.md" rest
  rest=$(sed -n '/^## v/,$p' "$f")
  printf '# v1\n\n## %s (%s)\n\n%s\n\n%s\n' "$1" "${2:-2026-02-01}" "${3:-- a change in $1.}" "$rest" > "$f"
  commit "docs: release $1"
}
# heading <line>: replace `## Unreleased` with another line, and commit.
heading() {
  sed -i.bak "s/^## Unreleased\$/$1/" "$r/docs/changelog/v1.md"; rm "$r/docs/changelog/v1.md.bak"
  commit "docs: heading"
}
other() { printf '%s\n' "$1" >> "$r/code.sh"; commit "feat: $1"; }
publish() { bash "$r/bin/release-tag" publish "${1:-HEAD}" > "$root/out" 2>&1; rc=$?; }
checkpr() { bash "$r/bin/release-tag" check main > "$root/out" 2>&1; rc=$?; }
says() { grep -qF -- "$1" "$root/out"; }
exits() { [ "$rc" = "$1" ]; }
remote_tags() { git -C "$o" tag -l | tr '\n' ' '; }
tags_are() { [ "$(remote_tags)" = "$1 " ]; }
no_release() { [ -z "$(ls "$GH_STATE")" ]; }
tagged_at() { [ "$(git -C "$o" rev-parse "$1^{commit}")" = "$(git -C "$r" rev-parse "$2")" ]; }
annotated() { [ "$(git -C "$o" cat-file -t "refs/tags/$1")" = tag ]; }
# The tag's message, without the header of the tag object.
message() { git -C "$o" cat-file tag "$1" | sed '1,/^$/d'; }
same() { [ "$1" = "$2" ] || { printf '%s\n' "--- got" "$1" "--- want" "$2"; return 1; }; }

# 1. Unreleased on top: nothing.
new_repo; other one; publish
check "Unreleased publishes nothing" exits 0
check "... and says so" says "nothing to release"
check "... no tag, no Release" tags_are v1.1.0

# 2. A new release: an annotated tag, the entry as message and notes. The entry
#    keeps its `#` lines, and backticks, $() and quotes stay text.
new_repo
# shellcheck disable=SC2016
entry='Friday v1.2.0.

### Seed changes

# a line that starts with a hash
- run `touch pwned` and $(touch pwned) and "${HOME}" '\''quoted'\'' \n %s'
git -C "$r" tag -a v1.1.1-local -m "only here"; git -C "$r" config push.followTags true
release v1.2.0 2026-02-01 "$entry"; publish
check "a new release publishes" exits 0
check "... an annotated tag" annotated v1.2.0
check "... on the pushed commit" tagged_at v1.2.0 HEAD
check "... its message is the entry, # lines and shell text included" same "$(message v1.2.0)" "$entry"
check "... the Release has the same text" same "$(cat "$GH_STATE/v1.2.0")" "$entry"
check "... nothing in the entry was run" bash -c "[ -z \"\$(find '$r' . -maxdepth 1 -name pwned)\" ]"
check "... only that one tag is pushed" tags_are "v1.1.0 v1.2.0"
check "... a date other than today is noted" says "note: the heading says 2026-02-01"

new_repo; release v1.2.0 "$(TZ=Asia/Taipei date +%Y-%m-%d)"; publish
check "today's date gets no note" bash -c "[ $rc = 0 ] && ! grep -q 'note:' '$root/out'"

# 3. The next commit: the parent has the heading already.
new_repo; release v1.2.0; publish; other two; publish
check "a commit after the release has nothing to do" exits 0
check "... and says so, with no warning" bash -c "grep -q 'nothing to do' '$root/out' && ! grep -q '::warning::' '$root/out'"
sed -i.bak 's/2026-02-01/2026-02-02/' "$r/docs/changelog/v1.md"; rm "$r/docs/changelog/v1.md.bak"; commit "docs: correct the date"; publish
check "a corrected date is not a new release" bash -c "[ $rc = 0 ] && grep -q 'nothing to do' '$root/out'"

# 3b. A version the parent's changelog already had is not new, on top or not. The
#     run for v1.2.0 failed; one PR adds Unreleased, a later one removes it.
new_repo; release v1.2.0
sed -i.bak 's/^## v1.2.0 /## Unreleased\n\n&/' "$r/docs/changelog/v1.md"; rm "$r/docs/changelog/v1.md.bak"; commit "docs: add Unreleased"
sed -i.bak '/^## Unreleased$/,+1d' "$r/docs/changelog/v1.md"; rm "$r/docs/changelog/v1.md.bak"; other later; publish
check "a heading that comes back on top does not tag that commit" bash -c "[ $rc = 0 ] && [ '$(remote_tags)' = 'v1.1.0 ' ] && [ -z \"\$(ls '$GH_STATE')\" ]"
check "... and warns that the version has no tag" says "::warning::v1.2.0 has no tag on origin"
git -C "$r" tag -a v1.2.0 -m x HEAD~2; git -C "$r" push -q origin v1.2.0; publish
check "... with the tag there, the run is green and quiet" bash -c "[ $rc = 0 ] && ! grep -q '::warning::' '$root/out'"

# 4. The Release failed: run again.
new_repo; release v1.2.0; GH_FAIL=1 publish
check "a failed Release fails the run" exits 1
check "... with the tag already on origin" tagged_at v1.2.0 HEAD
object=$(git -C "$o" rev-parse refs/tags/v1.2.0)
publish
check "run again: it succeeds" exits 0
check "... makes the missing Release" same "$(cat "$GH_STATE/v1.2.0" 2>/dev/null)" "- a change in v1.2.0."
check "... and leaves the tag as it was" same "$(git -C "$o" rev-parse refs/tags/v1.2.0)" "$object"
publish
check "run once more: the Release is there, nothing to do" bash -c "[ $rc = 0 ] && grep -q 'there already' '$root/out'"

# 5. The tag exists somewhere else.
new_repo; git -C "$r" tag -a v1.2.0 -m elsewhere; git -C "$r" push -q origin v1.2.0; release v1.2.0
object=$(git -C "$o" rev-parse refs/tags/v1.2.0); publish
check "a tag at another commit fails" bash -c "[ $rc = 1 ] && grep -q 'Nothing was changed' '$root/out'"
check "... the tag is not moved" same "$(git -C "$o" rev-parse refs/tags/v1.2.0)" "$object"
check "... and no Release" no_release

new_repo; release v1.2.0; git -C "$r" tag v1.2.0; git -C "$r" push -q origin v1.2.0; publish
check "a lightweight tag on this commit is refused" bash -c "[ $rc = 1 ] && grep -q 'not annotated' '$root/out'"

# 6. Not higher than every release tag on origin.
new_repo; git -C "$r" tag -a v1.10.0 -m x; git -C "$r" push -q origin v1.10.0; release v1.9.0; publish
check "a version below a release on origin fails" bash -c "[ $rc = 1 ] && grep -qF 'not higher than the release v1.10.0' '$root/out'"
check "... and publishes nothing" tags_are "v1.1.0 v1.10.0"
check "... no Release" no_release

# 7. Other headings publish nothing.
for bad in '## v1.2.0' '## 1.2.0 (2026-02-01)' '## v1.2.0-rc1 (2026-02-01)' '## v1.2.0 (2026-13-01)' '## v1.02.0 (2026-02-01)' '## Notes'; do
  new_repo; heading "$bad"; publish
  check "'$bad' fails and publishes nothing" bash -c "[ $rc = 1 ] && [ '$(remote_tags)' = 'v1.1.0 ' ] && [ -z \"\$(ls '$GH_STATE')\" ]"
done
new_repo; release v1.2.0 2026-02-01 " "; publish
check "an empty entry fails" bash -c "[ $rc = 1 ] && grep -q 'is empty' '$root/out'"

# 8. The newest major's file is the one read, by number.
new_repo
printf '# v2\n\n## v2.0.0 (2026-02-01)\n\n- two.\n' > "$r/docs/changelog/v2.md"
printf '# v10\n\n## v10.0.0 (2026-02-01)\n\n- ten.\n' > "$r/docs/changelog/v10.md"; commit "docs: majors"; publish
check "the highest vN.md is read" bash -c "[ $rc = 0 ] && [ '$(remote_tags)' = 'v1.1.0 v10.0.0 ' ]"

# 9. The commit is read, not the working tree.
new_repo; release v1.2.0; echo '## broken' > "$r/docs/changelog/v1.md"; publish
check "an uncommitted edit changes nothing" bash -c "[ $rc = 0 ] && [ '$(remote_tags)' = 'v1.1.0 v1.2.0 ' ]"

# 10. Two commits in one push: the run is on the last one.
new_repo; other one; release v1.2.0; git -C "$r" push -q origin main; publish
check "two commits pushed together, the release last: published" tagged_at v1.2.0 HEAD
new_repo; release v1.2.0; other two; git -C "$r" push -q origin main; publish
check "two commits pushed together, the release first: nothing is tagged" bash -c "[ $rc = 0 ] && [ '$(remote_tags)' = 'v1.1.0 ' ]"
check "... and a warning says the release has no tag" says "::warning::v1.2.0 has no tag on origin"

# 11. Doubt fails: no origin, a shallow clone.
new_repo; release v1.2.0; git -C "$r" remote set-url origin "$root/nowhere.git"; publish
check "an origin that cannot be read fails" bash -c "[ $rc = 1 ] && grep -q 'cannot read the tags' '$root/out'"
new_repo; release v1.2.0; git clone -q --depth 1 "file://$r" "$r.shallow"
bash "$r.shallow/bin/release-tag" publish HEAD > "$root/out" 2>&1; rc=$?
check "a shallow clone is refused" bash -c "[ $rc = 1 ] && grep -q 'shallow' '$root/out'"

# Check mode: HEAD on a branch, against main.
branch() { git -C "$r" switch -q -c pr; }

new_repo; branch; other one; checkpr
check "check: no new heading passes, whatever changed" exits 0

new_repo; branch
mkdir -p "$r/docs"
for f in CHANGELOG.md README.md README.zh-TW.md ADOPTING.md ADOPTING.zh-TW.md docs/releases.md; do echo x > "$r/$f"; done
release v1.2.0; checkpr
check "check: a release with only release documents passes" bash -c "[ $rc = 0 ] && grep -q 'adds the release v1.2.0' '$root/out'"

new_repo; branch; release v1.2.0; other one; checkpr
check "check: a release that changes code fails" exits 1
check "... and names the file" says "  code.sh"
new_repo; branch; echo x > "$r/docs/safety.md"; release v1.2.0; checkpr
check "check: another document is not a release document" bash -c "[ $rc = 1 ] && grep -q 'docs/safety.md' '$root/out'"
new_repo; other base; branch; git -C "$r" mv code.sh README.md; release v1.2.0; checkpr
check "check: a file renamed to a release document still counts" bash -c "[ $rc = 1 ] && grep -q 'code.sh' '$root/out'"

new_repo; branch; release v1.2.0
git -C "$r" switch -q main; other on-main; git -C "$r" switch -q pr; checkpr
check "check: what main gained since the branch point does not count" exits 0

new_repo; branch; release v1.0.9; checkpr
check "check: a version below an existing one fails" bash -c "[ $rc = 1 ] && grep -qF 'not higher than v1.1.0' '$root/out'"
new_repo; branch; heading '## v1.2.0'; checkpr
check "check: a malformed new heading fails" bash -c "[ $rc = 1 ] && grep -q 'is not' '$root/out'"
new_repo; branch; printf '\n## v1.2.0 (2026-02-01)\n\n- x.\n' >> "$r/docs/changelog/v1.md"; commit "docs: below"; checkpr
check "check: a release below the top would never be published, and fails" bash -c "[ $rc = 1 ] && grep -q 'not the first' '$root/out'"
new_repo; branch; sed -i.bak 's/2026-01-01/2026-01-02/' "$r/docs/changelog/v1.md"; rm "$r/docs/changelog/v1.md.bak"; other one; checkpr
check "check: a corrected date is not a new release" exits 0

# A maintenance release of an older major: cut by hand, but it may merge.
two_majors() {
  new_repo
  printf '# v2\n\n## v2.0.0 (2026-02-01)\n\n- two.\n' > "$r/docs/changelog/v2.md"; commit "docs: v2"
  branch
}
two_majors; release v1.2.0; checkpr
check "check: a release first in an older major's file passes" exits 0
check "... and says it is cut by hand" says "cut v1.2.0 by hand"
two_majors; release v1.2.0; other one; checkpr
check "check: ... and it holds only release documents" bash -c "[ $rc = 1 ] && grep -q '  code.sh' '$root/out'"
two_majors; release v1.0.9; checkpr
check "check: ... and is higher than every version of its file" bash -c "[ $rc = 1 ] && grep -qF 'not higher than v1.1.0' '$root/out'"
two_majors; printf '\n## v1.2.0 (2026-02-01)\n\n- x.\n' >> "$r/docs/changelog/v1.md"; commit "docs: below"; checkpr
check "check: ... and is first in its file" bash -c "[ $rc = 1 ] && grep -q 'not the first' '$root/out'"

# The required check of ci.yml, run with each job it waits for failing in turn.
ci=${CI_UNDER_TEST:-$source_root/.github/workflows/ci.yml}
job=$(sed -n '/^  tests:$/,/^  [a-z-]*:$/p' "$ci" | sed '$d')
script=$(sed -n '/^        run: |$/,$p' <<< "$job" | sed '1d')
gate() { SUITE=$1 CHECKS=$2 SEEDS=$3 bash -ec "$script" >/dev/null 2>&1; }
check "ci: the required check waits for seed-changes and reads its result" bash -c \
  'grep -q "^    needs: \[.*seed-changes.*\]" <<< "$1" && grep -qF "SEEDS: \${{ needs.seed-changes.result }}" <<< "$1"' _ "$job"
check "ci: ... passes when every job passed" gate success success success
for result in failure skipped cancelled; do
  if gate success success "$result"; then fail "ci: ... fails when seed-changes is $result"; else ok "ci: ... fails when seed-changes is $result"; fi
done

echo
if [ "$fails" -gt 0 ]; then echo "$fails of $total failed"; exit 1; fi
echo "all $total passed"
