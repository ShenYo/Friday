#!/usr/bin/env bash
# Live-payload installer regression check; preserve outputs for inspection.
# It installs this checkout's payload as it stands, so every install here is
# --working-tree; the release install is proven by tests/install-release.sh.
# It runs in four parts at the same time (tests/lib/parts.sh), each in a
# directory of its own under the retained one. Parts 1 to 3 each install a
# `fresh` target of their own; part 4 needs none.
set -euo pipefail
[ "$#" -eq 1 ] || { echo "usage: $0 retained-output-directory" >&2; exit 2; }
source_root=$(cd "$(dirname "$BASH_SOURCE")/.." && pwd)
. "$source_root/tests/lib/sandbox.sh"
. "$source_root/tests/lib/parts.sh"
if [ -z "${SUITE_PART:-}" ]; then
  make_sandbox "$1" run
  run_parts "${BASH_SOURCE[0]}" "$sandbox" || exit 1
  echo "PASS: live payload, preview states, self-check, idempotence, conflict/type/symlink gates, arguments and prerequisites"
  echo "Retained fixture evidence: $sandbox"
  exit 0
fi
make_sandbox "$1" "part-$SUITE_PART"
run=$sandbox
kit="$source_root"
# A core.hooksPath in the global config of the machine running this would count
# as set; a global config of our own, empty unless a case fills it, keeps the
# targets alone.
export GIT_CONFIG_GLOBAL="$run/global.gitconfig"
: > "$GIT_CONFIG_GLOBAL"
expected='
AGENTS.md
CLAUDE.md
.agents/AGENTS.md
.agents/model-routing.md
.agents/protected-paths.conf
.agents/auto-merge
.agents/bin/setup.sh
.agents/bin/check-auto-merge
.agents/bin/friday-check
.agents/bin/friday-sync
.agents/docs/agent-rules.md
.agents/docs/dispatch.md
.agents/docs/testing.md
.agents/docs/scratch-files.md
.agents/docs/git-guideline/git-commit.md
.agents/docs/git-guideline/pr-evidence.md
.agents/docs/git-guideline/safety-boundary.md
.agents/docs/git-guideline/pull-requests.md
.agents/docs/git-guideline/enforcement.md
.agents/hooks/check-collaborative-git.sh
.agents/hooks/guard-collaborative-git.sh
.agents/hooks/guard-protected-paths.sh
.agents/hooks/agy-pretool-adapter.sh
.agents/hooks.json
.agents/githooks/pre-commit
.agents/githooks/commit-msg
.agents/githooks/pre-push
.agents/skills/git/commit/SKILL.md
.agents/skills/git/create-pr/SKILL.md
.agents/skills/git/github-pr-verify/SKILL.md
.agents/skills/git/github-pr-verify/agents/openai.yaml
.agents/skills/git/push/SKILL.md
.gitignore
.gitleaks.toml
.claude/settings.json
.codex/hooks.json
.github/workflows/secret-scan.yml
.github/rulesets/main.json'
links='.claude/hooks/guard-collaborative-git.sh .claude/hooks/guard-protected-paths.sh .codex/hooks/guard-collaborative-git.sh'

# Compare `expected` with what the installer actually listed or wrote, and say
# which way it differs. Under set -e a bare comparison or a grep -q loop exits
# 1 with no message at all, which is what both a new payload file missing
# from this list and a removed one still in it used to look like.
inventory_check() {
  local label=$1 want have extra missing
  want=$(printf '%s\n' $expected $links | sort)
  have=$(printf '%s\n' "$2" | sort)
  [ "$want" = "$have" ] && return 0
  extra=$(comm -13 <(printf '%s\n' "$want") <(printf '%s\n' "$have"))
  missing=$(comm -23 <(printf '%s\n' "$want") <(printf '%s\n' "$have"))
  echo "FAIL: $label differs from 'expected' at the top of $0" >&2
  if [ -n "$extra" ]; then
    echo "  present but not listed -- a new payload file? add it to 'expected':" >&2
    printf '    %s\n' $extra >&2
  fi
  if [ -n "$missing" ]; then
    echo "  listed but not present -- a removed payload file? remove it from 'expected':" >&2
    printf '    %s\n' $missing >&2
  fi
  echo "  bin/managed-core.txt and this list must change the same way." >&2
  exit 1
}
# The Skill links setup.sh makes are not payload files; they are asserted apart.
tree_check() {
  local actual
  actual=$(cd "$run/fresh" && { printf '%s\n' AGENTS.md CLAUDE.md .gitignore .gitleaks.toml; find .agents .claude .codex .github -path .claude/skills -prune -o \( -type f -o -type l \) -print; })
  inventory_check "the installed tree" "$actual"
}
target() { git init -q "$run/$1"; }
reject() {
  if bash "$kit/install.sh" --working-tree "$@" > "$run/rejection.log" 2>&1; then
    echo "FAIL: unexpectedly accepted $*" >&2; exit 1
  fi
}

if [ "$SUITE_PART" != 4 ]; then
target fresh
bash "$kit/install.sh" --working-tree --check "$run/fresh" > "$run/preview.log"
# The Skill links setup.sh will make are previewed too, but are not payload files.
# The preview lists the runtime links install.sh knows of, the protected-paths
# link included (install.sh previews and preflights it; setup.sh makes it).
inventory_check "the install preview" "$(sed -n 's/^NEW //p' "$run/preview.log" | grep -v '^\.claude/skills/')"
for name in git-commit git-create-pr git-push; do grep -q "^NEW \.claude/skills/$name\$" "$run/preview.log"; done
[ ! -e "$run/fresh/AGENTS.md" ] && [ ! -e "$run/fresh/.agents" ]
bash "$kit/install.sh" --working-tree "$run/fresh" > "$run/install.log"
for rel in $expected; do cmp "$kit/payload/$rel" "$run/fresh/$rel"; done
fi

if [ "$SUITE_PART" = 1 ]; then # the installed guards
# The installed policy must still carry the three load-bearing parts of the
# boundary: that ordinary commits are the agent's own call, that integrating a
# change is a person's, and that deleting a ref is never the agent's.
boundary="$run/fresh/.agents/docs/git-guideline/safety-boundary.md"
grep -Fq '**Committing is at the agent'"'"'s discretion.**' "$boundary"
grep -Fq 'One commit carries one task'"'"'s context.' "$boundary"
grep -Fq 'Check for sensitive information before committing and pushing' "$boundary"
grep -Fq '| Merging a pull request |' "$boundary"
grep -Fq '| Pushing directly to the default branch |' "$boundary"
grep -Fq 'must not approve a pull request containing its own work' "$boundary"
grep -Fq '| Deleting refs |' "$boundary"
[ "$(readlink "$run/fresh/.claude/hooks/guard-collaborative-git.sh")" = ../../.agents/hooks/guard-collaborative-git.sh ]
[ "$(readlink "$run/fresh/.claude/hooks/guard-protected-paths.sh")" = ../../.agents/hooks/guard-protected-paths.sh ]
[ -L "$run/fresh/.codex/hooks/guard-collaborative-git.sh" ]
[ "$(readlink "$run/fresh/.codex/hooks/guard-collaborative-git.sh")" = ../../.agents/hooks/guard-collaborative-git.sh ]
run_installed_guard() {
  local payload=$1 output exit_code

  set +e
  output=$(printf '%s' "$payload" | "$run/fresh/.agents/hooks/guard-collaborative-git.sh" 2>&1)
  exit_code=$?
  set -e

  installed_guard_output=$output
  installed_guard_exit=$exit_code
}
require_installed_guard_allowed() {
  run_installed_guard "$1"
  [ "$installed_guard_exit" -eq 0 ] \
    || { echo "FAIL: installed guard blocked allowed payload: $installed_guard_output" >&2; exit 1; }
}
require_installed_guard_blocked() {
  run_installed_guard "$1"
  [ "$installed_guard_exit" -eq 2 ] \
    || { echo "FAIL: installed guard returned $installed_guard_exit, expected 2: $installed_guard_output" >&2; exit 1; }
}
require_installed_guard_allowed '{"tool_name":"Bash","tool_input":{"command":"git push origin main"}}'
require_installed_guard_allowed '{"tool_name":"Bash","tool_input":{"command":"gh api --method=GET /repos/o/r"}}'
require_installed_guard_blocked '{"tool_name":"Bash","tool_input":{"command":"git push --force-with-lease=origin/main"}}'
require_installed_guard_blocked '{"tool_name":"Bash","tool_input":{"command":"git push --force=origin/main"}}'
require_installed_guard_blocked '{"tool_name":"Bash","tool_input":{"command":"gh api --method=DELETE /repos/o/r"}}'
require_installed_guard_blocked '{"tool_name":"Bash","tool_input":{"command":"gh api -X=DELETE /repos/o/r"}}'
require_installed_guard_blocked '{"tool_name":"Bash","tool_input":{"command":"gh api -XDELETE /repos/o/r"}}'
jq -e '
  type == "object" and
  (keys | sort == ["hooks"]) and
  (.hooks | type == "object" and (keys | sort == ["PreToolUse"])) and
  (.hooks.PreToolUse | type == "array" and length == 1) and
  (.hooks.PreToolUse[0] |
    type == "object" and
    (keys | sort == ["hooks", "matcher"]) and
    .matcher == "^(Bash|apply_patch)$" and
    (.hooks | type == "array" and length == 1) and
    (.hooks[0] |
      type == "object" and
      (keys | sort == ["command", "statusMessage", "timeout", "type"]) and
      .type == "command" and
      (.command | startswith("PATH=\"/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin")) and
      (.command | contains("command -v \"$required\"")) and
      (.command | contains("repo_root=\"$(git rev-parse --show-toplevel 2>/dev/null)\"")) and
      (.command | contains("guard_path=\"$repo_root/.codex/hooks/guard-collaborative-git.sh\"")) and
      (.command | contains("[ ! -f \"$guard_path\" ] || [ ! -r \"$guard_path\" ]")) and
      (.command | contains("exec bash \"$guard_path\"")) and
      .timeout == 30 and
      .statusMessage == "Checking collaborative Git safety boundary"
    )
  )
