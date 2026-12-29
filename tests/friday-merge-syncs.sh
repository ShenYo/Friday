#!/usr/bin/env bash
# End-to-end tests for bin/friday-merge-syncs.
#
# A scratch kit (bin/ + payload/ in a Git repository of its own, on main) and
# scratch consumers, each with a local bare origin. The real friday-propagate
# makes each sync branch; a shim `gh` on PATH stands in for the pull requests:
# it lists and views them from files, and "merges" by moving the bare origin's
# main. The question is answered through a pseudo-terminal (python3's pty).
# Nothing here reaches GitHub. Sandboxes are left under the printed directory.
set -uo pipefail
[ "$#" -le 1 ] || { echo "usage: $0 [retained-output-directory]" >&2; exit 2; }

source_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
. "$source_root/tests/lib/sandbox.sh"
make_sandbox "${1:-${TMPDIR:-/tmp}}" friday-merge-syncs-test
root=$sandbox
echo "sandboxes: $root"

fails=0
total=0
ok()   { total=$((total + 1)); echo "ok   $1"; }
fail() { total=$((total + 1)); echo "FAIL $1"; fails=$((fails + 1)); }
check() { local name=$1; shift; if "$@"; then ok "$name"; else fail "$name"; sed 's/^/     | /' "$case_dir/run.log" 2>/dev/null | tail -20; fi; }
gq() { git -c user.name=t -c user.email=t@example.invalid "$@"; }

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid

# The shim gh. State, per consumer (named by the directory it runs in), under
# $GH_STATE/<name>/: list.json (the open pull requests), override.json (merged
# over the view of the pull request), on_merge (run once, before a merge is
# judged), merge_fail, gh_fail, merged, and the log of its arguments, calls.
shim="$root/shim"
mkdir -p "$shim"
cat > "$shim/gh" <<'EOF_GH'
#!/usr/bin/env bash
dir="${GH_STATE:?}/$(basename "$PWD")"
mkdir -p "$dir"
[ -f "$dir/list.json" ] || echo '[]' > "$dir/list.json"
printf '%s ' "$@" >> "$dir/calls"; echo >> "$dir/calls"
printf '%s\n' "${GH_REPO-unset}" >> "$dir/env"
[ ! -e "$dir/gh_fail" ] || { echo "gh: the stand-in refused" >&2; exit 1; }
# The local bare origin behind the URL the clone names.
bare=$(git remote get-url origin)
arg_after() { local want=$1; shift; while [ $# -gt 1 ]; do [ "$1" = "$want" ] && { echo "$2"; return; }; shift; done; }
case "$1 $2" in
  "pr create")
    branch=$(arg_after --head "$@")
    n=$(( $(jq length "$dir/list.json") + 1 ))
    jq --argjson n "$n" --arg b "$branch" --arg u "https://example.invalid/$(basename "$PWD" | tr ' ' '-')/pull/$n" \
      '. + [{number: $n, url: $u, headRefName: $b, isCrossRepository: false}]' "$dir/list.json" > "$dir/list.tmp" \
      && mv "$dir/list.tmp" "$dir/list.json"
    echo "https://example.invalid/pull/$n" ;;
  "pr list")
    if [ -e "$dir/merged" ]; then echo '[]'; else cat "$dir/list.json"; fi
    # Like gh 2.108: a hint on standard error beside an answer that succeeded.
    echo 'hint: to wait for this, use:' >&2 ;;
  "pr view")
    pr=$(jq -c --argjson n "$3" '.[] | select(.number == $n)' "$dir/list.json")
    branch=$(printf '%s' "$pr" | jq -r .headRefName)
    state=OPEN; [ ! -e "$dir/merged" ] || state=MERGED
    over='{}'; [ ! -f "$dir/override.json" ] || over=$(cat "$dir/override.json")
    printf '%s' "$pr" | jq --arg s "$state" --arg oid "$(git -C "$bare" rev-parse "refs/heads/$branch")" --argjson o "$over" \
      '. + {state: $s, headRefOid: $oid, baseRefName: "main", isDraft: false, mergeable: "MERGEABLE",
            statusCheckRollup: [{__typename: "CheckRun", name: "tests", status: "COMPLETED", conclusion: "SUCCESS"}]} * $o' ;;
  "pr merge")
    if [ -f "$dir/on_merge" ]; then bash "$dir/on_merge" >/dev/null 2>&1; rm "$dir/on_merge"; fi
    [ ! -e "$dir/merge_fail" ] || { echo "GraphQL: Pull Request is not mergeable" >&2; exit 1; }
    branch=$(jq -r --argjson n "$3" '.[] | select(.number == $n) | .headRefName' "$dir/list.json")
    head=$(git -C "$bare" rev-parse "refs/heads/$branch")
    want=$(arg_after --match-head-commit "$@")
    [ -z "$want" ] || [ "$want" = "$head" ] || { echo "Head branch was modified. Review and try the merge again." >&2; exit 1; }
    git -C "$bare" update-ref refs/heads/main "$head" && : > "$dir/merged" ;;
  *) echo "gh stand-in: unknown call: $*" >&2; exit 1 ;;
