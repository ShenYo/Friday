#!/usr/bin/env bash
# The shipped pre-push hook lets a person delete a remote branch or tag by typing
# its name on a terminal, and refuses an agent, a push with no terminal, and the
# default branch. Each case is a real push to a scratch remote. The hook's other
# rules are checked by check-collaborative-git.sh.
# CI passes an output directory as $1, which this test does not use. The scratch
# repositories stay in the temporary directory. GITHOOKS_DIR tests other hooks.
set -uo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
hooks=${GITHOOKS_DIR:-$repo/payload/.agents/githooks}
. "$repo/tests/lib/sandbox.sh"
make_sandbox "${TMPDIR:-/tmp}" pre-push-test
root=$sandbox
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
total=0
fails=0

# Run a command as a person would, on a terminal and with no agent variable set,
# or with no terminal at all. Each question gets the next of the answers, which
# "|" separates; "^D" ends the input, after the text before it, and a question past the last gets Enter.
# A case that hangs is killed after 20 seconds and fails, whatever it wanted.
cat >"$root/as.py" <<'EOF'
import os, pty, select, signal, subprocess, sys, time
mode, answer, cmd = sys.argv[1], sys.argv[2], sys.argv[3:]
agent = ("CLAUDE", "CODEX_", "ANTIGRAVITY_", "GEMINI_", "AI_AGENT")
env = {k: v for k, v in os.environ.items() if not k.startswith(agent)}
if mode == "no-tty":
    try:
        sys.exit(subprocess.run(cmd, env=env, start_new_session=True, timeout=20).returncode)
    except subprocess.TimeoutExpired:
        sys.exit(124)
pid, fd = pty.fork()
if pid == 0:
    os.execvpe(cmd[0], cmd, env)
answers = answer.split("|")
seen, asked, end = b"", 0, time.time() + 20
while True:
    if time.time() > end:
        os.kill(pid, signal.SIGKILL)
        sys.exit(124)
    if not select.select([fd], [], [], 0.2)[0]:
        continue
    try:
        data = os.read(fd, 4096)
    except OSError:
        break
    if not data:
        break
    seen += data
    if seen.count(b"to cancel: ") > asked:
        reply = answers[asked] if asked < len(answers) else ""
        asked += 1
        if reply.endswith("^D"):
            os.write(fd, reply[:-2].encode() + b"\x04\x04")
        else:
            os.write(fd, reply.encode() + b"\n")
os.write(1, seen)
status = os.waitpid(pid, 0)[1]
sys.exit(os.WEXITSTATUS(status) if os.WIFEXITED(status) else 1)
EOF
on_tty() { local answer=$1; shift; python3 -I "$root/as.py" tty "$answer" "$@"; }
no_tty() { python3 -I "$root/as.py" no-tty "" "$@"; }
remote_has() { git -C "$root/remote.git" show-ref --verify --quiet "$1"; }
remote_lacks() { ! remote_has "$1"; }
expect() { # <refused|accepted> <name> <command...>
  local want=$1 name=$2 got; shift 2
  total=$((total + 1))
  [ ! -f "$root/last.log" ] || mv "$root/last.log" "$root/previous.log"
  "$@" >"$root/last.log" 2>&1
  case $? in 0) got=accepted ;; 124) got="a timeout" ;; *) got=refused ;; esac
  if [ "$got" = "$want" ]; then
    echo "ok: $want: $name"
  else
    echo "FAIL: want $want, got $got: $name"; head -5 "$root/last.log"
    fails=$((fails + 1))
  fi
}

# The seed is pushed before the hooks are wired.
git init -q --bare -b main "$root/remote.git"
git init -q -b main "$root/work"
w=$root/work
git -C "$w" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m "chore: seed"
git -C "$w" tag v0
git -C "$w" remote add origin "$root/remote.git"
git -C "$w" push -q origin main main:feat/a main:feat/c v0
git -C "$w" remote set-head origin -a >/dev/null
git -C "$w" config core.hooksPath "$hooks"
git -C "$w" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m "chore: move ahead of the remote"
push=(git -C "$w" push -q origin)

for var in CLAUDECODE AI_AGENT CODEX_THREAD_ID CODEX_SANDBOX CODEX_CI ANTIGRAVITY_AGENT ANTIGRAVITY_CONVERSATION_ID GEMINI_CLI; do
  expect refused "a deletion on a terminal with $var set" on_tty feat/c env "$var=1" "${push[@]}" :feat/c
  expect accepted "... and it names $var" grep -q "$var is set here" "$root/previous.log"
done
expect refused "a deletion with no terminal" no_tty "${push[@]}" :feat/c
expect accepted "... and it says so" grep -q "no terminal to confirm" "$root/previous.log"
expect refused "a deletion answered with Enter" on_tty "" "${push[@]}" :feat/c
expect refused "a deletion answered with another name" on_tty feat/a "${push[@]}" :feat/c
expect accepted "... and it was asked about" grep -q "was not confirmed" "$root/previous.log"
for part in c feat eat/; do
  expect refused "a deletion answered with only '$part'" on_tty "$part" "${push[@]}" :feat/c
done
expect refused "a deletion answered with the end of input" on_tty "^D" "${push[@]}" :feat/c
expect refused "a deletion answered with the name but no Enter" on_tty "feat/c^D" "${push[@]}" :feat/c
expect refused "two deletions with only the first confirmed" on_tty "feat/a|" "${push[@]}" :feat/a :feat/c
expect accepted "... and the first is left too" remote_has refs/heads/feat/a
expect accepted "every refused deletion left the branch" remote_has refs/heads/feat/c
expect accepted "a person deleting a branch by typing its name" on_tty feat/c "${push[@]}" :feat/c
expect accepted "... and it is gone" remote_lacks refs/heads/feat/c
expect accepted "a person deleting a tag by typing its name" on_tty refs/tags/v0 "${push[@]}" --delete v0
expect accepted "... and it is gone" remote_lacks refs/tags/v0
# The scratch remote itself would allow this one, so only the hook refuses it.
git -C "$root/remote.git" config receive.denyDeleteCurrent ignore
expect refused "a person deleting the default branch" on_tty main "${push[@]}" --delete main
expect accepted "... and it is still there" remote_has refs/heads/main
expect refused "a confirmed deletion beside a push to the default branch" on_tty feat/a "${push[@]}" :feat/a HEAD:main
expect accepted "... and nothing was deleted" remote_has refs/heads/feat/a

echo
if [ "$fails" -gt 0 ]; then echo "$fails of $total failed"; exit 1; fi
echo "all $total passed"