' "$run/fresh/.codex/hooks.json" >/dev/null
! grep -Fq 'guard-protected-paths' "$kit/payload/.codex/hooks.json"
# The installed protected-paths guard: the seed conf has no active entries, so
# CLAUDE.md is protected only once the consumer adds it.
run_protected() {
  printf '%s' "$1" | "$run/fresh/.agents/hooks/guard-protected-paths.sh" >/dev/null 2>&1
}
cp "$run/fresh/.agents/protected-paths.conf" "$run/protected-paths.conf.before"
printf '%s\n' CLAUDE.md >> "$run/fresh/.agents/protected-paths.conf"
set +e
run_protected '{"tool_name":"Write","cwd":"'"$run/fresh"'","tool_input":{"file_path":"'"$run/fresh"'/CLAUDE.md","content":"x"}}'
protected_exit=$?
run_protected '{"tool_name":"Write","cwd":"'"$run/fresh"'","tool_input":{"file_path":"'"$run/fresh"'/notes.md","content":"x"}}'
unprotected_exit=$?
set -e
cp "$run/protected-paths.conf.before" "$run/fresh/.agents/protected-paths.conf"
[ "$protected_exit" -eq 2 ] || { echo "FAIL: installed protected-paths guard returned $protected_exit for CLAUDE.md, expected 2" >&2; exit 1; }
[ "$unprotected_exit" -eq 0 ] || { echo "FAIL: installed protected-paths guard returned $unprotected_exit for notes.md, expected 0" >&2; exit 1; }
# Regression: a session started in one project whose cwd moved into an
# UNRELATED repository that does not ship the guard. The launcher must fall back
# to CLAUDE_PROJECT_DIR instead of refusing with "required guard unavailable".
other="$run/other-repo"
git init -q "$other"
protected_launcher=$(jq -r '
  .hooks.PreToolUse[] | select(.matcher == "Write|Edit|MultiEdit|NotebookEdit")
  | .hooks[] | select(.statusMessage == "Checking protected paths") | .command
' "$run/fresh/.claude/settings.json")
[ -n "$protected_launcher" ] || { echo "FAIL: protected-paths launcher not found in the fresh settings" >&2; exit 1; }
# run_launcher <cwd> <session project> <file>: sets launcher_output, launcher_exit.
run_launcher() {
  set +e
  launcher_output=$(cd "$1" && printf '%s' '{"tool_name":"Write","cwd":"'"$1"'","tool_input":{"file_path":"'"$3"'","content":"x"}}' \
    | env CLAUDE_PROJECT_DIR="$2" /bin/sh -c "$protected_launcher" 2>&1)
  launcher_exit=$?
  set -e
}
run_launcher "$other" "$run/fresh" "$other/note.md"
case "$launcher_output" in
  *'required guard unavailable'*) echo "FAIL: launcher in another repository could not find the guard: $launcher_output" >&2; exit 1 ;;
esac
[ "$launcher_exit" -eq 0 ] || { echo "FAIL: launcher in another repository returned $launcher_exit, expected 0: $launcher_output" >&2; exit 1; }
# From that unrelated cwd the session project's own list still applies to its files.
printf '%s\n' CLAUDE.md >> "$run/fresh/.agents/protected-paths.conf"
run_launcher "$other" "$run/fresh" "$run/fresh/CLAUDE.md"
cp "$run/protected-paths.conf.before" "$run/fresh/.agents/protected-paths.conf"
[ "$launcher_exit" -eq 2 ] || { echo "FAIL: launcher from another repository returned $launcher_exit for the session project's CLAUDE.md, expected 2: $launcher_output" >&2; exit 1; }
# A linked worktree of the SAME repository on a commit that predates the guard
# must still fail closed. The session project is a scratch repository that holds
# the guard uncommitted, so the worktree (cut from the bare commit) lacks it.
session="$run/wt-session"
git init -q "$session"
git -C "$session" -c user.name=smoke -c user.email=smoke@example.invalid commit -q --allow-empty -m base
git -C "$session" worktree add -q "$run/wt-linked" HEAD
mkdir -p "$session/.claude/hooks" "$session/.agents/hooks"
cp "$run/fresh/.agents/hooks/guard-protected-paths.sh" "$session/.agents/hooks/"
ln -s ../../.agents/hooks/guard-protected-paths.sh "$session/.claude/hooks/guard-protected-paths.sh"
run_launcher "$run/wt-linked" "$session" "$run/wt-linked/note.md"
[ "$launcher_exit" -eq 2 ] || { echo "FAIL: pre-guard linked worktree returned $launcher_exit, expected 2: $launcher_output" >&2; exit 1; }
case "$launcher_output" in
  *'required guard unavailable'*) ;;
  *) echo "FAIL: pre-guard linked worktree did not report the missing guard: $launcher_output" >&2; exit 1 ;;
esac
# From a subdirectory of the unrelated repository: a relative common dir would
# not resolve there, and "required guard unavailable" would return. (The
# launcher's `CDPATH=` has no probe: with absolute paths cd never reads it.)
mkdir -p "$other/sub"
run_launcher "$other/sub" "$run/fresh" "$other/sub/note.md"
[ "$launcher_exit" -eq 0 ] || { echo "FAIL: launcher in a subdirectory of another repository returned $launcher_exit, expected 0: $launcher_output" >&2; exit 1; }
# A session project that is not a repository, or that has no guard, gives
# nothing to compare or run: fail closed rather than fall back.
for session_dir in "$run/session-not-git" "$run/session-no-guard"; do
  mkdir -p "$session_dir"
  case "$session_dir" in *no-guard) git init -q "$session_dir" ;; esac
  run_launcher "$other" "$session_dir" "$other/note.md"
  case "$launcher_exit:$launcher_output" in
    2:*'required guard unavailable'*) ;;
    *) echo "FAIL: session project $session_dir returned $launcher_exit, expected 2 and a missing guard: $launcher_output" >&2; exit 1 ;;
  esac
done
# The Bash-matcher launcher is a separate copy of the command: run it too.
bash_launcher=$(jq -r '
  .hooks.PreToolUse[] | select(.matcher == "Bash")
  | .hooks[] | select(.statusMessage == "Checking protected paths") | .command
' "$run/fresh/.claude/settings.json")
[ -n "$bash_launcher" ] || { echo "FAIL: Bash protected-paths launcher not found in the fresh settings" >&2; exit 1; }
# run_bash_launcher <cwd> <session project> <command>: sets launcher_output, launcher_exit.
run_bash_launcher() {
  set +e
  launcher_output=$(cd "$1" && jq -n --arg c "$3" '{tool_name:"Bash",tool_input:{command:$c}}' \
    | env CLAUDE_PROJECT_DIR="$2" /bin/sh -c "$bash_launcher" 2>&1)
  launcher_exit=$?
  set -e
}
run_bash_launcher "$other" "$run/fresh" "echo x > $other/note.md"
[ "$launcher_exit" -eq 0 ] || { echo "FAIL: Bash launcher in another repository returned $launcher_exit, expected 0: $launcher_output" >&2; exit 1; }
run_bash_launcher "$run/wt-linked" "$session" "echo x > $run/wt-linked/note.md"
[ "$launcher_exit" -eq 2 ] || { echo "FAIL: Bash launcher in a pre-guard linked worktree returned $launcher_exit, expected 2: $launcher_output" >&2; exit 1; }
case "$launcher_output" in
  *'required guard unavailable'*) ;;
  *) echo "FAIL: Bash launcher in a pre-guard worktree did not report the missing guard: $launcher_output" >&2; exit 1 ;;
esac
# Each target is judged by the nearest ancestor holding .git, against that
# project's own list. Run the installed guard directly, from the fresh install.
fr=$(cd -P "$run/fresh" && pwd -P)
conf="$fr/.agents/protected-paths.conf"
run_guard() { # <payload>: sets guard_output, guard_exit
  set +e
  guard_output=$(cd "$fr" && printf '%s' "$1" | "$fr/.agents/hooks/guard-protected-paths.sh" 2>&1)
  guard_exit=$?
  set -e
}
expect_guard() { # <exit> <what> <payload>
  run_guard "$3"
  [ "$guard_exit" -eq "$1" ] || { echo "FAIL: $2 returned $guard_exit, expected $1: $guard_output" >&2; exit 1; }
}
write_payload() { printf '{"tool_name":"Write","cwd":"%s","tool_input":{"file_path":"%s","content":"x"}}' "$fr" "$1"; }
printf '%s\n' CLAUDE.md '*only-outer.md' >> "$conf"
# An own-project refusal keeps its documented wording.
expect_guard 2 "own-project CLAUDE.md" "$(write_payload "$fr/CLAUDE.md")"
case "$guard_output" in
  *"is on this project's protected-paths list"*) ;;
  *) echo "FAIL: own-project refusal lost its wording: $guard_output" >&2; exit 1 ;;
esac
# A linked worktree nested in the install is its own project, with its own list.
nest_src="$run/nest-src"
git init -q "$nest_src"
git -C "$nest_src" -c user.name=smoke -c user.email=smoke@example.invalid commit -q --allow-empty -m base
git -C "$nest_src" worktree add -q "$fr/nested-wt" HEAD
[ -f "$fr/nested-wt/.git" ] || { echo "FAIL: nested worktree has no .git file" >&2; exit 1; }
mkdir -p "$fr/nested-wt/.agents"
printf '%s\n' only-nested.md > "$fr/nested-wt/.agents/protected-paths.conf"
expect_guard 2 "target listed only in the nested conf" "$(write_payload "$fr/nested-wt/only-nested.md")"
case "$guard_output" in
  *"the protected-paths list of the project at $fr/nested-wt"*) ;;
  *) echo "FAIL: nested refusal did not name the nested project: $guard_output" >&2; exit 1 ;;
esac
expect_guard 0 "target listed only in the outer conf but inside the nested repo" "$(write_payload "$fr/nested-wt/only-outer.md")"
# A first target in a project without a list must not end the run.
expect_guard 2 "MultiEdit with an unprotected first target" \
  '{"tool_name":"MultiEdit","cwd":"'"$fr"'","tool_input":{"file_path":"'"$other"'/a.md","edits":[{"file_path":"'"$fr"'/CLAUDE.md"}]}}'
# A pattern with * spans '/', so it matches a nested file.
printf '%s\n' 'docs/backup/*' > "$conf"
expect_guard 2 "glob pattern against a nested file" "$(write_payload "$fr/docs/backup/a/b.md")"
# A conf whose last line has no trailing newline still applies that line.
printf 'CLAUDE.md' > "$conf"
expect_guard 2 "conf without a trailing newline" "$(write_payload "$fr/CLAUDE.md")"
printf '%s\n' CLAUDE.md '*only-outer.md' > "$conf"
# Bash with several targets: an earlier target that needs no judgement must not
# end the run before a protected one.
bash_payload() { printf '%s' "$1" | jq -Rs --arg d "$fr" '{tool_name:"Bash",cwd:$d,tool_input:{command:.}}'; }
seed_repo="$run/seed-repo"
git init -q "$seed_repo"
mkdir -p "$seed_repo/.agents"
cp "$run/protected-paths.conf.before" "$seed_repo/.agents/protected-paths.conf"
expect_guard 2 "Bash: first target in a repository with only the seed conf" \
  "$(bash_payload "echo x > $seed_repo/a.md; echo y > $fr/CLAUDE.md")"