esac
EOF_GH
chmod +x "$shim/gh"
# `ssh -G <alias>`, as a configuration with one host alias would answer.
cat > "$shim/ssh" <<'EOF_SSH'
#!/usr/bin/env bash
[ "$1" = -G ] || exit 1
case "$2" in github-alias) echo "hostname github.com" ;; *) echo "hostname $2" ;; esac
EOF_SSH
chmod +x "$shim/ssh"

# Run a command on a pseudo-terminal and answer its question. $PTY_ANSWER is
# typed when the question appears, after $PTY_BEFORE (a shell command) ran.
# $PTY_EARLY is typed at once, long before the question, as it is.
# $PTY_MODE=no-ctty gives it a terminal on standard input and output in a new
# session, for a system that then has no /dev/tty.
cat > "$root/pty.py" <<'EOF_PY'
import os, pty, select, subprocess, sys, threading, time

def drain(fd, out, done):
    end = time.time() + 120
    while time.time() < end:
        r, _, _ = select.select([fd], [], [], 0.2)
        if r:
            try:
                data = os.read(fd, 4096)
            except OSError:
                return
            if not data:
                return
            out += data
            done(out)
        elif done(out):
            return
    sys.exit("pty: timed out")

argv = sys.argv[1:]
out = bytearray()
if os.environ.get("PTY_MODE") == "no-ctty":
    leader, follower = os.openpty()
    child = subprocess.Popen(argv, stdin=follower, stdout=follower,
                             stderr=follower, start_new_session=True)
    text = bytearray()

    # Read the terminal all along, or macOS holds the exit until it is read.
    def swallow():
        try:
            while True:
                data = os.read(leader, 4096)
                if not data:
                    return
                text.extend(data)
        except OSError:
            pass

    threading.Thread(target=swallow, daemon=True).start()
    os.write(leader, (os.environ.get("PTY_ANSWER", "") + "\n").encode())
    child.wait(timeout=120)
    time.sleep(0.5)
    sys.stdout.buffer.write(bytes(text).replace(b"\r\n", b"\n"))
    sys.exit(child.returncode)

pid, fd = pty.fork()
if pid == 0:
    os.execvp(argv[0], argv)
if os.environ.get("PTY_EARLY"):
    os.write(fd, os.environ["PTY_EARLY"].encode())
asked = [False]