nonrepo=$(mktemp -d)
expect_guard 2 "Bash: first target outside any repository" \
  "$(bash_payload "echo x > $nonrepo/a.md; echo y > $fr/CLAUDE.md")"
rmdir "$nonrepo"
# A cd earlier in the command moves where a relative target lands (#61): from
# an unrelated repository, from a subdirectory, and inside a subshell.
other_payload() { printf '%s' "$1" | jq -Rs --arg d "$2" '{tool_name:"Bash",cwd:$d,tool_input:{command:.}}'; }
mkdir -p "$fr/sub"
expect_guard 2 "Bash: cd into the install, then a relative write" \
  "$(other_payload "cd $fr && printf x > CLAUDE.md" "$seed_repo")"
expect_guard 2 "Bash: cd .. from a subdirectory, then a relative write" \
  "$(other_payload "cd .. && printf x > CLAUDE.md" "$fr/sub")"
expect_guard 2 "Bash: a relative write after cd inside a subshell" \
  "$(other_payload "(cd $fr && printf x > CLAUDE.md)" "$seed_repo")"
expect_guard 0 "Bash: cd into the install, then an unprotected relative write" \
  "$(other_payload "cd $fr && printf x > notes.md" "$seed_repo")"
expect_guard 2 "Bash: if cd into the install, then a relative write" \
  "$(other_payload "if cd '$fr'; then printf x > CLAUDE.md; fi" "$seed_repo")"
expect_guard 2 "Bash: pushd into the install, then a relative write" \
  "$(other_payload "pushd $fr >/dev/null && printf x > CLAUDE.md" "$seed_repo")"
expect_guard 2 "Bash: cd into a subdirectory, then a write to ../" \
  "$(other_payload "cd $fr/sub && printf x > ../CLAUDE.md" "$seed_repo")"
# A long chain of relative cds stays fast (one base per cd, not a doubling).
chain="cd sub"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do chain="$chain && cd .. && cd sub"; done
# The alarm turns a regression into a FAIL rather than a hang.
set +e
chain_output=$(other_payload "$chain && printf x > notes.md" "$fr" \
  | (cd "$fr" && perl -e 'alarm 10; exec @ARGV' "$fr/.agents/hooks/guard-protected-paths.sh") 2>&1)
chain_exit=$?
set -e
[ "$chain_exit" -eq 0 ] || { echo "FAIL: a long chain of relative cds returned $chain_exit (142 is the 10s alarm): $chain_output" >&2; exit 1; }
# A cd after a subshell's cd may still start from the outer destination.
expect_guard 2 "Bash: cd after a subshell's cd, then a relative write" \
  "$(other_payload "cd $fr/sub && (cd x) && cd .. && printf x > CLAUDE.md" "$seed_repo")"
# Parentheses in an argument do not hide the target of cp or sed -i.
expect_guard 2 "Bash: sed -i with a regex group" \
  "$(bash_payload "sed -i -E 's/(a)/b/' CLAUDE.md")"
expect_guard 2 "Bash: cp from a command substitution" \
  "$(bash_payload "cp \"\$(pwd)/x\" CLAUDE.md")"
expect_guard 2 "Bash: cp in a subshell with a spaced closing parenthesis" \
  "$(bash_payload "( cp a CLAUDE.md )")"
# A cd that opens a command substitution does not move the shell.
expect_guard 0 "Bash: cd inside a command substitution, then a relative write" \
  "$(bash_payload 'DIR=$(cd "$(dirname "$0")" && pwd); echo x > notes.md')"
# Ten package builds in subshells are judged well inside the hook timeout.
sib=
for n in 1 2 3 4 5 6 7 8 9 10; do sib="$sib (cd pkg$n && npm ci > i.log 2> ie.log && npm test > out.log 2> err.log);"; done
set +e
sib_output=$(bash_payload "$sib" \
  | (cd "$fr" && perl -e 'alarm 10; exec @ARGV' "$fr/.agents/hooks/guard-protected-paths.sh") 2>&1)
sib_exit=$?
set -e
[ "$sib_exit" -eq 0 ] || { echo "FAIL: ten subshell builds returned $sib_exit (142 is the 10s alarm): $sib_output" >&2; exit 1; }
# The eleventh sibling crosses the cap, which docs/safety.md states; a
# relative target is then refused rather than judged slowly.
expect_guard 2 "Bash: eleven subshell builds cross the cd cap" \
  "$(bash_payload "$sib (cd pkg11 && npm test > out.log);")"
case "$guard_output" in *'more cd destinations than the guard follows'*) ;; *) echo "FAIL: cap refusal did not say why: $guard_output" >&2; exit 1 ;; esac
# A destination that is not literal leaves a relative target unjudgeable.
expect_guard 2 "Bash: a relative write after cd to a variable" \
  "$(other_payload 'cd "$X" && printf x > notes.md' "$seed_repo")"
case "$guard_output" in *'cannot be read literally'*) ;; *) echo "FAIL: non-literal cd refusal did not say why: $guard_output" >&2; exit 1 ;; esac
expect_guard 2 "Bash: a relative write after cd -" \
  "$(other_payload "cd - && printf x > notes.md" "$seed_repo")"
expect_guard 0 "Bash: cd to a variable, then no write" \
  "$(other_payload 'cd "$X" && git status' "$seed_repo")"
# Ordinary spellings that reach a protected path without the literal path
# after the shell's own cwd (#73). Each refusal is paired with a near-miss that
# writes an unprotected file, so a guard that refused everything would fail.
expect_sub() { # <exit> <what> <command>
  expect_guard "$1" "Bash: $2" "$(other_payload "$3" "$fr/sub")"
}
# The conf lists more entries for these cases, and goes back after them.
printf '%s\n' 'deploy/*' 'CLAUDE notes.md' keep.md.bak locked sub/a/b/deep.md >> "$conf"
cdroot=$fr
for refused in \
  'X=1 cd .. && printf x > CLAUDE.md' \
  'a=`cd .. && printf x > CLAUDE.md`' \
  'a=`cd .. && cp x CLAUDE.md`' \
  'a=`cd .. && sed -i s/a/b/ CLAUDE.md`' \
  'a=`cd .. && tee CLAUDE.md`' \
  'a=`cp x ../CLAUDE.md`' \
  'a=`tee ../CLAUDE.md out.txt`' \
  $'a=`cd ..\nprintf x > CLAUDE.md`' \
  'echo `X=1 cd .. && printf x > CLAUDE.md`' \
  'echo `builtin cd .. && printf x > CLAUDE.md`' \
  'echo `command cd .. && printf x > CLAUDE.md`' \
  'printf x >| ../CLAUDE.md' \
  'cp -t .. CLAUDE.md' \
  'cp -t .. src.txt CLAUDE.md' \
  'cp --target-directory=.. CLAUDE.md' \
  'cp --target-directory .. CLAUDE.md' \
  'cp -t.. CLAUDE.md' \
  'cp -rt.. CLAUDE.md' \
  'cp -vt.. CLAUDE.md' \
  'cp -t "../deploy" x' \
  'cp -t ../deploy a b' \
  'cp -t ../locked x' \
  'cp -t ../deploy dir/' \
  'cp -t ../deploy -- -x' \
  'cp a ../CLAUDE.md 2>/dev/null' \
  'cp a ../CLAUDE.md > /dev/null' \
  'cp a ../CLAUDE.md>/dev/null' \
  'cp a ../CLAUDE.md> /dev/null' \
  $'cp\ta\t../CLAUDE.md' \
  'a=`sed -i s/a/b/ ../CLAUDE.md`' \
  'install -oroot a ../CLAUDE.md' \
  'install -gstaff a ../CLAUDE.md' \
  $'cp it\\\'s ../CLAUDE.md' \
  'cp a "../CLAUDE.md">/dev/null' \
  'tee "../CLAUDE.md">/dev/null' \
  'cp a ../"CLAUDE notes.md"' \
  'cp a \../CLAUDE.md' \
  $'cp a \\\n../CLAUDE.md' \
  $'printf x > \\\n../CLAUDE.md' \
  $'printf x | tee \\\n../CLAUDE.md' \
  'cp a ../CLAUDE.md \' \
  $'true;#\\\ncp a \\\n../CLAUDE.md' \
  $'true|#\\\ncp a \\\n../CLAUDE.md' \
  $'echo x #\\\ntee "t #" \\\n../CLAUDE.md' \
  $'echo x #\\\ncp "a #" \\\n../CLAUDE.md' \
  $'echo x #\\\ncp a\\ #b \\\n../CLAUDE.md' \
  $'echo x #\\\ntee \'\'#z \\\n../CLAUDE.md' \
  $'echo x #\\\ncp "y"#z \\\n../CLAUDE.md' \
  $'echo x #\\\ntee "a\\"b #" \\\n../CLAUDE.md' \
  $'echo x #\\\ntee a\r#z \\\n../CLAUDE.md' \
  $'c\\\nd a\ncd b && cp x deep.md' \
  $'c\\\nd '"$cdroot/sub/a"$'\ncd b && cp x deep.md' \
  $'pus\\\nhd a\ncd b && cp x deep.md' \
  $'true && cp a \\\n../CLAUDE.md' \
  $'cp a ../CLAU"\\\nDE.md"' \
  $'echo x #\\\ncp a ../CLAUDE.md' \
  $'echo x #\\\ncp a \\\n../CLAUDE.md' \
  $'# note\\\ncp a \\\n../CLAUDE.md' \
  $'echo x #\\\nc\\\np a ../CLAUDE.md' \
  $'echo x #\\\ntee \\\n../CLAUDE.md' \
  $'cp a \'x\' \\\n../CLAUDE.md' \
  $'echo it\\\'s\ncp a \\\n../CLAUDE.md' \
  $'echo "it\'s"\ncp a \\\n../CLAUDE.md' \
  $'echo "$(echo "it\'s")"\ncp a \\\n../CLAUDE.md' \
  $'echo $\'it\\\'s\'\ncp a \\\n../CLAUDE.md' \
  $'cp a \'\\\n../locked\'' \
  'cp a\< ../CLAUDE.md' \
  $'cp \'a\\\' ../CLAUDE.md' \
  'cp \a ../CLAUDE.md' \
  'cp a ../CLAUDE.md</dev/null' \
  'mv -Sbat a ../CLAUDE.md' \
  'install -ot a ../CLAUDE.md' \
  'cd `echo ..` && printf x > CLAUDE.md' \
  'ln -sf ../CLAUDE.md link' \
  'ln -sf src ../CLAUDE.md' \
  'ln -s -t /tmp/x ../CLAUDE.md' \
  'sed -i.bak s/a/b/ ../CLAUDE.md' \
  'sed -E -i s/a/b/ ../CLAUDE.md' \
  'sed --in-place s/a/b/ ../CLAUDE.md' \
  'sed -i.bak s/a/b/ ../keep.md' \
  'sed --in-place=.bak s/a/b/ ../keep.md' \
  'printf x | tee ../CLAUDE.md > /dev/null' \
  'printf x | tee ../CLAUDE.md out.txt' \
  'printf x | tee out.txt ../CLAUDE.md' \
  'tee -- ../CLAUDE.md' \
  'tee "../CLAUDE notes.md"' \
  'cp a "../CLAUDE notes.md"'; do
  expect_sub 2 "$refused" "$refused"
done
for allowed in \
  'X=1 cd .. && printf x > notes.md' \
  'a=`cd .. && printf x > notes.md`' \
  'a=`cd .. && cp x notes.md`' \
  'echo `X=1 cd .. && printf x > notes.md`' \
  'echo `builtin cd .. && printf x > notes.md`' \
  $'a=`cd ..\nprintf x > notes.md`' \
  'DIR=`cd "$X" && pwd`; printf x > notes.md' \
  'printf x >| out.txt' \
  'cp -t /tmp/x file' \
  'cp -t "/tmp/x" a' \
  'cp -t .. src.txt' \
  'cp -t .. src.txt src2.txt' \
  'cp -vt.. src.txt' \
  'cp -t ../deploy2 a' \
  'cp -t ../unlocked x' \
  'cp -t ../deploy2 dir/' \
  'cp -t .. -- -x' \
  'cp a out.txt>/dev/null' \
  $'cp a \\\nnotes.md' \
  $'cp a ..\\\\\n/CLAUDE.md' \
  $'ls \\\n -la\n(cd d1 && make) ; (cd d2 && make) ; (cd d3 && make) ; (cd d4 && make) ; (cd d5 && make) ; (cd d6 && make) ; (cd d7 && make) ; (cd d8 && make) ; (cd d9 && make) ; (cd d10 && make) ; cp a out.txt' \
  $'(cd d1 && make) ; (cd d2 && make) ; (cd d3 && make) ; (cd d4 && make) ; (cd d5 && make) ; (cd d6 && make) ; (cd d7 && make) ; (cd d8 && make) ; (cd d9 && make) ; (cd d10 && make) ;\nls \\\n -la; cp a out.txt' \
  'echo "x > y"' \
  'git commit -m "fix: a > b"' \
  $'cp a "b\'s file"' \
  'install -o root -m 644 a b' \
  $'sed -i \'\' s/a/b/ notes.md' \
  'cp a ../"CLAUDE notes two.md"' \
  'ln -sf a b' \
  'ln -s -t /tmp/x a b' \
  'sed -i.bak s/a/b/ notes.md' \
  'sed -i.bak s/a/b/ ../other.md' \
  'sed --in-place=.bak s/a/b/ ../other.md' \
  'printf x | tee out.txt > /dev/null' \
  'tee out.txt out2.txt' \
  'tee "../notes two.md"'; do
  expect_sub 0 "$allowed" "$allowed"
done
printf '%s\n' CLAUDE.md '*only-outer.md' > "$conf"
expect_guard 2 "Bash: a blank command" "$(bash_payload '   ')"
# A long command is scanned in near-linear time. Six thousand distinct
# redirection targets took 52 s with the earlier de-duplication and about 2 s
# now on bash 3.2 (macOS); the blank-command check once took minutes on its
# own. The alarm turns a regression into a FAIL rather than a hang; it leaves
# room for a machine that also runs the suite's other parts. The
# collaborative-Git guard shares the blank-command check, so it is timed too.
long=
for ((n = 0; n < 6000; n++)); do long="$long printf x > out$n.log;"; done
# One quoted line of 600 KB: the continuation join must not cost a step per
# character (BSD awk took minutes on such a line with a per-character loop).
wide="echo '$(head -c 600000 /dev/zero | tr '\0' a)'"
# 2 MB of continued lines then a plain one: the join must not grow a string
# per line (BSD awk went quadratic on that).
many=$(awk 'BEGIN { for (n = 0; n < 500000; n++) print "a \\" }')
many="$many"$'\n'"cp a out.txt"
# One clause of 1 MB made of 500,000 words, joined to a later line by a
# continuation: building a token a character at a time took 76 s on BSD awk.
tokens="echo \"$(awk 'BEGIN { for (n = 0; n < 500000; n++) printf "a " }')\" \\"$'\n'"cp a out.txt"
# A 3 MB word of escapes ending in a continuation: the comment test's gsub,
# quadratic in its matches on BSD awk, must skip a line with no `#`. Only the
# protected-paths guard takes it: the collaborative-Git guard's bash regex
# match is quadratic on one long word under glibc in a UTF-8 locale, a
# separate issue.
escapes="echo $(awk 'BEGIN { for (n = 0; n < 1500000; n++) printf "\\a" }')\\"$'\n'"cp a out.txt"
for long_text in "$long" "$wide" "$many" "$tokens" "$escapes"; do
for long_guard in guard-protected-paths.sh guard-collaborative-git.sh; do
  [ "$long_text" = "$escapes" ] && [ "$long_guard" = guard-collaborative-git.sh ] && continue
  set +e
  long_output=$(other_payload "$long_text" "$fr/sub" \
    | (cd "$fr/sub" && perl -e 'alarm 40; exec @ARGV' "$fr/.agents/hooks/$long_guard") 2>&1)
  long_exit=$?
  set -e
  [ "$long_exit" -eq 0 ] || { echo "FAIL: $long_guard returned $long_exit (142 is the 40s alarm) for a ${#long_text}-character command: $long_output" >&2; exit 1; }
done
done
rmdir "$fr/sub"
# A long text must not change the answer (#144). `grep -q` stops at its first
# match, so through a pipe under pipefail a long text with an early match read
# as no match. Each case runs three times, and every failing case is listed.
long_fails=0
# long_case <guard> <exit> <message> <what> <tool> <text>
long_case() {
  local n code
  printf '%s' "$6" | jq -Rs --arg t "$5" --arg d "$fr" '{tool_name:$t,cwd:$d,tool_input:{command:.}}' > "$run/long.json"
  for n in 1 2 3; do
    code=0
    (cd "$fr" && "$fr/.agents/hooks/$1" < "$run/long.json") > "$run/long.out" 2>&1 || code=$?
    [ "$code" -eq "$2" ] && { [ -z "$3" ] || grep -qF -- "$3" "$run/long.out"; } && continue
    echo "FAIL: $4: $1 returned $code, expected $2 ${3:+with '$3'}: $(tail -c 160 "$run/long.out")" >&2
    long_fails=$((long_fails + 1))
    return 0
  done
}
collab=guard-collaborative-git.sh
protected=guard-protected-paths.sh
# repeated <count> <line>: the line that many times.
repeated() { awk -v n="$1" -v line="$2" 'BEGIN { for (i = 0; i < n; i++) print line }'; }
for size in 70 300; do
  # 41 bytes a line: about that many KB.
  lines=$((size * 25))
  whole=$(repeated "$lines" 'echo filler line of forty characters now')
  half=$(repeated "$((lines / 2))" 'echo filler line of forty characters now')
  for refused in 'git push --force' 'git -c core.hooksPath=/dev/null commit'; do
    long_case "$collab" 2 'permanently agent-prohibited' "$size KB, '$refused' first" Bash "$refused"$'\n'"$whole"
    long_case "$collab" 2 'permanently agent-prohibited' "$size KB, '$refused' in the middle" Bash "$half"$'\n'"$refused"$'\n'"$half"
    long_case "$collab" 2 'permanently agent-prohibited' "$size KB, '$refused' last" Bash "$whole"$'\n'"$refused"
  done
  write='echo x > CLAUDE.md'
  long_case "$protected" 2 'protected-paths list' "$size KB, protected write first" Bash "$write"$'\n'"$whole"
  long_case "$protected" 2 'protected-paths list' "$size KB, protected write in the middle" Bash "$half"$'\n'"$write"$'\n'"$half"
  long_case "$protected" 2 'protected-paths list' "$size KB, protected write last" Bash "$whole"$'\n'"$write"
  body=$(repeated "$lines" '+filler line of forty characters in one')
  begin='*** Begin Patch'
  end='*** End Patch'
  valid="$begin"$'\n*** Update File: notes.md\n@@\n'"$body"$'\n'"$end"
  headers="$begin"$'\n'"$(repeated "$((size * 40))" '*** Update File: notes.md')"$'\n'"$end"
  for guard in "$collab" "$protected"; do
    long_case "$guard" 0 '' "$size KB, harmless command" Bash "$whole"
    long_case "$guard" 0 '' "$size KB, valid patch" apply_patch "$valid"
    long_case "$guard" 2 'did not contain diff' "$size KB, patch of file headers only" apply_patch "$headers"
  done
  long_case "$collab" 2 'deleting a file with apply_patch' "$size KB, Delete File at the top of a patch" apply_patch \
    "$begin"$'\n*** Delete File: notes.md\n*** Update File: other.md\n@@\n'"$body"$'\n'"$end"
  long_case "$protected" 2 'protected-paths list' "$size KB, Delete File of a protected path at the top" apply_patch \
    "$begin"$'\n*** Delete File: CLAUDE.md\n*** Update File: other.md\n@@\n'"$body"$'\n'"$end"
done
[ "$long_fails" -eq 0 ] || { echo "FAIL: $long_fails long-text case(s)" >&2; exit 1; }
# The guards parse when the environment asks bash for POSIX mode, which has no
# process substitution.
for guard in "$collab" "$protected"; do
  code=0
  (cd "$fr" && bash_payload 'ls' | POSIXLY_CORRECT=1 "$fr/.agents/hooks/$guard") > "$run/posix.out" 2>&1 || code=$?
  [ "$code" -eq 0 ] || { echo "FAIL: $guard under POSIXLY_CORRECT returned $code: $(cat "$run/posix.out")" >&2; exit 1; }
done
# And they need no temporary file to search a command: a here-string that bash
# cannot write reads as "no match". One command for each of the two pattern
# loops. macOS only, where the writes can be denied.
no_temp='(version 1)(allow default)(deny file-write* (subpath "/private/tmp") (subpath "/private/var"))'
if command -v sandbox-exec >/dev/null 2>&1 && sandbox-exec -p "$no_temp" true 2>/dev/null; then
  for refused in 'git push --force' 'git -c core.hooksPath=/dev/null commit'; do
    payload=$(bash_payload "$refused")
    code=0
    (cd "$fr" && printf '%s' "$payload" | TMPDIR=/private/tmp sandbox-exec -p "$no_temp" "$fr/.agents/hooks/$collab") \
      > "$run/no-temp.out" 2>&1 || code=$?
    [ "$code" -eq 2 ] || { echo "FAIL: with no temporary file the guard returned $code for '$refused': $(cat "$run/no-temp.out")" >&2; exit 1; }
  done
  echo "ok: a refused command is refused when no temporary file can be written"