def answer(seen):
    if not asked[0] and b"merges nothing: " in seen:
        asked[0] = True
        if os.environ.get("PTY_BEFORE"):
            subprocess.run(["bash", "-c", os.environ["PTY_BEFORE"]], check=True,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        os.write(fd, (os.environ.get("PTY_ANSWER", "") + "\n").encode())
    return False

drain(fd, out, answer)
_, status = os.waitpid(pid, 0)
sys.stdout.buffer.write(bytes(out).replace(b"\r\n", b"\n"))
sys.exit(os.waitstatus_to_exitcode(status))
EOF_PY

n=0
new_case() {
  n=$((n + 1)); case_dir="$root/$n"; kit="$case_dir/kit dir"
  mkdir -p "$kit/bin"
  cp "${MERGE_UNDER_TEST:-$source_root/bin/friday-merge-syncs}" "$kit/bin/friday-merge-syncs"
  cp "$source_root/bin/friday-propagate" "$source_root/bin/friday-lock" "$source_root/bin/managed-core.txt" "$kit/bin/"
  cp -R "$source_root/payload" "$kit/payload"
  git init -q -b main "$kit" && gq -C "$kit" add -A && gq -C "$kit" commit -q -m "payload v1"
  git init -q --bare -b main "$case_dir/kit.git"
  gq -C "$kit" remote add origin "$case_dir/kit.git"
  gq -C "$kit" tag -a v1.0.0 -m "release v1.0.0"
  gq -C "$kit" push -q origin main refs/tags/v1.0.0
  export GH_STATE="$case_dir/gh"
  mkdir -p "$GH_STATE"
}
new_consumer() {
  local c="$case_dir/$1" rel
  git init -q --bare -b main "$c.git"
  git init -q -b main "$c"
  while IFS= read -r rel; do
    case "$rel" in ''|'#'*|'!'*) continue ;; esac
    mkdir -p "$c/$(dirname "$rel")"; cp -p "$kit/payload/$rel" "$c/$rel"
  done < "$kit/bin/managed-core.txt"
  bash "$kit/bin/friday-lock" write "$c" >/dev/null
  gq -C "$c" add -A && gq -C "$c" commit -q -m "chore: adopt v1"
  set_origin "$1" "https://github.com/owner/${1// /-}.git"
  gq -C "$c" push -q origin main
}
# Give <consumer> the origin <url>; Git itself still reaches the local bare one.
set_origin() { # <consumer> <url>
  local c="$case_dir/$1"
  git -C "$c" remote remove origin 2>/dev/null
  git -C "$c" remote add origin "$2" && git -C "$c" config "url.$c.git.insteadOf" "$2"
}
release() { gq -C "$kit" tag -a "$1" -m "release $1" && gq -C "$kit" push -q origin "refs/tags/$1"; }
m1() { grep -v -e '^#' -e '^!' -e '^[[:space:]]*$' "$kit/bin/managed-core.txt" | sed -n "${1}p"; }
bump() { printf '\n# %s\n' "$2" >> "$kit/payload/$1"; gq -C "$kit" commit -qam "payload: $2"; }
propagate() { PATH="$shim:$PATH" bash "$kit/bin/friday-propagate" "$@" > "$case_dir/propagate.log" 2>&1 || { cat "$case_dir/propagate.log"; return 1; }; }
# Consumers with an open sync pull request for v1.1.0.
synced_case() {
  local c
  new_case
  for c in "$@"; do new_consumer "$c"; done
  bump "$(m1 1)" v2; release v1.1.0
  for c in "$@"; do propagate "$case_dir/$c"; done
}
br=chore/sync-managed-core-v1.1.0
# answer <text> <args>...: run on a terminal and type <text> at the question.
answer() {
  local a=$1; shift
  PTY_ANSWER=$a PATH="$shim:$PATH" python3 -I "$root/pty.py" bash "$kit/bin/friday-merge-syncs" "$@" > "$case_dir/run.log" 2>&1
  rc=$?
}
# Commit on the sync branch of <consumer>, through a clone of its origin.
tamper() { # <consumer> <shell commands run in the clone>
  local c="$case_dir/$1" w="$case_dir/$1 work"
  [ -d "$w" ] || git clone -q "$c.git" "$w"
  (cd "$w" && git checkout -q "$br" && eval "$2" && git add -A -f && gq commit -qm "tamper" && git push -q origin "$br")
}
log() { grep -qF -- "$1" "$case_dir/run.log"; }
nolog() { ! log "$1"; }
merges() { cat "$GH_STATE"/*/calls 2>/dev/null | grep -c '^pr merge' || true; }
merged() { [ -e "$GH_STATE/$1/merged" ]; }
rc_is() { [ "$rc" = "$1" ]; }
none_merged() { [ "$(merges)" = 0 ]; }
over() { printf '%s' "$1" > "$GH_STATE/c1/override.json"; }
refused() { # <name> <text the reason must hold>
  answer v1.1.0 "$case_dir/c1"
  check "$1: not ready" log "$2"
  check "$1: nothing merged, exit 3" bash -c "[ $rc = 3 ] && [ $(merges) = 0 ]"
}
finish() {
  echo
  if [ "$fails" -gt 0 ]; then echo "$fails of $total failed"; exit 1; fi
  echo "all $total passed"
  exit 0
}
# A lock that was offered no seed, so that friday-propagate offers them all.
offered_nothing() { # <consumer>
  local c="$case_dir/$1"
  jq '.seeds_offered = []' "$c/.friday-lock.json" > "$case_dir/l" && cp "$case_dir/l" "$c/.friday-lock.json"
  gq -C "$c" commit -qam "chore: a lock that was offered nothing" && gq -C "$c" push -q origin main
}

# --- what a review found -----------------------------------------------------
# Only a passed conclusion, and only the newest run of a workflow's check.
synced_case c1
wf() { # <workflow> <name> <status> <conclusion> <started>
  printf '{"__typename":"CheckRun","workflowName":"%s","name":"%s","status":"%s","conclusion":"%s","startedAt":"%s"}' "$@"
}
t1=2026-01-01T00:00:01Z t2=2026-01-01T00:00:02Z
over "{\"statusCheckRollup\":[$(wf ci tests COMPLETED CANCELLED $t1),$(wf other tests COMPLETED FAILURE $t1),$(wf ci tests COMPLETED SUCCESS $t2)]}"
refused "same name, other workflow" "checks did not pass: tests"
over "{\"statusCheckRollup\":[$(wf ci tests COMPLETED SUCCESS $t1),$(wf ci tests COMPLETED FAILURE $t2)]}"
refused "newest run failed" "checks did not pass: tests"
over "{\"statusCheckRollup\":[$(wf ci tests COMPLETED SUCCESS $t1),$(wf ci tests QUEUED '' 0001-01-01T00:00:00Z)]}"
refused "rerun not started" "checks still pending: tests"
over "{\"statusCheckRollup\":[$(wf '' tests COMPLETED FAILURE $t1),$(wf '' tests COMPLETED SUCCESS $t2)]}"
refused "no workflow name" "checks did not pass: tests"
over "{\"statusCheckRollup\":[$(wf ci tests COMPLETED FAILURE $t1),$(wf ci tests COMPLETED SUCCESS $t2)]}"
refused "older failure, newer success" "checks did not pass: tests"
over "{\"statusCheckRollup\":[$(wf ci tests COMPLETED CANCELLED $t1)]}"
refused "cancelled alone" "checks did not pass: tests"
over "{\"statusCheckRollup\":[$(wf ci tests COMPLETED SUCCESS $t1),$(wf ci tests COMPLETED CANCELLED $t2)]}"
refused "cancelled after the success" "checks did not pass: tests"
over "{\"statusCheckRollup\":[$(wf ci lint COMPLETED NEUTRAL $t1)]}"
answer no "$case_dir/c1"
check "neutral: ready" grep -q ' ready$' "$case_dir/run.log"
over "{\"statusCheckRollup\":[$(wf ci tests COMPLETED CANCELLED $t1),$(wf ci tests COMPLETED SUCCESS $t2)]}"
answer v1.1.0 "$case_dir/c1"
check "superseded: merged" bash -c "[ $rc = 0 ] && [ -e '$GH_STATE/c1/merged' ]"

# What was typed before the question does not answer it.
synced_case c1
PTY_EARLY=$'v1.1.0\n' answer "" "$case_dir/c1"
check "typed ahead, a line: nothing merged, exit 3" bash -c "[ $rc = 3 ] && [ ! -e '$GH_STATE/c1/merged' ]"
PTY_EARLY=v1.1 answer .0 "$case_dir/c1"
check "typed ahead, part of a line: nothing merged, exit 3" bash -c "[ $rc = 3 ] && [ ! -e '$GH_STATE/c1/merged' ]"
PTY_EARLY=$'yes\nv1' answer v1.1.0 "$case_dir/c1"
check "typed ahead, then the tag at the question: merged" bash -c "[ $rc = 0 ] && [ -e '$GH_STATE/c1/merged' ]"

# Standard output must be a terminal too.
synced_case c1
PTY_ANSWER=v1.1.0 PATH="$shim:$PATH" python3 -I "$root/pty.py" \
  bash -c 'bash "$1" "$2" > "$3"' - "$kit/bin/friday-merge-syncs" "$case_dir/c1" "$case_dir/out" > "$case_dir/tty.log" 2>&1; rc=$?
cp "$case_dir/out" "$case_dir/run.log"
check "stdout redirected: nothing merged, exit 3, and said" \
  bash -c "[ $rc = 3 ] && [ ! -e '$GH_STATE/c1/merged' ] && grep -q 'needs a terminal' '$case_dir/run.log'"

# gh is told the repository, and GH_REPO reaches no call.
synced_case c1
set_origin c1 git@github-alias:owner/c1.git
GH_REPO=someone/else answer no "$case_dir/c1"
check "ssh alias: -R names the host behind it" grep -q -e '^pr list -R github.com/owner/c1 ' "$GH_STATE/c1/calls"
check "GH_REPO: no gh call saw it" bash -c "! grep -qv -x unset '$GH_STATE/c1/env'"
set_origin c1 ssh://git@ssh.github.com:443/owner/c1.git
answer v1.1.0 "$case_dir/c1"
check "ssh URL: merged, and every call names the repository" \
  bash -c "[ $rc = 0 ] && ! grep -v '^pr create' '$GH_STATE/c1/calls' | grep '^pr ' | grep -qv -e ' -R github.com/owner/c1 '"
synced_case c1
set_origin c1 github-alias:owner/c1.git
answer no "$case_dir/c1"
check "scp URL without a user: the repository is read" grep -q -e '^pr list -R github.com/owner/c1 ' "$GH_STATE/c1/calls"
synced_case c1
git -C "$case_dir/c1" remote set-url origin "$case_dir/c1.git"
answer v1.1.0 "$case_dir/c1"
check "no repository in origin's URL: refused, exit 2" \
  bash -c "[ $rc = 2 ] && grep -q 'names no repository' '$case_dir/run.log' && ! grep -q '^pr list' '$GH_STATE/c1/calls'"

# Nothing from a consumer can steer the terminal; other text is shown.
synced_case c1
tamper c1 "printf 'a\302\233b\342\200\256c\342\201\246d\330\234e\342\200\217f\n\344\270\255\346\226\207\350\252\252\346\230\216\n' > notes.txt"
answer no "$case_dir/c1"
check "C1 and bidi controls: replaced" grep -qxF '+a?b?c?d?e?f' "$case_dir/run.log"
check "Chinese text: shown as it is" grep -qxF '+中文說明' "$case_dir/run.log"

# The lock: a change beyond the fields a sync writes is shown.
synced_case c1
tamper c1 "jq '.note = \"by hand\" | .friday.extra = 1' .friday-lock.json > t && mv t .friday-lock.json"
answer no "$case_dir/c1"
check "lock edit: listed beyond the sync" \
  bash -c "grep -qx '  .friday-lock.json' '$case_dir/run.log' && grep -q 'ready; LOOK: 1 file' '$case_dir/run.log'"
check "lock edit: its diff is shown" grep -q '^+.*"note": "by hand"' "$case_dir/run.log"

# main changed the lock after the branch was cut.
synced_case c1
git clone -q "$case_dir/c1.git" "$case_dir/elsewhere"
[ -d "$case_dir/elsewhere" ] && jq '.note = 1' "$case_dir/elsewhere/.friday-lock.json" > "$case_dir/l" \
  && cp "$case_dir/l" "$case_dir/elsewhere/.friday-lock.json" \
  && gq -C "$case_dir/elsewhere" commit -qam "lock" && git -C "$case_dir/elsewhere" push -q origin main
refused "main moved the lock" "main changed .friday-lock.json since the branch was cut"

# An offered seed is expected only as the release holds it.
new_case; new_consumer c1; offered_nothing c1
bump "$(m1 1)" v2; release v1.1.0; propagate "$case_dir/c1"
check "offered seed: the branch adds it" git -C "$case_dir/c1.git" cat-file -e "$br:AGENTS.md"
answer no "$case_dir/c1"
check "offered seeds, as released: nothing beyond the sync" nolog LOOK
tamper c1 "echo added-by-hand >> AGENTS.md"
answer no "$case_dir/c1"
check "offered seed, altered: listed, and it alone" \
  bash -c "grep -qx '  AGENTS.md' '$case_dir/run.log' && grep -q 'ready; LOOK: 1 file' '$case_dir/run.log'"
# --ignore-check: only the check named, exactly and whole.
synced_case c1
st() { printf '{"__typename":"StatusContext","context":"%s","state":"%s"}' "$@"; }
ok_run=$(wf ci tests COMPLETED SUCCESS $t1)
bad=$(wf svc outside COMPLETED FAILURE $t1)
ig() { answer "$1" --ignore-check outside "${@:2}" "$case_dir/c1"; }
for args in "--ignore-check" "--ignore-check ''"; do
  eval "answer v1.1.0 $args"
  check "$args with no name: usage error" bash -c "[ $rc = 2 ] && grep -q usage: '$case_dir/run.log'"
done
over "{\"statusCheckRollup\":[$ok_run,$bad,$(wf ci lint COMPLETED FAILURE $t1)]}"
ig v1.1.0
check "ignore: another failed check still refuses" log "not ready: checks did not pass: lint"
over "{\"statusCheckRollup\":[$ok_run,$bad,$(wf ci slow IN_PROGRESS '' $t1)]}"
ig v1.1.0
check "ignore: another pending check still refuses" log "not ready: checks still pending: slow"
over "{\"statusCheckRollup\":[$bad]}"
ig v1.1.0
check "ignore: the only check is not enough" log "nothing vouches for it"
over '{"statusCheckRollup":[]}'
ig v1.1.0
check "ignore: no checks at all still refuses" log "no checks at all"
over "{\"statusCheckRollup\":[$ok_run,$bad],\"mergeable\":\"CONFLICTING\"}"
ig v1.1.0
check "ignore: a conflict still refuses" log "it conflicts with main"
over "{\"statusCheckRollup\":[$ok_run,$bad],\"isDraft\":true}"
ig v1.1.0
check "ignore: a draft still refuses" log "it is a draft"
over "{\"statusCheckRollup\":[$ok_run,$bad]}"
answer v1.1.0 --ignore-check outsid --ignore-check 'out.*' "$case_dir/c1"
check "ignore: part of a name or a pattern does not match" log "checks did not pass: outside"
check "ignore: a name that matched nothing is said" log "--ignore-check outsid: matched no check"
check "ignore: none of these merged" none_merged
skip=$(wf ci docs COMPLETED SKIPPED $t1) neutral=$(wf ci lint COMPLETED NEUTRAL $t1)
over "{\"statusCheckRollup\":[$skip,$neutral,$bad]}"
ig v1.1.0
check "ignore: skipped and neutral vouch for nothing" log "no other check succeeded beside the ignored one"
over "{\"statusCheckRollup\":[$skip,$neutral]}"
ig no
check "ignore: without an ignored failure, skipped is enough" grep -q ' ready$' "$case_dir/run.log"
over "{\"statusCheckRollup\":[$ok_run,$(wf svc outside COMPLETED SUCCESS $t1)]}"
ig no
check "ignore: a named check that passed is not listed" bash -c "grep -q ' ready$' '$case_dir/run.log' && ! grep -q -e IGNORED -e 'matched no check' '$case_dir/run.log'"
PTY_BEFORE="printf '{\"statusCheckRollup\":[%s,%s]}' '$ok_run' '$bad' > '$GH_STATE/c1/override.json'" ig v1.1.0
check "ignore: a named check that failed after the table refuses the merge" log "changed since the table; run again"
check "ignore: and merges nothing, exit 2" bash -c "[ $rc = 2 ] && [ $(merges) = 0 ]"
over "{\"statusCheckRollup\":[$ok_run,$bad,$(st 'outside/ctx' PENDING)]}"
ig v1.1.0 --ignore-check outside/ctx
check "ignore: the row names each one that did not pass" log "ready; IGNORED checks: svc / outside (failure), outside/ctx (pending)"
check "ignore: merged" bash -c "[ $rc = 0 ] && [ -e '$GH_STATE/c1/merged' ]"
# PART=review stops here, to run these cases alone.
[ "${PART:-all}" != review ] || finish

# --- the happy path, and what a merge is -------------------------------------
synced_case "my app" c2
head1=$(git -C "$case_dir/my app.git" rev-parse "$br")
git -C "$case_dir/my app" switch -q -c feature; echo wip > "$case_dir/my app/wip.txt"
heads_before=$(git -C "$case_dir/my app" for-each-ref refs/heads)
answer v1.1.0 "$case_dir/my app" "$case_dir/c2"
check "happy: exit 0" rc_is 0
check "happy: both merged" bash -c "[ -e '$GH_STATE/my app/merged' ] && [ -e '$GH_STATE/c2/merged' ]"
check "happy: squash, bound to the checked head" \
  grep -qxF "pr merge 1 -R github.com/owner/my-app --squash --match-head-commit $head1 " "$GH_STATE/my app/calls"
check "happy: never --admin, --auto or --delete-branch" \
  bash -c "! grep -qE -e '--(admin|auto|delete-branch)' '$GH_STATE'/*/calls"
check "happy: the table names the consumer, URL, head and ready" \
  grep -qE "^my app +https://example.invalid/my-app/pull/1 +${head1:0:12} +ready$" "$case_dir/run.log"
check "happy: offered seeds and the lock are not extras" nolog "LOOK"
check "happy: no local branch or working tree was touched" \
  bash -c "[ \"\$(git -C '$case_dir/my app' for-each-ref refs/heads)\" = '$heads_before' ] && [ \"\$(git -C '$case_dir/my app' branch --show-current)\" = feature ] && [ \"\$(git -C '$case_dir/my app' status --porcelain)\" = '?? wip.txt' ]"
answer v1.1.0 "$case_dir/my app" "$case_dir/c2"
check "again: both in sync, exit 0, no question" \
  bash -c "[ $rc = 0 ] && [ \$(grep -c 'in sync$' '$case_dir/run.log') = 2 ] && ! grep -q 'merges nothing' '$case_dir/run.log'"

# --- the question ------------------------------------------------------------
synced_case c1
for a in yes "" v1.0.0 V1.1.0 "v1.1.0 "; do
  answer "$a" "$case_dir/c1"
  check "answer '$a': nothing merged, exit 3" bash -c "[ $rc = 3 ] && [ ! -e '$GH_STATE/c1/merged' ] && grep -q 'the answer was not v1.1.0' '$case_dir/run.log'"
done
# On a terminal that has a /dev/tty, so that only the pipe can refuse it.
PTY_ANSWER=v1.1.0 PATH="$shim:$PATH" python3 -I "$root/pty.py" \
  bash -c 'printf "v1.1.0\n" | bash "$1" "$2"' - "$kit/bin/friday-merge-syncs" "$case_dir/c1" > "$case_dir/run.log" 2>&1; rc=$?
check "pipe: nothing merged, exit 3" bash -c "[ $rc = 3 ] && [ ! -e '$GH_STATE/c1/merged' ]"
check "pipe: the table still prints, and the refusal says why" bash -c "grep -q ' ready$' '$case_dir/run.log' && grep -q 'needs a terminal' '$case_dir/run.log'"
# A terminal on standard input and no /dev/tty. macOS opens /dev/tty for a
# session given such a terminal, so the case cannot be made there.
PTY_MODE=no-ctty python3 -I "$root/pty.py" \
  bash -c 'if { exec 3<>/dev/tty; } 2>/dev/null; then echo opened; else echo none; fi > "$1"' - "$root/probe" >/dev/null 2>&1
if [ "$(cat "$root/probe")" != none ]; then
  echo "skip no /dev/tty: this system opens one for any terminal on standard input"
else
  PTY_MODE=no-ctty answer v1.1.0 "$case_dir/c1"
  check "no /dev/tty: nothing merged, exit 3" bash -c "[ $rc = 3 ] && [ ! -e '$GH_STATE/c1/merged' ] && grep -q 'needs a terminal' '$case_dir/run.log'"
fi
for flag in -y --yes --force; do
  answer v1.1.0 "$flag" "$case_dir/c1"
  check "$flag: no flag skips the question" bash -c "[ $rc = 2 ] && grep -q usage: '$case_dir/run.log'"
done
check "flags and pipes: gh was never asked to merge" none_merged

# --- the files ---------------------------------------------------------------
synced_case c1; f=$(m1 2)
tamper c1 "printf 'x' >> '$f'"
refused "one byte" "managed files are not the release's: $f (differs)"
tamper c1 "git show HEAD~1:'$f' > '$f'; printf 'x' >> '$f'; bash '$kit/bin/friday-lock' write . >/dev/null"
refused "lock edited to look right" "managed files are not the release's: $f (differs)"
synced_case c1
tamper c1 "chmod -x .agents/githooks/pre-push"
refused "mode" ".agents/githooks/pre-push (differs)"
synced_case c1; f=$(m1 2)
tamper c1 "git rm -q '$f'"
refused "missing file" "$f (missing)"
synced_case c1
tamper c1 "jq '.friday.tag = \"v1.0.0\"' .friday-lock.json > t && mv t .friday-lock.json"
refused "lock names another release" "the lock records v1.0.0, not v1.1.0"
synced_case c1
tamper c1 "jq '.friday.commit = \"0000000000000000000000000000000000000000\"' .friday-lock.json > t && mv t .friday-lock.json"
refused "lock names another commit" "another payload commit"
synced_case c1; f=$(m1 2)
tamper c1 "jq --arg k '$f' '.managed_core[\$k] = \"0\"' .friday-lock.json > t && mv t .friday-lock.json"
refused "lock hash wrong" "the lock does not agree with the files"
synced_case c1; f=$(m1 2)
git clone -q "$case_dir/c1.git" "$case_dir/elsewhere"
printf '\n# main edit\n' >> "$case_dir/elsewhere/$f"; gq -C "$case_dir/elsewhere" commit -qam "edit" && git -C "$case_dir/elsewhere" push -q origin main
refused "main moved a managed file" "main changed $f since the branch was cut"

# --- checks and mergeability -------------------------------------------------
synced_case c1
run_of() { printf '{"__typename":"CheckRun","name":"%s","status":"%s","conclusion":"%s"}' "$@"; }
over '{"statusCheckRollup":[]}';                               refused "no checks" "no checks at all"
over "{\"statusCheckRollup\":[$(run_of slow IN_PROGRESS '')]}"; refused "pending" "checks still pending: slow"
over "{\"statusCheckRollup\":[$(run_of lint COMPLETED FAILURE)]}"; refused "failed" "checks did not pass: lint"
over "{\"statusCheckRollup\":[$(run_of gone COMPLETED CANCELLED)]}"; refused "cancelled" "checks did not pass: gone"
over '{"statusCheckRollup":[{"__typename":"StatusContext","context":"ext","state":"PENDING"}]}'; refused "pending status" "checks still pending: ext"
over '{"isDraft":true}';                                       refused "draft" "it is a draft"
over '{"mergeable":"CONFLICTING"}';                            refused "conflict" "it conflicts with main"
over '{"mergeable":"UNKNOWN"}';                                refused "unknown mergeable" "has not said it is mergeable"
over '{"baseRefName":"dev"}';                                  refused "base moved" "its base is dev, not main"
over "{\"statusCheckRollup\":[$(run_of a COMPLETED SKIPPED),{\"__typename\":\"StatusContext\",\"context\":\"b\",\"state\":\"SUCCESS\"}]}"
answer v1.1.0 "$case_dir/c1"
check "skipped and passed: merged" bash -c "[ $rc = 0 ] && [ -e '$GH_STATE/c1/merged' ]"

# --- forks, other releases, in sync ------------------------------------------
synced_case c1
jq '.[0].isCrossRepository = true' "$GH_STATE/c1/list.json" > "$case_dir/l" && cp "$case_dir/l" "$GH_STATE/c1/list.json"
answer v1.1.0 "$case_dir/c1"
check "fork: a branch of the right name from a fork is not the sync" log "no open sync pull request for v1.1.0"
check "fork: nothing merged, exit 3" bash -c "[ $rc = 3 ] && [ $(merges) = 0 ]"
synced_case c1
bump "$(m1 3)" v3; release v1.2.0
answer v1.2.0 "$case_dir/c1"
check "other release: said, with the pull request that is open" log "open for another release: https://example.invalid/c1/pull/1"
check "other release: nothing merged, exit 3" bash -c "[ $rc = 3 ] && [ $(merges) = 0 ]"
answer v1.1.0 --tag v1.1.0 "$case_dir/c1"
check "--tag: the named release's pull request is merged" bash -c "[ $rc = 0 ] && [ -e '$GH_STATE/c1/merged' ]"
new_case; new_consumer c1
printf 'notes\n' > "$kit/NOTES"; gq -C "$kit" add NOTES; gq -C "$kit" commit -qm "docs: notes"; release v1.0.1
answer v1.0.1 "$case_dir/c1"
check "same payload: in sync, and says which release the lock records" log "in sync (the lock records v1.0.0, which ships the same payload)"
check "same payload: exit 0" rc_is 0
# A seeds-only pull request is friday-propagate's sync branch for a release too.
new_case; new_consumer c1; offered_nothing c1
propagate "$case_dir/c1"
check "seeds only: friday-propagate made the seeds branch" git -C "$case_dir/c1.git" rev-parse -q --verify chore/friday-seeds-v1.0.0
answer v1.0.0 "$case_dir/c1"
check "seeds only: the chore/friday-seeds pull request is merged" bash -c "[ $rc = 0 ] && [ -e '$GH_STATE/c1/merged' ]"

# --- extra files -------------------------------------------------------------
synced_case c1
tamper c1 "printf 'our line\n\033[2Jhidden\n' >> AGENTS.md; mkdir -p 'my dir'; echo new-line > 'my dir/own file'"
answer no "$case_dir/c1"
check "extras: listed by name" bash -c "grep -qx '  AGENTS.md' '$case_dir/run.log' && grep -qx '  my dir/own file' '$case_dir/run.log'"
check "extras: the diff is shown" bash -c "grep -qx '+our line' '$case_dir/run.log' && grep -qx '+new-line' '$case_dir/run.log'"
check "extras: marked for a careful look, and still ready" log "ready; LOOK: 2 file(s) beyond the sync"
check "extras: no control character reaches the terminal" bash -c "! grep -q \"\$(printf '\\033')\" '$case_dir/run.log'"

# --- between the check and the merge -----------------------------------------
synced_case c1
PTY_BEFORE="cd '$case_dir' && git clone -q c1.git late && cd late && git checkout -q $br && echo x > late.txt && git add -A && git commit -qm late && git push -q origin $br" \
  answer v1.1.0 "$case_dir/c1"
check "head moved before the merge: named, nothing merged" log "not merged: its head moved after it was checked"
check "head moved before the merge: exit 2, gh not asked" bash -c "[ $rc = 2 ] && [ $(merges) = 0 ]"
synced_case c1
cat > "$GH_STATE/c1/on_merge" <<EOF
git clone -q '$case_dir/c1.git' '$case_dir/late' && cd '$case_dir/late' && git checkout -q $br && echo x > late.txt && git add -A && git commit -qm late && git push -q origin $br
EOF
main_before=$(git -C "$case_dir/c1.git" rev-parse main)
answer v1.1.0 "$case_dir/c1"
check "head moved at the merge: gh refuses the bound commit" log "Head branch was modified"
check "head moved at the merge: exit 2, main unmoved" bash -c "[ $rc = 2 ] && [ \"\$(git -C '$case_dir/c1.git' rev-parse main)\" = '$main_before' ]"
synced_case c1
PTY_BEFORE="printf '{\"statusCheckRollup\":[]}' > '$GH_STATE/c1/override.json'" answer v1.1.0 "$case_dir/c1"
check "checks gone after the table: not merged" bash -c "[ $rc = 2 ] && [ $(merges) = 0 ]"

# --- failures ----------------------------------------------------------------
synced_case c1 c2 c3
: > "$GH_STATE/c2/merge_fail"
answer v1.1.0 "$case_dir/c1" "$case_dir/c2" "$case_dir/c3"
check "one of three: the failure is named" log "FAILED c2: not merged: gh failed: GraphQL: Pull Request is not mergeable"
check "one of three: the others are merged, exit 2" bash -c "[ $rc = 2 ] && [ -e '$GH_STATE/c1/merged' ] && [ -e '$GH_STATE/c3/merged' ] && [ ! -e '$GH_STATE/c2/merged' ]"
synced_case c1 c2
: > "$GH_STATE/c1/gh_fail"
answer v1.1.0 "$case_dir/c1" "$case_dir/nowhere at all" "$case_dir/c2"
check "unreadable: gh failure and a missing path are rows" bash -c "grep -q 'unreadable: gh failed: gh: the stand-in refused' '$case_dir/run.log' && grep -q 'unreadable: not a git repository' '$case_dir/run.log'"
check "unreadable: the readable one is merged, exit 2" bash -c "[ $rc = 2 ] && [ -e '$GH_STATE/c2/merged' ]"

# --- the release -------------------------------------------------------------
synced_case c1
answer v9.9.9 --tag v9.9.9 "$case_dir/c1"
check "missing tag: exit 2" bash -c "[ $rc = 2 ] && grep -q 'no such release tag: v9.9.9' '$case_dir/run.log'"
git -C "${kit:?}" switch -q -c side; bump "$(m1 1)" side; release v2.0.0; git -C "${kit:?}" switch -q main
answer v2.0.0 "$case_dir/c1"
check "tag off main: exit 2, nothing merged" bash -c "[ $rc = 2 ] && grep -q 'is not on Friday.s main' '$case_dir/run.log' && [ $(merges) = 0 ]"

finish