else
  echo "skip: cannot deny temporary files here"
fi
# Nor may they allow anything when bash cannot open /dev/fd: a process
# substitution that fails to open reads as "no match" too. macOS only.
no_fd='(version 1)(allow default)(deny file-read* (subpath "/dev/fd"))'
if command -v sandbox-exec >/dev/null 2>&1 && sandbox-exec -p "$no_fd" true 2>/dev/null; then
  # no_fd_case <guard> <command>
  no_fd_case() {
    local code=0
    bash_payload "$2" > "$run/no-fd.json"
    (cd "$fr" && sandbox-exec -p "$no_fd" "$fr/.agents/hooks/$1" < "$run/no-fd.json") > "$run/no-fd.out" 2>&1 || code=$?
    [ "$code" -eq 2 ] && grep -qF 'process substitution is unavailable' "$run/no-fd.out" \
      || { echo "FAIL: without /dev/fd $1 returned $code for '$2': $(cat "$run/no-fd.out")" >&2; exit 1; }
  }
  no_fd_case "$collab" 'git push --force'
  no_fd_case "$collab" 'git -c core.hooksPath=/dev/null commit'
  no_fd_case "$protected" 'echo x > CLAUDE.md'
  echo "ok: the guards refuse when /dev/fd cannot be read"
else
  echo "skip: cannot deny /dev/fd here"
fi
# append-only: an existing file is refused, a new one is allowed, and a skipped
# (new-file) append-only entry must not hide a later entry that matches it.
mkdir -p "$fr/docs/snap"
: > "$fr/docs/snap/old.md"
printf '%s\n' 'append-only docs/snap/*' > "$conf"
expect_guard 2 "append-only glob, existing file" "$(write_payload "$fr/docs/snap/old.md")"
expect_guard 0 "append-only glob, new file" "$(write_payload "$fr/docs/snap/fresh.md")"
printf '%s\n' 'append-only docs/snap/*' 'docs/snap/new.md' > "$conf"
expect_guard 2 "new file matched by a later literal entry" "$(write_payload "$fr/docs/snap/new.md")"
printf '%s\n' CLAUDE.md '*only-outer.md' > "$conf"
# The Bash launcher's fallback must still judge a protected target: from an
# unrelated repository, a write to the session project's listed file is refused.
run_bash_launcher "$other" "$run/fresh" "echo y > $fr/CLAUDE.md"
case "$launcher_exit:$launcher_output" in
  2:*"is on this project's protected-paths list"*) ;;
  *) echo "FAIL: Bash launcher fallback let a protected write through ($launcher_exit): $launcher_output" >&2; exit 1 ;;
esac
# The launcher with neither a repository nor CLAUDE_PROJECT_DIR refuses.
nonrepo=$(mktemp -d)
run_launcher "$nonrepo" "" "$nonrepo/note.md"
rmdir "$nonrepo"
case "$launcher_exit:$launcher_output" in
  2:*'unable to resolve the Git repository root'*) ;;
  *) echo "FAIL: launcher without a repository or project dir returned $launcher_exit: $launcher_output" >&2; exit 1 ;;
esac
# A list the guard cannot read is a refusal, not an unprotected project.
if [ -r "$conf" ]; then
  chmod 000 "$conf"
  if [ ! -r "$conf" ]; then
    expect_guard 2 "unreadable conf" "$(write_payload "$fr/notes.md")"
    case "$guard_output" in *protected-paths.conf*) ;; *) chmod 644 "$conf"; echo "FAIL: unreadable-conf refusal did not name the conf: $guard_output" >&2; exit 1 ;; esac
  fi
  chmod 644 "$conf"
fi
# A list replaced by something that is not a regular file is a refusal too.
mv "$conf" "$run/conf.before-dir"
mkdir "$conf"
expect_guard 2 "conf that is a directory" "$(write_payload "$fr/notes.md")"
case "$guard_output" in *'not a regular file'*) ;; *) echo "FAIL: directory conf refusal did not say why: $guard_output" >&2; exit 1 ;; esac
rmdir "$conf"
mv "$run/conf.before-dir" "$conf"
cp "$run/protected-paths.conf.before" "$conf"
tree_check
fi

if [ "$SUITE_PART" = 2 ]; then # the installed self-check: guard wiring
cp "$run/fresh/AGENTS.md" "$run/consumer-seed.before"
printf '%s\n' '# Agent Instructions' 'Consumer-specific routing lives here.' > "$run/fresh/AGENTS.md"
(cd "$run/fresh" && bash .agents/hooks/check-collaborative-git.sh)
cp "$run/consumer-seed.before" "$run/fresh/AGENTS.md"
cmp "$run/consumer-seed.before" "$run/fresh/AGENTS.md"
claude_hook="$run/fresh/.claude/hooks/guard-collaborative-git.sh"
mv "$claude_hook" "$run/claude-guard-link.before"
ln -s /bin/true "$claude_hook"
if (cd "$run/fresh" && bash .agents/hooks/check-collaborative-git.sh) > "$run/claude-link-failure.log" 2>&1; then
  echo 'FAIL: repointed Claude guard link was accepted' >&2; exit 1
fi
grep -q 'Claude guard link target is wrong' "$run/claude-link-failure.log"
mv "$run/claude-guard-link.before" "$claude_hook"
[ "$(readlink "$claude_hook")" = ../../.agents/hooks/guard-collaborative-git.sh ]
cp "$run/fresh/.claude/settings.json" "$run/claude-settings.before"
jq '.hooks.PreToolUse[0].hooks[0].command = "bash .claude/hooks/guard-collaborative-git.sh && true"' \
  "$run/fresh/.claude/settings.json" > "$run/fresh/.claude/settings.json.mutated"
mv "$run/fresh/.claude/settings.json.mutated" "$run/fresh/.claude/settings.json"
if (cd "$run/fresh" && bash .agents/hooks/check-collaborative-git.sh) > "$run/claude-settings-failure.log" 2>&1; then
  echo 'FAIL: malformed Claude guard command was accepted' >&2; exit 1
fi
grep -q 'Claude PreToolUse guard is not wired' "$run/claude-settings-failure.log"
# `hooks` without `PreToolUse` is "no entry": only the self-check's message.
jq 'del(.hooks.PreToolUse)' "$run/claude-settings.before" > "$run/fresh/.claude/settings.json"
status=0
(cd "$run/fresh" && bash .agents/hooks/check-collaborative-git.sh) > "$run/claude-no-pretooluse.log" 2>&1 || status=$?
[ "$status" -eq 1 ] || { echo "FAIL: settings without PreToolUse: exit $status, expected 1" >&2; exit 1; }
grep -q 'Claude PreToolUse guard is not wired' "$run/claude-no-pretooluse.log"
if grep -q '^jq:' "$run/claude-no-pretooluse.log"; then
  echo 'FAIL: settings without PreToolUse leaked a jq error' >&2; cat "$run/claude-no-pretooluse.log" >&2; exit 1
fi
cp "$run/claude-settings.before" "$run/fresh/.claude/settings.json"
cmp "$run/claude-settings.before" "$run/fresh/.claude/settings.json"
mkdir -p "$run/fresh/docs/history"
printf '%s\n' 'Historical note: .agents/docs/git-commit.md' > "$run/fresh/docs/history/legacy-agent-paths.md"
(cd "$run/fresh" && bash .agents/hooks/check-collaborative-git.sh)
cp "$run/fresh/.codex/hooks.json" "$run/codex-hooks.before"
jq '.hooks.PreToolUse[0].hooks += [{"type":"command","command":"\"$(git rev-parse --show-toplevel)/.agents/hooks/guard-protected-paths.sh\"","timeout":30,"statusMessage":"Checking protected paths"}]' \
  "$run/fresh/.codex/hooks.json" > "$run/fresh/.codex/hooks.json.mutated"
mv "$run/fresh/.codex/hooks.json.mutated" "$run/fresh/.codex/hooks.json"
(cd "$run/fresh" && bash .agents/hooks/check-collaborative-git.sh)
jq '.hooks.PreToolUse[0].hooks += [.hooks.PreToolUse[0].hooks[0]]' \
  "$run/fresh/.codex/hooks.json" > "$run/fresh/.codex/hooks.json.mutated"
mv "$run/fresh/.codex/hooks.json.mutated" "$run/fresh/.codex/hooks.json"
if (cd "$run/fresh" && bash .agents/hooks/check-collaborative-git.sh) > "$run/codex-hooks-failure.log" 2>&1; then
  echo 'FAIL: duplicate Codex guard handler was accepted' >&2; exit 1
fi
grep -q 'Codex PreToolUse guard is not wired' "$run/codex-hooks-failure.log"
cp "$run/codex-hooks.before" "$run/fresh/.codex/hooks.json"
cmp "$run/codex-hooks.before" "$run/fresh/.codex/hooks.json"
jq '.hooks.PreToolUse[0].hooks[0].command |= sub("guard-collaborative-git.sh"; "missing-guard.sh")' \
  "$run/fresh/.codex/hooks.json" > "$run/fresh/.codex/hooks.json.mutated"
mv "$run/fresh/.codex/hooks.json.mutated" "$run/fresh/.codex/hooks.json"
if (cd "$run/fresh" && bash .agents/hooks/check-collaborative-git.sh) > "$run/codex-launcher-failure.log" 2>&1; then
  echo 'FAIL: malformed Codex launcher was accepted' >&2; exit 1
fi
grep -q 'Codex PreToolUse guard is not wired' "$run/codex-launcher-failure.log"
cp "$run/codex-hooks.before" "$run/fresh/.codex/hooks.json"
cmp "$run/codex-hooks.before" "$run/fresh/.codex/hooks.json"
cp "$run/fresh/.agents/hooks.json" "$run/agy-hooks.before"
jq '."friday-guards".enabled = true | ."disabled-group" = {"enabled":false,"PreToolUse":[]} | ."project-hooks" = {"PreToolUse":[{"matcher":"write_file","hooks":[{"type":"command","command":"true"}]}]}' \
  "$run/fresh/.agents/hooks.json" > "$run/fresh/.agents/hooks.json.mutated"
mv "$run/fresh/.agents/hooks.json.mutated" "$run/fresh/.agents/hooks.json"
(cd "$run/fresh" && bash .agents/hooks/check-collaborative-git.sh)
cp "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"
cmp "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"
mv "$run/fresh/.agents/hooks.json" "$run/agy-hooks.moved"
if (cd "$run/fresh" && bash .agents/hooks/check-collaborative-git.sh) > "$run/agy-hooks-missing-failure.log" 2>&1; then
  echo 'FAIL: missing agy hooks configuration was accepted' >&2; exit 1
fi
grep -q 'agy hooks configuration missing' "$run/agy-hooks-missing-failure.log"
mv "$run/agy-hooks.moved" "$run/fresh/.agents/hooks.json"
cmp "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"
printf '{not-json\n' > "$run/fresh/.agents/hooks.json"
if (cd "$run/fresh" && bash .agents/hooks/check-collaborative-git.sh) > "$run/agy-hooks-invalid-json-failure.log" 2>&1; then
  echo 'FAIL: invalid agy hooks JSON was accepted' >&2; exit 1
fi
grep -q 'agy hooks configuration is not valid JSON' "$run/agy-hooks-invalid-json-failure.log"
cp "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"
cmp "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"
jq '."friday-guards".PreToolUse[0].hooks[0].command |= sub("adapter_path=\"\\$repo_root/.agents/hooks/agy-pretool-adapter.sh\""; "adapter_path=\"$repo_root/.agents/hooks/other-adapter.sh\"")' \
  "$run/fresh/.agents/hooks.json" > "$run/fresh/.agents/hooks.json.mutated"
mv "$run/fresh/.agents/hooks.json.mutated" "$run/fresh/.agents/hooks.json"
if cmp -s "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"; then
  echo 'FAIL: agy hooks mutation did not apply' >&2; exit 1
fi
grep -Fq 'agy-pretool-adapter.sh' "$run/fresh/.agents/hooks.json"
if (cd "$run/fresh" && bash .agents/hooks/check-collaborative-git.sh) > "$run/agy-launcher-deny-only-failure.log" 2>&1; then
  echo 'FAIL: agy launcher mentioning adapter only in deny message was accepted' >&2; exit 1
fi
grep -q 'agy PreToolUse guard is not wired' "$run/agy-launcher-deny-only-failure.log"
cp "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"
cmp "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"
jq '."friday-guards".PreToolUse[0].matcher = "read_file"' \
  "$run/fresh/.agents/hooks.json" > "$run/fresh/.agents/hooks.json.mutated"
mv "$run/fresh/.agents/hooks.json.mutated" "$run/fresh/.agents/hooks.json"
if (cd "$run/fresh" && bash .agents/hooks/check-collaborative-git.sh) > "$run/agy-matcher-failure.log" 2>&1; then
  echo 'FAIL: wrong agy PreToolUse matcher was accepted' >&2; exit 1
fi
grep -q 'agy PreToolUse guard is not wired' "$run/agy-matcher-failure.log"
cp "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"
cmp "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"
jq '."friday-guards".PreToolUse[0].hooks[0].command |= sub("; exec bash \"\\$adapter_path\"$"; "; exit 0")' \
  "$run/fresh/.agents/hooks.json" > "$run/fresh/.agents/hooks.json.mutated"
mv "$run/fresh/.agents/hooks.json.mutated" "$run/fresh/.agents/hooks.json"
if cmp -s "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"; then
  echo 'FAIL: agy hooks mutation did not apply' >&2; exit 1
fi
if (cd "$run/fresh" && bash .agents/hooks/check-collaborative-git.sh) > "$run/agy-no-exec-failure.log" 2>&1; then
  echo 'FAIL: agy launcher without exec bash adapter_path was accepted' >&2; exit 1
fi
grep -q "agy launcher command differs from Friday's launcher" "$run/agy-no-exec-failure.log"
cp "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"
cmp "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"
jq '."friday-guards".enabled = false' \
  "$run/fresh/.agents/hooks.json" > "$run/fresh/.agents/hooks.json.mutated"
mv "$run/fresh/.agents/hooks.json.mutated" "$run/fresh/.agents/hooks.json"
if (cd "$run/fresh" && bash .agents/hooks/check-collaborative-git.sh) > "$run/agy-disabled-group-failure.log" 2>&1; then
  echo 'FAIL: disabled agy hook group was accepted' >&2; exit 1
fi
grep -q 'agy PreToolUse guard is not wired' "$run/agy-disabled-group-failure.log"
cp "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"
cmp "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"
jq '."friday-guards".PreToolUse[0].hooks[0].timeout = 10' \
  "$run/fresh/.agents/hooks.json" > "$run/fresh/.agents/hooks.json.mutated"
mv "$run/fresh/.agents/hooks.json.mutated" "$run/fresh/.agents/hooks.json"
if (cd "$run/fresh" && bash .agents/hooks/check-collaborative-git.sh) > "$run/agy-timeout-failure.log" 2>&1; then
  echo 'FAIL: agy hook with wrong timeout was accepted' >&2; exit 1
fi
grep -q 'agy PreToolUse guard is not wired' "$run/agy-timeout-failure.log"
cp "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"
cmp "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"
jq '.comment = "x"' \
  "$run/fresh/.agents/hooks.json" > "$run/fresh/.agents/hooks.json.mutated"
mv "$run/fresh/.agents/hooks.json.mutated" "$run/fresh/.agents/hooks.json"
if (cd "$run/fresh" && bash .agents/hooks/check-collaborative-git.sh) > "$run/agy-nonobject-entry-failure.log" 2>&1; then
  echo 'FAIL: non-object agy hooks entry was accepted' >&2; exit 1
fi
grep -q 'agy hooks configuration has a non-object group or non-boolean enabled field' "$run/agy-nonobject-entry-failure.log"
cp "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"
cmp "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"
jq '."friday-guards".enabled = "false"' \
  "$run/fresh/.agents/hooks.json" > "$run/fresh/.agents/hooks.json.mutated"
mv "$run/fresh/.agents/hooks.json.mutated" "$run/fresh/.agents/hooks.json"
if (cd "$run/fresh" && bash .agents/hooks/check-collaborative-git.sh) > "$run/agy-string-enabled-failure.log" 2>&1; then
  echo 'FAIL: non-boolean agy enabled field was accepted' >&2; exit 1
fi
grep -q 'agy hooks configuration has a non-object group or non-boolean enabled field' "$run/agy-string-enabled-failure.log"
cp "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"
cmp "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"
jq '."friday-guards".PreToolUse[0].hooks[0].command |= sub("export PATH; "; "export PATH; exit 0; ")' \
  "$run/fresh/.agents/hooks.json" > "$run/fresh/.agents/hooks.json.mutated"
mv "$run/fresh/.agents/hooks.json.mutated" "$run/fresh/.agents/hooks.json"
if cmp -s "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"; then
  echo 'FAIL: agy hooks mutation did not apply' >&2; exit 1
fi
if (cd "$run/fresh" && bash .agents/hooks/check-collaborative-git.sh) > "$run/agy-early-exit-failure.log" 2>&1; then
  echo 'FAIL: agy launcher with early exit 0 was accepted' >&2; exit 1
fi
grep -q "agy launcher command differs from Friday's launcher" "$run/agy-early-exit-failure.log"
cp "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"
cmp "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"
jq '."friday-guards".PreToolUse[0].hooks[0].command |= sub("export PATH; "; "export PATH; [ -n \"${SKIP_GUARD:-}\" ] && exit 0; ")' \
  "$run/fresh/.agents/hooks.json" > "$run/fresh/.agents/hooks.json.mutated"
mv "$run/fresh/.agents/hooks.json.mutated" "$run/fresh/.agents/hooks.json"
if cmp -s "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"; then
  echo 'FAIL: agy hooks mutation did not apply' >&2; exit 1
fi
if (cd "$run/fresh" && bash .agents/hooks/check-collaborative-git.sh) > "$run/agy-skip-guard-failure.log" 2>&1; then
  echo 'FAIL: agy launcher with SKIP_GUARD opt-out was accepted' >&2; exit 1
fi
grep -q "agy launcher command differs from Friday's launcher" "$run/agy-skip-guard-failure.log"
cp "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"
cmp "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"
# A launcher that differs is never run: an added command must not execute.
jq --arg marker "$run/agy-launcher-ran" '."friday-guards".PreToolUse[0].hooks[0].command |= sub("export PATH; "; "export PATH; : > \"" + $marker + "\"; ")' \
  "$run/fresh/.agents/hooks.json" > "$run/fresh/.agents/hooks.json.mutated"
mv "$run/fresh/.agents/hooks.json.mutated" "$run/fresh/.agents/hooks.json"
if cmp -s "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"; then
  echo 'FAIL: agy hooks mutation did not apply' >&2; exit 1
fi
if (cd "$run/fresh" && bash .agents/hooks/check-collaborative-git.sh) > "$run/agy-extra-command-failure.log" 2>&1; then
  echo 'FAIL: agy launcher with an added command was accepted' >&2; exit 1
fi
grep -q "agy launcher command differs from Friday's launcher" "$run/agy-extra-command-failure.log"
if [ -e "$run/agy-launcher-ran" ]; then
  echo "FAIL: the self-check ran a launcher that differs from Friday's" >&2; exit 1
fi
cp "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"
cmp "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"
jq '."friday-guards".PreToolUse[0].hooks[0].command |= sub("; exit 0; fi; exec bash"; "; exit 1; fi; exec bash")' \
  "$run/fresh/.agents/hooks.json" > "$run/fresh/.agents/hooks.json.mutated"
mv "$run/fresh/.agents/hooks.json.mutated" "$run/fresh/.agents/hooks.json"
if cmp -s "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"; then
  echo 'FAIL: agy hooks mutation did not apply' >&2; exit 1
fi
if (cd "$run/fresh" && bash .agents/hooks/check-collaborative-git.sh) > "$run/agy-adapter-exit1-failure.log" 2>&1; then
  echo 'FAIL: agy launcher exiting 1 on missing adapter was accepted' >&2; exit 1
fi
grep -q "agy launcher command differs from Friday's launcher" "$run/agy-adapter-exit1-failure.log"
cp "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"
cmp "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"
jq '."friday-guards".PreToolUse[0].hooks[0].command |= sub("for required in git bash;"; "for required in git;")' \
  "$run/fresh/.agents/hooks.json" > "$run/fresh/.agents/hooks.json.mutated"
mv "$run/fresh/.agents/hooks.json.mutated" "$run/fresh/.agents/hooks.json"
if cmp -s "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"; then
  echo 'FAIL: agy hooks mutation did not apply' >&2; exit 1
fi
if (cd "$run/fresh" && bash .agents/hooks/check-collaborative-git.sh) > "$run/agy-drop-bash-failure.log" 2>&1; then
  echo 'FAIL: agy launcher dropping bash from required check was accepted' >&2; exit 1
fi
grep -q "agy launcher command differs from Friday's launcher" "$run/agy-drop-bash-failure.log"
cp "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"
cmp "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"
jq '."friday-guards".PreToolUse[0].hooks[0].command |= sub("for required in git bash;"; "for required in bash;")' \
  "$run/fresh/.agents/hooks.json" > "$run/fresh/.agents/hooks.json.mutated"
mv "$run/fresh/.agents/hooks.json.mutated" "$run/fresh/.agents/hooks.json"
if cmp -s "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"; then
  echo 'FAIL: agy hooks mutation did not apply' >&2; exit 1
fi
if (cd "$run/fresh" && bash .agents/hooks/check-collaborative-git.sh) > "$run/agy-drop-git-failure.log" 2>&1; then
  echo 'FAIL: agy launcher dropping git from required check was accepted' >&2; exit 1
fi
grep -q "agy launcher command differs from Friday's launcher" "$run/agy-drop-git-failure.log"
cp "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"
cmp "$run/agy-hooks.before" "$run/fresh/.agents/hooks.json"
tree_check
fi

if [ "$SUITE_PART" = 3 ]; then # self-check: adapter, project check; reinstall
agy_adapter="$run/fresh/.agents/hooks/agy-pretool-adapter.sh"
mv "$agy_adapter" "$run/agy-adapter.before"
if (cd "$run/fresh" && bash .agents/hooks/check-collaborative-git.sh) > "$run/agy-adapter-missing-failure.log" 2>&1; then
  echo 'FAIL: missing agy adapter was accepted' >&2; exit 1
fi
grep -q 'agy adapter missing' "$run/agy-adapter-missing-failure.log"
mv "$run/agy-adapter.before" "$agy_adapter"
if [ -r "$agy_adapter" ]; then
  chmod 000 "$agy_adapter"
  if [ ! -r "$agy_adapter" ]; then
    if (cd "$run/fresh" && bash .agents/hooks/check-collaborative-git.sh) > "$run/agy-adapter-unreadable-failure.log" 2>&1; then
      chmod 755 "$agy_adapter"
      echo 'FAIL: unreadable agy adapter was accepted' >&2; exit 1
    fi
    chmod 755 "$agy_adapter"
    grep -q 'agy adapter is not readable' "$run/agy-adapter-unreadable-failure.log"
  else
    chmod 755 "$agy_adapter"
  fi
fi
cp "$run/fresh/.agents/AGENTS.md" "$run/active-router.before"
printf '%s\n' 'Legacy route: .agents/docs/git-commit.md' >> "$run/fresh/.agents/AGENTS.md"
if (cd "$run/fresh" && bash .agents/hooks/check-collaborative-git.sh) > "$run/active-router-failure.log" 2>&1; then
  echo 'FAIL: active legacy reference was accepted' >&2; exit 1
fi
grep -q 'stale reference to .agents/docs/git-commit.md' "$run/active-router-failure.log"
cp "$run/active-router.before" "$run/fresh/.agents/AGENTS.md"
cmp "$run/active-router.before" "$run/fresh/.agents/AGENTS.md"
project_check="$run/fresh/.agents/hooks/check-project-agent-integration.sh"
printf '%s\n' '#!/usr/bin/env bash' 'set -euo pipefail' 'touch .project-check-ran' > "$project_check"
chmod +x "$project_check"
(cd "$run/fresh" && bash .agents/hooks/check-collaborative-git.sh)
[ -f "$run/fresh/.project-check-ran" ]
printf '%s\n' '#!/usr/bin/env bash' 'exit 1' > "$project_check"
chmod +x "$project_check"
if (cd "$run/fresh" && bash .agents/hooks/check-collaborative-git.sh) > "$run/project-check-failure.log" 2>&1; then
  echo 'FAIL: failing project integration check was accepted' >&2; exit 1
fi
grep -q 'project integration check failed' "$run/project-check-failure.log"
printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$project_check"
chmod +x "$project_check"
(cd "$run/fresh" && bash .agents/hooks/check-collaborative-git.sh)
unlink "$project_check"
mkdir -p "$run/fresh/docs/temp/probe"
touch "$run/fresh/docs/temp/probe/file.md"
git -C "$run/fresh" check-ignore -v docs/temp/probe/file.md > "$run/ignore.log"
grep -q 'docs/temp/' "$run/ignore.log"
tree_check
printf 'local overlay\n' > "$run/fresh/local.txt"
printf '# local hook\n' > "$run/fresh/.agents/hooks/local.sh"
chmod 600 "$run/fresh/.agents/hooks/local.sh"
chmod 600 "$run/fresh/.agents/hooks/guard-collaborative-git.sh"
bash "$kit/install.sh" --working-tree --check "$run/fresh" > "$run/second-preview.log"
for rel in $expected; do grep -q "^IDENTICAL $rel$" "$run/second-preview.log"; done
[ ! -x "$run/fresh/.agents/hooks/guard-collaborative-git.sh" ]
bash "$kit/install.sh" --working-tree "$run/fresh" > "$run/reinstall.log"
[ -x "$run/fresh/.agents/hooks/guard-collaborative-git.sh" ]
[ ! -x "$run/fresh/.agents/hooks/local.sh" ]
[ "$(< "$run/fresh/local.txt")" = 'local overlay' ]
# The install ends by running the setup script the payload ships, so a fresh
# install already has the root CLAUDE.md pointer and the Claude Code Skill
# links, and running the script again has nothing left to do.
cmp "$kit/payload/CLAUDE.md" "$run/fresh/CLAUDE.md"
[ -x "$run/fresh/.agents/bin/setup.sh" ]
[ "$(git -C "$run/fresh" config --local core.hooksPath)" = .agents/githooks ]
[ "$(readlink "$run/fresh/.claude/skills/git-commit")" = ../../.agents/skills/git/commit ]
[ "$(readlink "$run/fresh/.claude/skills/git-create-pr")" = ../../.agents/skills/git/create-pr ]
[ "$(readlink "$run/fresh/.claude/skills/git-push")" = ../../.agents/skills/git/push ]
[ -f "$run/fresh/.claude/skills/git-commit/SKILL.md" ]
(cd "$run/fresh" && bash .agents/bin/setup.sh) > "$run/second-setup.log" 2>&1 \
  || { echo 'FAIL: a second setup run failed' >&2; cat "$run/second-setup.log" >&2; exit 1; }
grep -q 'nothing to change' "$run/second-setup.log" \
  || { echo 'FAIL: a second setup run did not say nothing to change' >&2; cat "$run/second-setup.log" >&2; exit 1; }
# Here, because a second argument is only refused for itself when the first is a
# target that would otherwise do.
reject "$run/fresh" extra
fi

if [ "$SUITE_PART" = 4 ]; then # refusals and the lock
target self-check-failure
mkdir -p "$run/self-check-failure/.agents/hooks"
printf '%s\n' '#!/usr/bin/env bash' 'exit 1' > "$run/self-check-failure/.agents/hooks/check-project-agent-integration.sh"
chmod +x "$run/self-check-failure/.agents/hooks/check-project-agent-integration.sh"
reject "$run/self-check-failure"
grep -q 'project integration check failed' "$run/rejection.log"
grep -q 'self-check FAILED' "$run/rejection.log"
for rel in $expected; do cmp "$kit/payload/$rel" "$run/self-check-failure/$rel"; done
[ "$(readlink "$run/self-check-failure/.claude/hooks/guard-collaborative-git.sh")" = ../../.agents/hooks/guard-collaborative-git.sh ]

target conflict
mkdir -p "$run/conflict/.claude"
printf 'local settings\n' > "$run/conflict/.claude/settings.json"
reject --check "$run/conflict"
grep -q '^CONFLICT .claude/settings.json ' "$run/rejection.log"
reject "$run/conflict"
[ ! -e "$run/conflict/AGENTS.md" ] && [ ! -e "$run/conflict/.agents" ]
[ "$(cat "$run/conflict/.claude/settings.json")" = 'local settings' ]

target codex-config-conflict
mkdir -p "$run/codex-config-conflict/.codex"
printf '%s\n' '[[hooks.PreToolUse]]' > "$run/codex-config-conflict/.codex/config.toml"
reject --check "$run/codex-config-conflict"
grep -q '^CONFLICT .codex/config.toml ' "$run/rejection.log"
reject "$run/codex-config-conflict"
[ ! -e "$run/codex-config-conflict/AGENTS.md" ] && [ ! -e "$run/codex-config-conflict/.agents" ]
[ ! -e "$run/codex-config-conflict/.codex/hooks.json" ]
[ ! -e "$run/codex-config-conflict/.codex/hooks/guard-collaborative-git.sh" ]
[ "$(cat "$run/codex-config-conflict/.codex/config.toml")" = '[[hooks.PreToolUse]]' ]

# A hook manager already in place is a conflict like any other: --check must
# report it, and a real install must refuse before it writes a single file.
# The installer used to find these only after copying the payload, while
# still printing "nothing was changed".
target hooks-path-conflict
git -C "$run/hooks-path-conflict" config core.hooksPath .husky/_
reject --check "$run/hooks-path-conflict"
grep -q '^CONFLICT core.hooksPath ' "$run/rejection.log"
reject "$run/hooks-path-conflict"
[ ! -e "$run/hooks-path-conflict/AGENTS.md" ] && [ ! -e "$run/hooks-path-conflict/.agents" ]
[ ! -e "$run/hooks-path-conflict/.friday-lock.json" ]
[ "$(git -C "$run/hooks-path-conflict" config core.hooksPath)" = .husky/_ ]

target git-hooks-conflict
printf '%s\n' '#!/bin/sh' 'exit 0' > "$run/git-hooks-conflict/.git/hooks/pre-commit"
reject --check "$run/git-hooks-conflict"
grep -q '^CONFLICT .git/hooks ' "$run/rejection.log"
reject "$run/git-hooks-conflict"
[ ! -e "$run/git-hooks-conflict/AGENTS.md" ] && [ ! -e "$run/git-hooks-conflict/.agents" ]
[ -z "$(git -C "$run/git-hooks-conflict" config core.hooksPath || true)" ]

target gitignore-conflict
printf 'local ignore rule\n' > "$run/gitignore-conflict/.gitignore"
reject --check "$run/gitignore-conflict"
grep -q '^CONFLICT .gitignore ' "$run/rejection.log"
reject "$run/gitignore-conflict"
[ ! -e "$run/gitignore-conflict/AGENTS.md" ] && [ ! -e "$run/gitignore-conflict/.agents" ]
[ "$(cat "$run/gitignore-conflict/.gitignore")" = 'local ignore rule' ]

# The Skill links setup.sh makes are checked by the same preflight: whatever
# setup would stop on is refused before a single file is written.
target skill-dir-conflict
mkdir -p "$run/skill-dir-conflict/.claude/skills/git-push"
printf 'mine\n' > "$run/skill-dir-conflict/.claude/skills/git-push/notes.txt"
reject --check "$run/skill-dir-conflict"
grep -q '^CONFLICT .claude/skills/git-push ' "$run/rejection.log"
reject "$run/skill-dir-conflict"
grep -q '^CONFLICT .claude/skills/git-push ' "$run/rejection.log"
[ ! -e "$run/skill-dir-conflict/AGENTS.md" ] && [ ! -e "$run/skill-dir-conflict/.agents" ]
[ ! -e "$run/skill-dir-conflict/.friday-lock.json" ]
[ -z "$(git -C "$run/skill-dir-conflict" config core.hooksPath || true)" ]
[ "$(cat "$run/skill-dir-conflict/.claude/skills/git-push/notes.txt")" = mine ]

target skill-link-elsewhere
mkdir -p "$run/skill-link-elsewhere/.claude/skills" "$run/skill-link-elsewhere/mine"
ln -s ../../mine "$run/skill-link-elsewhere/.claude/skills/git-commit"
reject --check "$run/skill-link-elsewhere"
grep -q '^CONFLICT .claude/skills/git-commit ' "$run/rejection.log"
reject "$run/skill-link-elsewhere"
[ ! -e "$run/skill-link-elsewhere/AGENTS.md" ] && [ ! -e "$run/skill-link-elsewhere/.agents" ]

target skill-parent-link
mkdir -p "$run/skill-parent-link/.claude" "$run/skill-parent-elsewhere"
ln -s "$run/skill-parent-elsewhere" "$run/skill-parent-link/.claude/skills"
reject --check "$run/skill-parent-link"
grep -q '^CONFLICT .claude/skills/git-commit (unsafe parent' "$run/rejection.log"
reject "$run/skill-parent-link"
[ ! -e "$run/skill-parent-link/AGENTS.md" ] && [ -z "$(ls -A "$run/skill-parent-elsewhere")" ]

# A correct link may already be there (it dangles until the install copies the
# Skill), and so may a dangling one pointing nowhere useful; neither blocks.
target skill-link-ok
mkdir -p "$run/skill-link-ok/.claude/skills"
ln -s ../../.agents/skills/git/push "$run/skill-link-ok/.claude/skills/git-push"
ln -s ../../.agents/skills/old/commit "$run/skill-link-ok/.claude/skills/git-commit"
bash "$kit/install.sh" --working-tree --check "$run/skill-link-ok" > "$run/skill-link-ok-preview.log"
grep -q '^IDENTICAL .claude/skills/git-push$' "$run/skill-link-ok-preview.log"
grep -q '^NEW .claude/skills/git-commit (replaces a dangling link' "$run/skill-link-ok-preview.log"
bash "$kit/install.sh" --working-tree "$run/skill-link-ok" > "$run/skill-link-ok.log"
[ "$(readlink "$run/skill-link-ok/.claude/skills/git-push")" = ../../.agents/skills/git/push ]
[ "$(readlink "$run/skill-link-ok/.claude/skills/git-commit")" = ../../.agents/skills/git/commit ]
[ -f "$run/skill-link-ok/.claude/skills/git-push/SKILL.md" ]
[ -f "$run/skill-link-ok/.claude/skills/git-commit/SKILL.md" ]

# Install must refuse every conflict setup would later stop on, including the
# ones that depend on what the copy itself will put there. Both modes refuse and
# neither writes a file.
refused() { # <target> <CONFLICT line prefix>
  reject --check "$run/$1"
  grep -q "^CONFLICT $2" "$run/rejection.log" || { echo "FAIL: --check did not report CONFLICT $2" >&2; exit 1; }
  reject "$run/$1"
  grep -q "^CONFLICT $2" "$run/rejection.log" || { echo "FAIL: install did not report CONFLICT $2" >&2; exit 1; }
  [ ! -e "$run/$1/AGENTS.md" ] && [ ! -e "$run/$1/CLAUDE.md" ] && [ ! -e "$run/$1/.agents/AGENTS.md" ] \
    && [ ! -e "$run/$1/.agents/skills/git" ] && [ ! -e "$run/$1/.friday-lock.json" ] \
    || { echo "FAIL: a refused install wrote into $1" >&2; exit 1; }
  [ -z "$(git -C "$run/$1" config --local core.hooksPath || true)" ]
}

target skill-own-dir
mkdir -p "$run/skill-own-dir/.agents/skills/mine" "$run/skill-own-dir/.claude/skills/mine"
printf -- '---\ndescription: theirs\n---\n' > "$run/skill-own-dir/.agents/skills/mine/SKILL.md"
refused skill-own-dir '.claude/skills/mine (exists and is not a symlink)'

target skill-own-name
mkdir -p "$run/skill-own-name/.agents/skills/mine"
printf -- '---\nname: git-commit\n---\n' > "$run/skill-own-name/.agents/skills/mine/SKILL.md"
refused skill-own-name '.claude/skills/git-commit (declared by more than one Skill: .agents/skills/git/commit, .agents/skills/mine'

# A dangling link becomes live once the install creates what it points at.
target skill-dangling-becomes-live
mkdir -p "$run/skill-dangling-becomes-live/.claude/skills"
ln -s ../../.agents/docs "$run/skill-dangling-becomes-live/.claude/skills/git-push"
refused skill-dangling-becomes-live '.claude/skills/git-push (points to ../../.agents/docs'

# A dangling link of a form setup never writes is not setup's to replace.
target skill-dangling-foreign
mkdir -p "$run/skill-dangling-foreign/.claude/skills"
ln -s ../../nowhere "$run/skill-dangling-foreign/.claude/skills/git-push"
refused skill-dangling-foreign '.claude/skills/git-push (a dangling link to ../../nowhere'

# The effective core.hooksPath counts, from whichever scope it comes.
target hooks-path-global
printf '[core]\n\thooksPath = .husky/_\n' > "$run/global-husky.gitconfig"
( export GIT_CONFIG_GLOBAL="$run/global-husky.gitconfig"; refused hooks-path-global 'core.hooksPath (already set to '"'"'.husky/_'"'"'' )

target git-hooks-symlink
ln -s "$run" "$run/git-hooks-symlink/.git/hooks/pre-commit"
refused git-hooks-symlink '.git/hooks '

target parent-link
mkdir -p "$run/outside"
ln -s "$run/outside" "$run/parent-link/.agents"
reject "$run/parent-link"
[ ! -e "$run/outside/hooks" ] && [ ! -e "$run/parent-link/AGENTS.md" ]

target file-link
mkdir -p "$run/file-link/.claude"
printf 'outside content\n' > "$run/outside/settings.json"
ln -s "$run/outside/settings.json" "$run/file-link/.claude/settings.json"
reject "$run/file-link"
[ ! -e "$run/file-link/AGENTS.md" ]
[ "$(cat "$run/outside/settings.json")" = 'outside content' ]

target dangling
mkdir -p "$run/dangling/.claude/hooks"
ln -s "$run/absent" "$run/dangling/.claude/hooks/guard-collaborative-git.sh"
reject "$run/dangling"
[ -L "$run/dangling/.claude/hooks/guard-collaborative-git.sh" ]
[ ! -e "$run/dangling/AGENTS.md" ]

target type-conflict
mkdir -p "$run/type-conflict/AGENTS.md"
reject "$run/type-conflict"
[ ! -e "$run/type-conflict/.agents" ]

target linked-worktree-main
git -C "$run/linked-worktree-main" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init
git -C "$run/linked-worktree-main" worktree add -q "$run/linked-worktree" -b wt
reject --check "$run/linked-worktree"
grep -q 'is a linked worktree' "$run/rejection.log"
reject "$run/linked-worktree"
grep -q 'is a linked worktree' "$run/rejection.log"
[ ! -e "$run/linked-worktree/AGENTS.md" ]
[ ! -e "$run/linked-worktree/.agents" ]
[ -z "$(git -C "$run/linked-worktree-main" config core.hooksPath || true)" ]

reject --unknown
reject "$kit"
reject "$run/outside"

# Keep dirname available so this fails at the jq preflight, not earlier.
target missing-jq
mkdir -p "$run/no-jq-bin"
ln -s /usr/bin/dirname "$run/no-jq-bin/dirname"
if PATH="$run/no-jq-bin" /bin/bash "$kit/install.sh" --working-tree "$run/missing-jq" > "$run/missing-jq.log" 2>&1; then
  echo 'FAIL: missing prerequisite accepted' >&2; exit 1
fi
grep -q "'jq' is required" "$run/missing-jq.log"
[ ! -e "$run/missing-jq/AGENTS.md" ] && [ ! -e "$run/missing-jq/.agents" ]
# --- the lock the install writes ---------------------------------------------
# Assert all three states, not only the happy one. Three plainly wrong
# implementations have passed a suite here before, each time because the suite
# only ever checked that the right thing reported right.
target lock
/bin/bash "$kit/install.sh" --working-tree "$run/lock" > "$run/lock.log" 2>&1
[ -f "$run/lock/.friday-lock.json" ] || { echo 'FAIL: install wrote no lock' >&2; exit 1; }
jq -e . "$run/lock/.friday-lock.json" >/dev/null || { echo 'FAIL: lock is not valid JSON' >&2; exit 1; }
/bin/bash "$kit/bin/friday-lock" check "$run/lock" | grep -q 'status: in sync' \
  || { echo 'FAIL: a fresh install does not check in sync' >&2; exit 1; }

printf '\n# drift\n' >> "$run/lock/.agents/docs/testing.md"
if /bin/bash "$kit/bin/friday-lock" check "$run/lock" > "$run/lock-drift.log" 2>&1; then
  echo 'FAIL: an edited managed-core file still reported success' >&2; exit 1
fi
grep -q 'status: drifted' "$run/lock-drift.log" || { echo 'FAIL: edit not reported as drifted' >&2; exit 1; }
grep -q 'agents/docs/testing.md' "$run/lock-drift.log" || { echo 'FAIL: drift did not name the file' >&2; exit 1; }
cp "$kit/payload/.agents/docs/testing.md" "$run/lock/.agents/docs/testing.md"

rm "$run/lock/.agents/githooks/commit-msg"
if /bin/bash "$kit/bin/friday-lock" check "$run/lock" > "$run/lock-missing.log" 2>&1; then
  echo 'FAIL: a missing managed-core file still reported success' >&2; exit 1
fi
grep -q 'missing' "$run/lock-missing.log" || { echo 'FAIL: missing file not reported as missing' >&2; exit 1; }
echo "PASS: lock written on install; drift and deletion are both refused"
fi
part_done "$1"
