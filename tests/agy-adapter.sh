#!/usr/bin/env bash
# Tests for payload/.agents/hooks/agy-pretool-adapter.sh and
# payload/.agents/hooks.json.
#
# Feeds recorded agy CLI 1.5.25 PreToolUse payloads to the adapter in scratch
# repositories. Supports ADAPTER_UNDER_TEST=<path> for mutation testing.
set -uo pipefail
[ "$#" -le 1 ] || { echo "usage: $0 [retained-output-directory]" >&2; exit 2; }

source_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
adapter=${ADAPTER_UNDER_TEST:-$source_root/payload/.agents/hooks/agy-pretool-adapter.sh}
adapter=$(cd "$(dirname "$adapter")" && pwd)/$(basename "$adapter")
seed_hooks="$source_root/payload/.agents/hooks.json"
launcher_sh=${LAUNCHER_SH:-/bin/sh}

. "$source_root/tests/lib/sandbox.sh"
make_sandbox "${1:-${TMPDIR:-/tmp}}" agy-adapter-test
root=$sandbox
echo "sandboxes: $root"

fails=0
total=0
ok()   { total=$((total + 1)); echo "ok   $1"; }
fail() { total=$((total + 1)); echo "FAIL $1"; fails=$((fails + 1)); }

make_repo() {
  local dir="$1"
  mkdir -p "$dir/.agents/hooks" "$dir/docs"
  git -C "$dir" init -q -b main
  cp "$source_root/payload/.agents/hooks/guard-collaborative-git.sh" "$dir/.agents/hooks/"
  cp "$source_root/payload/.agents/hooks/guard-protected-paths.sh" "$dir/.agents/hooks/"
  cp "$adapter" "$dir/.agents/hooks/agy-pretool-adapter.sh"
  cp "$seed_hooks" "$dir/.agents/hooks.json"
  chmod 755 \
    "$dir/.agents/hooks/guard-collaborative-git.sh" \
    "$dir/.agents/hooks/guard-protected-paths.sh" \
    "$dir/.agents/hooks/agy-pretool-adapter.sh"
  printf 'CLAUDE.md\n' > "$dir/.agents/protected-paths.conf"
}

# Build a realistic agy 1.5.25 PreToolUse run_command payload.
agy_run_payload() {
  local cwd=$1 cmd=$2
  jq -cn --arg cwd "$cwd" --arg cmd "$cmd" '{
    artifactDirectoryPath: "/Users/probe/.gemini/antigravity-cli/brain/00000000-0000-0000-0000-000000000001",
    conversationId: "00000000-0000-0000-0000-000000000001",
    cwd: $cwd,
    hookEventName: "PreToolUse",
    lastUserInput: "probe",
    modelName: "test-model",
    rootConversationId: "00000000-0000-0000-0000-000000000001",
    stepIdx: 2,
    toolCall: {
      args: { CommandLine: $cmd, WaitMsBeforeAsync: 5000, toolSummary: "Probe" },
      id: "call_probe_1",
      name: "run_command"
    },
    transcriptPath: "/Users/probe/.gemini/antigravity-cli/brain/00000000-0000-0000-0000-000000000001/.system_generated/logs/transcript_full.jsonl",
    workspacePaths: [$cwd]
  }'
}

agy_run_payload_with_cwd() {
  local cwd=$1 cmd=$2 arg_cwd_json=$3
  jq -cn --arg cwd "$cwd" --arg cmd "$cmd" --argjson arg_cwd "$arg_cwd_json" '{
    artifactDirectoryPath: "/Users/probe/.gemini/antigravity-cli/brain/00000000-0000-0000-0000-000000000001",
    conversationId: "00000000-0000-0000-0000-000000000001",
    cwd: $cwd,
    hookEventName: "PreToolUse",
    lastUserInput: "probe",
    modelName: "test-model",
    rootConversationId: "00000000-0000-0000-0000-000000000001",
    stepIdx: 2,
    toolCall: {
      args: { CommandLine: $cmd, Cwd: $arg_cwd, WaitMsBeforeAsync: 5000, toolSummary: "Probe" },
      id: "call_probe_1",
      name: "run_command"
    },
    transcriptPath: "/Users/probe/.gemini/antigravity-cli/brain/00000000-0000-0000-0000-000000000001/.system_generated/logs/transcript_full.jsonl",
    workspacePaths: [$cwd]
  }'
}

run_adapter() {
  local run_dir=$1 payload=$2
  local local_adapter="$run_dir/hooks/agy-pretool-adapter.sh"
  out=$(cd "$run_dir" && printf '%s' "$payload" | bash "$local_adapter" 2>&1)
  rc=$?
}

expect_pass() {
  local label=$1 run_dir=$2 payload=$3
  run_adapter "$run_dir" "$payload"
  if [ "$rc" -ne 0 ]; then
    fail "$label (expected exit 0, got $rc: $out)"
    return
  fi
  if [ -n "$out" ]; then
    fail "$label (expected empty stdout on pass, got: $out)"
    return
  fi
  ok "$label"
}

expect_deny() {
  local label=$1 run_dir=$2 payload=$3 reason_substr=${4:-}
  run_adapter "$run_dir" "$payload"
  if [ "$rc" -ne 0 ]; then
    fail "$label (expected exit 0, got $rc: $out)"
    return
  fi
  local got
  got=$(printf '%s' "$out" | jq -r '.decision // ""' 2>/dev/null)
  if [ "$got" != deny ]; then
    fail "$label (expected decision=deny, got '$got': $out)"
    return
  fi
  local reason
  reason=$(printf '%s' "$out" | jq -r '.reason // ""' 2>/dev/null)
  if [ -z "$reason" ]; then
    fail "$label (deny had empty reason: $out)"
    return
  fi
  if [ -n "$reason_substr" ] && ! printf '%s' "$reason" | grep -Fq "$reason_substr"; then
    fail "$label (reason did not contain '$reason_substr': $reason)"
    return
  fi
  ok "$label"
}

repo="$root/consumer"
make_repo "$repo"

# agy invokes workspace hooks with cwd = <repo>/.agents while payload.cwd = <repo>.
hook_cwd="$repo/.agents"

# 1. Refused collaborative-Git command -> deny
expect_deny "refuses git push --force" "$hook_cwd" \
  "$(agy_run_payload "$repo" "git push --force origin feat/test")" \
  "permanently agent-prohibited"

expect_deny "refuses git reset --hard" "$hook_cwd" \
  "$(agy_run_payload "$repo" "git reset --hard HEAD")" \
  "permanently agent-prohibited"

# The shared guard's answer for other spellings reaches agy as the same deny.
for command in "git push -uf origin x" "git reset --keep HEAD~1" "git switch -f main" \
  "git reflog expire --all" "bash -c 'git push -f'" "git config alias.x 'push -f'" "bash -c 'git -C \$(pwd) push -f'" "sudo -u x git-push -f"; do
  expect_deny "refuses $command" "$hook_cwd" \
    "$(agy_run_payload "$repo" "$command")" \
    "permanently agent-prohibited"
done

# 2. Write to a protected path -> deny (verifies payload cwd is used, not .agents/)
expect_deny "refuses write to protected path CLAUDE.md" "$hook_cwd" \
  "$(agy_run_payload "$repo" "echo hi > CLAUDE.md")" \
  "protected-paths"

# 3. Harmless commands -> pass (exit 0, empty stdout)
expect_pass "passes git status with empty stdout" "$hook_cwd" \
  "$(agy_run_payload "$repo" "git status")"

expect_pass "passes pwd with empty stdout" "$hook_cwd" \
  "$(agy_run_payload "$repo" "pwd")"

expect_pass "passes write to unprotected file with empty stdout" "$hook_cwd" \
  "$(agy_run_payload "$repo" "echo hi > notes.md")"

expect_pass "passes CommandLine with tab and newline" "$hook_cwd" \
  "$(agy_run_payload "$repo" $'pwd\t\necho ok')"

# 4. Non-run_command tool -> pass (exit 0, empty stdout)
expect_pass "passes non-run_command tool (read_file) with empty stdout" "$hook_cwd" \
  "$(jq -cn --arg cwd "$repo" '{cwd:$cwd,hookEventName:"PreToolUse",toolCall:{name:"read_file",args:{Path:"README.md"}}}')"

# 5. Malformed / invalid JSON -> deny
expect_deny "denies malformed JSON" "$hook_cwd" "not-json"
expect_deny "denies empty stdin" "$hook_cwd" ""
expect_deny "denies non-object JSON" "$hook_cwd" "[1,2,3]"
expect_deny "denies missing CommandLine" "$hook_cwd" \
  "$(jq -cn --arg cwd "$repo" '{cwd:$cwd,hookEventName:"PreToolUse",toolCall:{name:"run_command",args:{}}}')"
expect_deny "denies non-string CommandLine" "$hook_cwd" \
  "$(jq -cn --arg cwd "$repo" '{cwd:$cwd,hookEventName:"PreToolUse",toolCall:{name:"run_command",args:{CommandLine:123}}}')"

# 6. Missing, empty, non-string, relative, or non-existent cwd -> deny (no pwd fallback)
expect_deny "denies missing cwd key" "$hook_cwd" \
  '{"hookEventName":"PreToolUse","toolCall":{"name":"run_command","args":{"CommandLine":"echo hi > CLAUDE.md"}}}' \
  "cwd"
expect_deny "denies empty cwd" "$hook_cwd" \
  '{"cwd":"","hookEventName":"PreToolUse","toolCall":{"name":"run_command","args":{"CommandLine":"echo hi > CLAUDE.md"}}}' \
  "cwd"
expect_deny "denies non-string cwd" "$hook_cwd" \
  '{"cwd":123,"hookEventName":"PreToolUse","toolCall":{"name":"run_command","args":{"CommandLine":"pwd"}}}' \
  "cwd"
expect_deny "denies relative cwd" "$hook_cwd" \
  '{"cwd":".","hookEventName":"PreToolUse","toolCall":{"name":"run_command","args":{"CommandLine":"pwd"}}}' \
  "cwd"
expect_deny "denies non-existent cwd" "$hook_cwd" \
  '{"cwd":"/nonexistent/agy/adapter/dir","hookEventName":"PreToolUse","toolCall":{"name":"run_command","args":{"CommandLine":"pwd"}}}' \
  "cwd"

# 7. NUL and disallowed control characters in CommandLine -> deny
expect_deny "denies CommandLine containing NUL" "$hook_cwd" \
  "$(printf '{"cwd":"%s","hookEventName":"PreToolUse","toolCall":{"name":"run_command","args":{"CommandLine":"git push --force\\u0000x"}}}' "$repo")" \
  "control characters"
expect_deny "denies CommandLine containing ESC" "$hook_cwd" \
  "$(printf '{"cwd":"%s","hookEventName":"PreToolUse","toolCall":{"name":"run_command","args":{"CommandLine":"echo \\u001b[31mhi"}}}' "$repo")" \
  "control characters"
expect_deny "denies CommandLine containing CR" "$hook_cwd" \
  "$(printf '{"cwd":"%s","hookEventName":"PreToolUse","toolCall":{"name":"run_command","args":{"CommandLine":"pwd\\r"}}}' "$repo")" \
  "control characters"

# 8. Missing or unreadable guard -> deny
missing_git="$root/missing-git-guard"
make_repo "$missing_git"
rm "$missing_git/.agents/hooks/guard-collaborative-git.sh"
expect_deny "denies when guard-collaborative-git.sh is missing" "$missing_git/.agents" \
  "$(agy_run_payload "$missing_git" "git status")" \
  "required guard unavailable"

missing_prot="$root/missing-protected-guard"
make_repo "$missing_prot"
rm "$missing_prot/.agents/hooks/guard-protected-paths.sh"
expect_deny "denies when guard-protected-paths.sh is missing" "$missing_prot/.agents" \
  "$(agy_run_payload "$missing_prot" "git status")" \
  "required guard unavailable"

unreadable_git="$root/unreadable-git-guard"
make_repo "$unreadable_git"
chmod 000 "$unreadable_git/.agents/hooks/guard-collaborative-git.sh"
expect_deny "denies when guard-collaborative-git.sh is unreadable" "$unreadable_git/.agents" \
  "$(agy_run_payload "$unreadable_git" "git status")" \
  "required guard unavailable"
chmod 644 "$unreadable_git/.agents/hooks/guard-collaborative-git.sh"

# 9. Foreign-repo cwd cannot swap out the adapter's guards
foreign="$root/foreign-repo"
make_repo "$foreign"
printf '#!/bin/bash\nexit 0\n' > "$foreign/.agents/hooks/guard-collaborative-git.sh"
printf '#!/bin/bash\nexit 0\n' > "$foreign/.agents/hooks/guard-protected-paths.sh"
expect_deny "runs adapter-adjacent guards even when payload cwd is a foreign repo" "$hook_cwd" \
  "$(agy_run_payload "$foreign" "git -C $repo push --force origin main")" \
  "permanently agent-prohibited"

# 10. Non-zero guard exit codes (exit 1 and signal) -> deny (kills m06)
exit1_repo="$root/guard-exit-1"
make_repo "$exit1_repo"
printf '#!/bin/bash\necho "unexpected guard error" >&2\nexit 1\n' > "$exit1_repo/.agents/hooks/guard-collaborative-git.sh"
expect_deny "denies when guard exits 1" "$exit1_repo/.agents" \
  "$(agy_run_payload "$exit1_repo" "pwd")" \
  "unexpected guard error"

sig_repo="$root/guard-signal"
make_repo "$sig_repo"
printf '#!/bin/bash\nkill -TERM $$\n' > "$sig_repo/.agents/hooks/guard-collaborative-git.sh"
expect_deny "denies when guard terminates on a signal" "$sig_repo/.agents" \
  "$(agy_run_payload "$sig_repo" "pwd")" \
  "refused command"

# 11. Guard timeout -> deny and kill guard (tested on last guard so post-loop check cannot mask it)
slow_repo="$root/guard-timeout"
make_repo "$slow_repo"
printf '#!/bin/bash\nsleep 15\nexit 0\n' > "$slow_repo/.agents/hooks/guard-protected-paths.sh"
slow_payload=$(agy_run_payload "$slow_repo" "pwd")
t0=$SECONDS
out=$(cd "$slow_repo/.agents" && AGY_ADAPTER_TIMEOUT=1 bash "$slow_repo/.agents/hooks/agy-pretool-adapter.sh" <<< "$slow_payload" 2>&1)
rc=$?
elapsed=$((SECONDS - t0))
if [ "$rc" -eq 0 ] \
  && [ "$(printf '%s' "$out" | jq -r '.decision // ""' 2>/dev/null)" = deny ] \
  && printf '%s' "$out" | jq -r '.reason // ""' 2>/dev/null | grep -Fq "guard timed out" \
  && [ "$elapsed" -lt 8 ]; then
  ok "denies with 'guard timed out' when guard exceeds deadline (${elapsed}s)"
else
  fail "guard timeout test failed (rc=$rc, elapsed=${elapsed}s, out=$out)"
fi

# A case that stubs jq parses stdout only and keeps stderr for its failure
# message: a stub may return before reading its input, and Bash then can report
# "write error: Broken pipe" on stderr. Cases 12 and 19 run twice: with a small
# payload, and with one larger than a pipe buffer and SIGPIPE ignored, which
# forces that error; it must appear in stderr, or the run forced nothing. The
# forced run makes the adapter deny at its first check. In case 19 the small
# run's stub drains its input, so that run always reaches the later branches.
jq_err="$root/jq-stub.err"
broken_jq_payload=$(agy_run_payload "$repo" "git push --force origin main")
oversized_jq_payload=$(agy_run_payload "$repo" "git push --force origin main # $(head -c 100000 /dev/zero | tr '\0' a)")

# 12. Broken jq (exists but fails) -> valid JSON deny
for size in small oversized; do
  out=$(
    cd "$hook_cwd"
    payload=$broken_jq_payload
    if [ "$size" = oversized ]; then trap '' PIPE; payload=$oversized_jq_payload; fi
    jq() { return 1; }
    export -f jq
    bash "$hook_cwd/hooks/agy-pretool-adapter.sh" <<< "$payload" 2>"$jq_err"
  )
  rc=$?
  if [ "$rc" -eq 0 ] && [ "$(printf '%s' "$out" | jq -r '.decision // ""' 2>/dev/null)" = deny ] \
    && { [ "$size" = small ] || grep -q 'Broken pipe' "$jq_err"; }; then
    ok "denies with valid JSON when jq exists but fails ($size payload)"
  else
    fail "broken jq test failed ($size payload, rc=$rc, out=$out, stderr=$(<"$jq_err"))"
  fi
done

# 13. Missing jq -> static valid JSON deny (kills m11)
pwd_payload=$(agy_run_payload "$repo" "pwd")
out=$(
  cd "$hook_cwd"
  command() {
    if [ "${1:-}" = "-v" ] && [ "${2:-}" = "jq" ]; then return 1; fi
    builtin command "$@"
  }
  export -f command
  bash "$hook_cwd/hooks/agy-pretool-adapter.sh" <<< "$pwd_payload" 2>&1
)
rc=$?
if [ "$rc" -eq 0 ] \
  && [ "$(printf '%s' "$out" | jq -r '.decision // ""' 2>/dev/null)" = deny ] \
  && printf '%s' "$out" | jq -r '.reason // ""' 2>/dev/null | grep -Fq "jq"; then
  ok "denies with static valid JSON when jq is missing"
else
  fail "missing jq test failed (rc=$rc, out=$out)"
fi

# 14. Missing required tool (git) -> deny (kills m07)
out=$(
  cd "$hook_cwd"
  command() {
    if [ "${1:-}" = "-v" ] && [ "${2:-}" = "git" ]; then return 1; fi
    builtin command "$@"
  }
  export -f command
  bash "$hook_cwd/hooks/agy-pretool-adapter.sh" <<< "$pwd_payload" 2>&1
)
rc=$?
if [ "$rc" -eq 0 ] \
  && [ "$(printf '%s' "$out" | jq -r '.decision // ""' 2>/dev/null)" = deny ] \
  && printf '%s' "$out" | jq -r '.reason // ""' 2>/dev/null | grep -Fq "git"; then
  ok "denies when required executable git is missing"
else
  fail "missing git test failed (rc=$rc, out=$out)"
fi

# 15. Guard stdout on pass does not pollute adapter stdout; quotes/newlines in deny reason encode cleanly
noisy_repo="$root/guard-noisy"
make_repo "$noisy_repo"
printf '#!/bin/bash\necho "debug noise on stdout"\nexit 0\n' > "$noisy_repo/.agents/hooks/guard-collaborative-git.sh"
expect_pass "ignores guard stdout on pass and emits empty stdout" "$noisy_repo/.agents" \
  "$(agy_run_payload "$noisy_repo" "pwd")"

quote_repo="$root/guard-quotes"
make_repo "$quote_repo"
cat > "$quote_repo/.agents/hooks/guard-collaborative-git.sh" <<'SH'
#!/bin/bash
printf 'refused "quoted" path a\\b\nsecond line\n' >&2
exit 2
SH
chmod 755 "$quote_repo/.agents/hooks/guard-collaborative-git.sh"
expect_deny "encodes quotes, backslashes, and newlines in deny reason as valid JSON" "$quote_repo/.agents" \
  "$(agy_run_payload "$quote_repo" "pwd")" \
  'refused "quoted" path a\b'

# 16. Seed payload/.agents/hooks.json structure and launcher
if jq -e '
  type == "object" and
  (."friday-guards" | type == "object") and
  (."friday-guards".PreToolUse | type == "array" and length == 1) and
  (."friday-guards".PreToolUse[0] |
    .matcher == "run_command" and
    (.hooks | type == "array" and length == 1) and
    (.hooks[0] |
      .type == "command" and
      (.command | startswith("PATH=\"/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin")) and
      (.command | contains("git rev-parse --show-toplevel")) and
      (.command | contains("agy-pretool-adapter.sh")) and
      (.timeout == 30)
    )
  )
' "$seed_hooks" >/dev/null 2>&1; then
  ok "seed .agents/hooks.json structure matches agy contract"
else
  fail "seed .agents/hooks.json structure check failed"
fi

launcher_cmd=$(jq -r '."friday-guards".PreToolUse[0].hooks[0].command' "$seed_hooks")
out=$(cd "$hook_cwd" && agy_run_payload "$repo" "git push --force origin feat/test" | "$launcher_sh" -c "$launcher_cmd" 2>&1)
rc=$?
if [ "$rc" -eq 0 ] && [ "$(printf '%s' "$out" | jq -r '.decision // ""' 2>/dev/null)" = deny ]; then
  ok "seed launcher denies git push --force"
else
  fail "seed launcher denies git push --force (rc=$rc, out=$out)"
fi

out=$(cd "$hook_cwd" && agy_run_payload "$repo" "pwd" | "$launcher_sh" -c "$launcher_cmd" 2>&1)
rc=$?
if [ "$rc" -eq 0 ] && [ -z "$out" ]; then
  ok "seed launcher passes pwd with empty stdout"
else
  fail "seed launcher passes pwd (rc=$rc, out=$out)"
fi

missing_adapter="$root/missing-adapter"
make_repo "$missing_adapter"
rm "$missing_adapter/.agents/hooks/agy-pretool-adapter.sh"
out=$(cd "$missing_adapter/.agents" && agy_run_payload "$missing_adapter" "pwd" | "$launcher_sh" -c "$launcher_cmd" 2>&1)
rc=$?
if [ "$rc" -eq 0 ] && [ "$(printf '%s' "$out" | jq -r '.decision // ""' 2>/dev/null)" = deny ]; then
  ok "seed launcher denies with exit 0 when adapter is missing"
else
  fail "seed launcher denies when adapter is missing (rc=$rc, out=$out)"
fi

weird_repo="$root/we\"ird\\path"
make_repo "$weird_repo"
rm "$weird_repo/.agents/hooks/agy-pretool-adapter.sh"
out=$(cd "$weird_repo/.agents" && agy_run_payload "$weird_repo" "pwd" | "$launcher_sh" -c "$launcher_cmd" 2>&1)
rc=$?
if [ "$rc" -eq 0 ] && [ "$(printf '%s' "$out" | jq -r '.decision // ""' 2>/dev/null)" = deny ]; then
  ok "seed launcher emits valid JSON deny when repo path contains quotes and backslashes"
else
  fail "seed launcher quote/backslash path failed (rc=$rc, out=$out)"
fi

# A launcher that denies without reading its input breaks the writer's pipe;
# a payload larger than a pipe buffer (64 KiB) makes that certain on every
# platform, and under Linux's 128 KiB limit on one argument.
big_cmd=$(head -c 100000 /dev/zero | tr '\0' a)
out=$(cd "$missing_adapter/.agents" && agy_run_payload "$missing_adapter" "$big_cmd" | "$launcher_sh" -c "$launcher_cmd" 2>&1)
rc=$?
if [ "$rc" -eq 0 ] && [ "$(printf '%s' "$out" | jq -r '.decision // ""' 2>/dev/null)" = deny ]; then
  ok "seed launcher reads its whole input before denying"
else
  fail "seed launcher denies without reading its input (rc=$rc, out=$out)"
fi

# 17. toolCall.args.Cwd resolution and validation
abs_docs_json=$(jq -cn --arg p "$repo/docs" '$p')
expect_deny "denies protected write via absolute args.Cwd and .." "$hook_cwd" \
  "$(agy_run_payload_with_cwd "$repo" "echo x > ../CLAUDE.md" "$abs_docs_json")" \
  "protected-paths"

expect_deny "denies protected write via relative args.Cwd and .." "$hook_cwd" \
  "$(agy_run_payload_with_cwd "$repo" "echo x > ../CLAUDE.md" '"docs"')" \
  "protected-paths"

expect_deny "uses top-level cwd when args.Cwd is empty string" "$hook_cwd" \
  "$(agy_run_payload_with_cwd "$repo" "echo x > CLAUDE.md" '""')" \
  "protected-paths"

expect_deny "uses top-level cwd when args.Cwd is null" "$hook_cwd" \
  "$(agy_run_payload_with_cwd "$repo" "echo x > CLAUDE.md" 'null')" \
  "protected-paths"

expect_deny "denies non-string args.Cwd" "$hook_cwd" \
  "$(agy_run_payload_with_cwd "$repo" "pwd" '123')" \
  "Cwd"

expect_deny "denies non-existent relative args.Cwd" "$hook_cwd" \
  "$(agy_run_payload_with_cwd "$repo" "pwd" '"nonexistent-subdir"')" \
  "does not exist: $repo/nonexistent-subdir"

expect_deny "denies non-existent absolute args.Cwd" "$hook_cwd" \
  "$(agy_run_payload_with_cwd "$repo" "pwd" '"/nonexistent/agy/arg-cwd"')" \
  "does not exist: /nonexistent/agy/arg-cwd"

expect_pass "passes harmless command with valid relative args.Cwd" "$hook_cwd" \
  "$(agy_run_payload_with_cwd "$repo" "pwd" '"docs"')"

expect_deny "denies args.Cwd containing NUL" "$hook_cwd" \
  "$(printf '{"cwd":"%s","hookEventName":"PreToolUse","toolCall":{"name":"run_command","args":{"CommandLine":"pwd","Cwd":"docs\\u0000x"}}}' "$repo")" \
  "Cwd"

# 18. DEL control character (M05)
expect_deny "denies CommandLine containing DEL" "$hook_cwd" \
  "$(printf '{"cwd":"%s","hookEventName":"PreToolUse","toolCall":{"name":"run_command","args":{"CommandLine":"pwd\\u007f"}}}' "$repo")" \
  "control characters"

# 19. Broken jq that exits 0 with empty output (M06)
for size in small oversized; do
  out=$(
    cd "$hook_cwd"
    payload=$broken_jq_payload
    jq() { cat >/dev/null; return 0; }
    if [ "$size" = oversized ]; then
      trap '' PIPE
      payload=$oversized_jq_payload
      jq() { return 0; }
    fi
    export -f jq
    bash "$hook_cwd/hooks/agy-pretool-adapter.sh" <<< "$payload" 2>"$jq_err"
  )
  rc=$?
  if [ "$rc" -eq 0 ] \
    && [ "$(printf '%s' "$out" | jq -r '.decision // ""' 2>/dev/null)" = deny ] \
    && [ -n "$(printf '%s' "$out" | jq -r '.reason // ""' 2>/dev/null)" ] \
    && { [ "$size" = small ] || grep -q 'Broken pipe' "$jq_err"; }; then
    ok "denies with valid JSON when jq exits 0 with empty output ($size payload)"
  else
    fail "empty-output jq test failed ($size payload, rc=$rc, out=$out, stderr=$(<"$jq_err"))"
  fi
done

# 20. Symlink invocation from another directory (M08)
elsewhere="$root/elsewhere"
mkdir -p "$elsewhere"
ln -s "$repo/.agents/hooks/agy-pretool-adapter.sh" "$elsewhere/adapter-link.sh"
force_payload=$(agy_run_payload "$repo" "git push --force origin feat/test")
out=$(cd "$elsewhere" && bash ./adapter-link.sh <<< "$force_payload" 2>&1)
rc=$?
if [ "$rc" -eq 0 ] \
  && [ "$(printf '%s' "$out" | jq -r '.decision // ""' 2>/dev/null)" = deny ] \
  && printf '%s' "$out" | jq -r '.reason // ""' 2>/dev/null | grep -Fq "permanently agent-prohibited"; then
  ok "denies git push --force when invoked via symlink from another directory"
else
  fail "symlink deny test failed (rc=$rc, out=$out)"
fi

out=$(cd "$elsewhere" && bash ./adapter-link.sh <<< "$pwd_payload" 2>&1)
rc=$?
if [ "$rc" -eq 0 ] && [ -z "$out" ]; then
  ok "passes pwd when invoked via symlink from another directory"
else
  fail "symlink pass test failed (rc=$rc, out=$out)"
fi

# 21. TERM-ignoring guard + grandchild process kill on timeout (M03, M04)
gc_repo="$root/guard-grandchild"
gc_pidfile="$root/grandchild.pid"
make_repo "$gc_repo"
printf '#!/bin/bash\nexit 0\n' > "$gc_repo/.agents/hooks/guard-collaborative-git.sh"
chmod 755 "$gc_repo/.agents/hooks/guard-collaborative-git.sh"
cat > "$gc_repo/.agents/hooks/guard-protected-paths.sh" <<SH
#!/bin/bash
trap '' TERM
/bin/bash -c 'trap "" TERM; echo \$\$ > "$gc_pidfile"; exec sleep 15' &
wait
SH
chmod 755 "$gc_repo/.agents/hooks/guard-protected-paths.sh"
gc_payload=$(agy_run_payload "$gc_repo" "pwd")
t0=$SECONDS
out=$(cd "$gc_repo/.agents" && AGY_ADAPTER_TIMEOUT=2 bash "$gc_repo/.agents/hooks/agy-pretool-adapter.sh" <<< "$gc_payload" 2>&1)
rc=$?
elapsed=$((SECONDS - t0))
gc_pid=""
[ -f "$gc_pidfile" ] && gc_pid=$(cat "$gc_pidfile" 2>/dev/null || true)
gc_alive=0
if [[ "${gc_pid:-}" =~ ^[0-9]+$ ]]; then
  sleep 0.1
  if kill -0 "$gc_pid" 2>/dev/null; then
    gc_alive=1
    kill -KILL "$gc_pid" 2>/dev/null || true
  fi
fi
if [ "$rc" -eq 0 ] \
  && [ "$(printf '%s' "$out" | jq -r '.decision // ""' 2>/dev/null)" = deny ] \
  && printf '%s' "$out" | jq -r '.reason // ""' 2>/dev/null | grep -Fq "guard timed out" \
  && [ "$elapsed" -lt 7 ] \
  && [[ "${gc_pid:-}" =~ ^[0-9]+$ ]] \
  && [ "$gc_alive" -eq 0 ]; then
  ok "kills TERM-ignoring guard and its grandchild on timeout (${elapsed}s)"
else
  fail "TERM-ignoring grandchild timeout test failed (rc=$rc, elapsed=${elapsed}s, gc_pid=${gc_pid:-none}, gc_alive=$gc_alive, out=$out)"
fi

# 22. No leftover temp files in private TMPDIR after pass, deny, and timeout (M10)
for kind in pass deny timeout; do
  tdir="$root/tmp-clean-$kind"
  mkdir -p "$tdir"
  case "$kind" in
    pass)
      out=$(cd "$hook_cwd" && TMPDIR="$tdir" bash "$hook_cwd/hooks/agy-pretool-adapter.sh" <<< "$pwd_payload" 2>&1)
      ;;
    deny)
      deny_write_payload=$(agy_run_payload "$repo" "echo x > CLAUDE.md")
      out=$(cd "$hook_cwd" && TMPDIR="$tdir" bash "$hook_cwd/hooks/agy-pretool-adapter.sh" <<< "$deny_write_payload" 2>&1)
      ;;
    timeout)
      out=$(cd "$slow_repo/.agents" && TMPDIR="$tdir" AGY_ADAPTER_TIMEOUT=1 bash "$slow_repo/.agents/hooks/agy-pretool-adapter.sh" <<< "$slow_payload" 2>&1)
      ;;
  esac
  leftovers=$(ls -A "$tdir")
  if [ -z "$leftovers" ]; then
    ok "leaves no temp files in TMPDIR on $kind"
  else
    fail "temp files left in TMPDIR on $kind: $leftovers"
  fi
done

# 23. Remaining-time check between guard 1 and guard 2 (M12)
between_repo="$root/guard-between"
between_g2_ran="$root/guard-between-g2.ran"
between_sleep_zero="$root/guard-between-sleep-zero.ran"
make_repo "$between_repo"
cat > "$between_repo/.agents/hooks/guard-collaborative-git.sh" <<'SH'
#!/bin/bash
perl -MTime::HiRes=sleep -e 'sleep(1.3)'
exit 0
SH
cat > "$between_repo/.agents/hooks/guard-protected-paths.sh" <<SH
#!/bin/bash
: > "$between_g2_ran"
exit 0
SH
chmod 755 "$between_repo/.agents/hooks/guard-collaborative-git.sh" "$between_repo/.agents/hooks/guard-protected-paths.sh"
between_payload=$(agy_run_payload "$between_repo" "pwd")
perl -MTime::HiRes=time,sleep -e '$t = time; $target = int($t) + 0.85; $target += 1 if $t > $target; sleep($target - $t);'
out=$(
  cd "$between_repo/.agents"
  sleep() {
    if [ "${1:-}" -le 0 ] 2>/dev/null; then
      : > "$between_sleep_zero"
    fi
    command sleep "$@"
  }
  export -f sleep
  AGY_ADAPTER_TIMEOUT=2 bash "$between_repo/.agents/hooks/agy-pretool-adapter.sh" <<< "$between_payload" 2>&1
)
rc=$?
if [ "$rc" -eq 0 ] \
  && [ "$(printf '%s' "$out" | jq -r '.decision // ""' 2>/dev/null)" = deny ] \
  && printf '%s' "$out" | jq -r '.reason // ""' 2>/dev/null | grep -Fq "guard timed out" \
  && [ ! -f "$between_g2_ran" ] \
  && [ ! -f "$between_sleep_zero" ]; then
  ok "denies before starting guard 2 when deadline expires during guard 1"
else
  fail "between-guard deadline test failed (rc=$rc, g2_ran=$(test -f "$between_g2_ran" && echo yes || echo no), sleep_zero=$(test -f "$between_sleep_zero" && echo yes || echo no), out=$out)"
fi

# 24. Default 25 s deadline (M01/N08) and AGY_ADAPTER_TIMEOUT > 25 cap (M02/N15), run in parallel
cap_repo="$root/guard-default-cap"
make_repo "$cap_repo"
printf '#!/bin/bash\nexit 0\n' > "$cap_repo/.agents/hooks/guard-collaborative-git.sh"
printf '#!/bin/bash\nsleep 35\nexit 0\n' > "$cap_repo/.agents/hooks/guard-protected-paths.sh"
chmod 755 "$cap_repo/.agents/hooks/guard-collaborative-git.sh" "$cap_repo/.agents/hooks/guard-protected-paths.sh"
cap_payload=$(agy_run_payload "$cap_repo" "pwd")
cap_res_default="$root/cap-default.res"
cap_res_override="$root/cap-override.res"
cap_res_cap28="$root/cap-28.res"

(
  t0=$SECONDS
  out=$(cd "$cap_repo/.agents" && env -u AGY_ADAPTER_TIMEOUT bash "$cap_repo/.agents/hooks/agy-pretool-adapter.sh" <<< "$cap_payload" 2>&1)
  rc=$?
  elapsed=$((SECONDS - t0))
  jq -cn --arg rc "$rc" --arg elapsed "$elapsed" --arg out "$out" '{rc:($rc|tonumber),elapsed:($elapsed|tonumber),out:$out}' > "$cap_res_default"
) &
pid_default=$!

(
  t0=$SECONDS
  out=$(cd "$cap_repo/.agents" && AGY_ADAPTER_TIMEOUT=60 bash "$cap_repo/.agents/hooks/agy-pretool-adapter.sh" <<< "$cap_payload" 2>&1)
  rc=$?
  elapsed=$((SECONDS - t0))
  jq -cn --arg rc "$rc" --arg elapsed "$elapsed" --arg out "$out" '{rc:($rc|tonumber),elapsed:($elapsed|tonumber),out:$out}' > "$cap_res_override"
) &
pid_override=$!

(
  t0=$SECONDS
  out=$(cd "$cap_repo/.agents" && AGY_ADAPTER_TIMEOUT=28 bash "$cap_repo/.agents/hooks/agy-pretool-adapter.sh" <<< "$cap_payload" 2>&1)
  rc=$?
  elapsed=$((SECONDS - t0))
  jq -cn --arg rc "$rc" --arg elapsed "$elapsed" --arg out "$out" '{rc:($rc|tonumber),elapsed:($elapsed|tonumber),out:$out}' > "$cap_res_cap28"
) &
pid_cap28=$!

wait "$pid_default"
wait "$pid_override"
wait "$pid_cap28"

for pair in "default 25 s deadline:$cap_res_default" "AGY_ADAPTER_TIMEOUT=60 capped at 25 s:$cap_res_override" "AGY_ADAPTER_TIMEOUT=28 capped at 25 s:$cap_res_cap28"; do
  label=${pair%%:*}
  resfile=${pair#*:}
  rc=$(jq -r '.rc' "$resfile" 2>/dev/null || echo -1)
  elapsed=$(jq -r '.elapsed' "$resfile" 2>/dev/null || echo 999)
  out=$(jq -r '.out' "$resfile" 2>/dev/null || echo "")
  # Deadline is 25 s; allow up to 27 s for whole-second SECONDS rounding and 1 s KILL grace.
  if [ "$rc" -eq 0 ] \
    && [ "$(printf '%s' "$out" | jq -r '.decision // ""' 2>/dev/null)" = deny ] \
    && printf '%s' "$out" | jq -r '.reason // ""' 2>/dev/null | grep -Fq "guard timed out" \
    && [ "$elapsed" -le 27 ]; then
    ok "$label denies on timeout (${elapsed}s)"
  else
    fail "$label test failed (rc=$rc, elapsed=${elapsed}s, out=$out)"
  fi
done

# 25. Missing required tool (perl) -> deny
out=$(
  cd "$hook_cwd"
  command() {
    if [ "${1:-}" = "-v" ] && [ "${2:-}" = "perl" ]; then return 1; fi
    builtin command "$@"
  }
  export -f command
  bash "$hook_cwd/hooks/agy-pretool-adapter.sh" <<< "$pwd_payload" 2>&1
)
rc=$?
if [ "$rc" -eq 0 ] \
  && [ "$(printf '%s' "$out" | jq -r '.decision // ""' 2>/dev/null)" = deny ] \
  && printf '%s' "$out" | jq -r '.reason // ""' 2>/dev/null | grep -Fq "perl"; then
  ok "denies when required executable perl is missing"
else
  fail "missing perl test failed (rc=$rc, out=$out)"
fi

# 26. Adapter drains large stdin before denying on missing required tool
big_pipe_payload=$(agy_run_payload "$repo" "$big_cmd")
out=$(
  set -uo pipefail
  cd "$hook_cwd"
  command() {
    if [ "${1:-}" = "-v" ] && [ "${2:-}" = "perl" ]; then return 1; fi
    builtin command "$@"
  }
  export -f command
  printf '%s' "$big_pipe_payload" | bash "$hook_cwd/hooks/agy-pretool-adapter.sh" 2>&1
)
rc=$?
if [ "$rc" -eq 0 ] \
  && [ "$(printf '%s' "$out" | jq -r '.decision // ""' 2>/dev/null)" = deny ] \
  && printf '%s' "$out" | jq -r '.reason // ""' 2>/dev/null | grep -Fq "perl"; then
  ok "adapter drains large stdin before required-tool deny under pipefail"
else
  fail "adapter drain stdin before deny failed (rc=$rc, out=$out)"
fi

# 27. Cwd trailing newline & symlink/.. physical normalization
nl_repo="$root/cwd-nl-repo"
make_repo "$nl_repo"
mkdir -p "$nl_repo/"$'..\n' "$nl_repo/a/b"
ln -s a/b "$nl_repo/link"

expect_deny "denies absolute args.Cwd containing trailing newline" "$nl_repo/.agents" \
  "$(printf '{"cwd":"%s","hookEventName":"PreToolUse","toolCall":{"name":"run_command","args":{"CommandLine":"echo x > ../CLAUDE.md","Cwd":"%s/..\\n"}}}' "$nl_repo" "$nl_repo")" \
  "control characters"

expect_deny "denies relative args.Cwd containing trailing newline" "$nl_repo/.agents" \
  "$(printf '{"cwd":"%s","hookEventName":"PreToolUse","toolCall":{"name":"run_command","args":{"CommandLine":"echo x > ../CLAUDE.md","Cwd":"..\\n"}}}' "$nl_repo")" \
  "control characters"

abs_link_dotdot_json=$(jq -cn --arg p "$nl_repo/link/.." '$p')
expect_deny "denies absolute args.Cwd traversing .. through symlink" "$nl_repo/.agents" \
  "$(agy_run_payload_with_cwd "$nl_repo" "echo x > ../CLAUDE.md" "$abs_link_dotdot_json")" \
  "ambiguous symlink traversal"

expect_deny "denies relative args.Cwd traversing .. through symlink" "$nl_repo/.agents" \
  "$(agy_run_payload_with_cwd "$nl_repo" "echo x > ../CLAUDE.md" '"link/.."')" \
  "ambiguous symlink traversal"

expect_pass "passes harmless command in symlink args.Cwd without .." "$nl_repo/.agents" \
  "$(agy_run_payload_with_cwd "$nl_repo" "pwd" '"link"')"

# 28. Guard dies on TERM while one grandchild traps TERM and another ignores TERM (kills N06)
tgc_repo="$root/guard-term-grandchild"
gc_a_pidfile="$root/gc-a.pid"
gc_b_pidfile="$root/gc-b.pid"
gc_term_file="$root/gc-a.term"
make_repo "$tgc_repo"
printf '#!/bin/bash\nexit 0\n' > "$tgc_repo/.agents/hooks/guard-collaborative-git.sh"
cat > "$tgc_repo/.agents/hooks/guard-protected-paths.sh" <<SH
#!/bin/bash
/bin/bash -c 'trap ": > \"$gc_term_file\"; exit 0" TERM; echo \$\$ > "$gc_a_pidfile"; sleep 15 & wait' &
/bin/bash -c 'trap "" TERM; echo \$\$ > "$gc_b_pidfile"; exec sleep 15' &
wait
SH
chmod 755 "$tgc_repo/.agents/hooks/guard-collaborative-git.sh" "$tgc_repo/.agents/hooks/guard-protected-paths.sh"
tgc_payload=$(agy_run_payload "$tgc_repo" "pwd")
t0=$SECONDS
out=$(cd "$tgc_repo/.agents" && AGY_ADAPTER_TIMEOUT=2 bash "$tgc_repo/.agents/hooks/agy-pretool-adapter.sh" <<< "$tgc_payload" 2>&1)
rc=$?
elapsed=$((SECONDS - t0))
gc_a_pid=""; gc_b_pid=""
[ -f "$gc_a_pidfile" ] && gc_a_pid=$(cat "$gc_a_pidfile" 2>/dev/null || true)
[ -f "$gc_b_pidfile" ] && gc_b_pid=$(cat "$gc_b_pidfile" 2>/dev/null || true)
gc_a_alive=0; gc_b_alive=0
sleep 0.1
if [[ "${gc_a_pid:-}" =~ ^[0-9]+$ ]] && kill -0 "$gc_a_pid" 2>/dev/null; then
  gc_a_alive=1
  kill -KILL "$gc_a_pid" 2>/dev/null || true
fi
if [[ "${gc_b_pid:-}" =~ ^[0-9]+$ ]] && kill -0 "$gc_b_pid" 2>/dev/null; then
  gc_b_alive=1
  kill -KILL "$gc_b_pid" 2>/dev/null || true
fi
if [ "$rc" -eq 0 ] \
  && [ "$(printf '%s' "$out" | jq -r '.decision // ""' 2>/dev/null)" = deny ] \
  && printf '%s' "$out" | jq -r '.reason // ""' 2>/dev/null | grep -Fq "guard timed out" \
  && [ "$elapsed" -lt 7 ] \
  && [[ "${gc_a_pid:-}" =~ ^[0-9]+$ ]] \
  && [[ "${gc_b_pid:-}" =~ ^[0-9]+$ ]] \
  && [ -f "$gc_term_file" ] \
  && [ "$gc_a_alive" -eq 0 ] \
  && [ "$gc_b_alive" -eq 0 ]; then
  ok "kills TERM-trapping and TERM-ignoring grandchildren when guard dies on TERM (${elapsed}s)"
else
  fail "TERM-dying guard grandchild test failed (rc=$rc, elapsed=${elapsed}s, a=${gc_a_pid:-none}:$gc_a_alive, b=${gc_b_pid:-none}:$gc_b_alive, term=$(test -f "$gc_term_file" && echo yes || echo no), out=$out)"
fi

# 29. Wrapper exec failure denies (kills N01)
exec_fail="$root/exec-fail"
make_repo "$exec_fail"
perl -i -pe 's/-- bash "\$guard_path"/-- \/nonexistent-agy-exec-target "\$guard_path"/' "$exec_fail/.agents/hooks/agy-pretool-adapter.sh"
if grep -qF -- '-- /nonexistent-agy-exec-target "$guard_path"' "$exec_fail/.agents/hooks/agy-pretool-adapter.sh"; then
  exec_fail_payload=$(agy_run_payload "$exec_fail" "echo x > CLAUDE.md")
  out=$(cd "$exec_fail/.agents" && bash "$exec_fail/.agents/hooks/agy-pretool-adapter.sh" <<< "$exec_fail_payload" 2>&1)
  rc=$?
  if [ "$rc" -eq 0 ] && [ "$(printf '%s' "$out" | jq -r '.decision // ""' 2>/dev/null)" = deny ]; then
    ok "denies when wrapper exec target fails"
  else
    fail "wrapper exec failure did not deny (rc=$rc, out=$out)"
  fi
else
  fail "wrapper exec failure test setup did not match target"
fi

# 30. deny() validates jq output and falls back on malformed or non-deny JSON (kills S1)
out=$(
  cd "$hook_cwd"
  jq() {
    if [ "${1:-}" = "-cn" ]; then
      echo "not-json"
      return 0
    fi
    command jq "$@"
  }
  export -f jq
  bash "$hook_cwd/hooks/agy-pretool-adapter.sh" <<< "$force_payload" 2>"$jq_err"
)
rc=$?
if [ "$rc" -eq 0 ] \
  && [ "$(printf '%s' "$out" | jq -r '.decision // ""' 2>/dev/null)" = deny ] \
  && printf '%s' "$out" | jq -r '.reason // ""' 2>/dev/null | grep -Fq "jq failed"; then
  ok "deny() falls back when jq -cn returns non-JSON with exit 0"
else
  fail "deny() malformed jq output check failed (rc=$rc, out=$out, stderr=$(<"$jq_err"))"
fi

out=$(
  cd "$hook_cwd"
  jq() {
    if [ "${1:-}" = "-cn" ] && [ "${3:-}" = "reason" ]; then
      echo '{"decision":"allow"}'
      return 0
    fi
    command jq "$@"
  }
  export -f jq
  bash "$hook_cwd/hooks/agy-pretool-adapter.sh" <<< "$force_payload" 2>"$jq_err"
)
rc=$?
if [ "$rc" -eq 0 ] \
  && [ "$(printf '%s' "$out" | jq -r '.decision // ""' 2>/dev/null)" = deny ] \
  && printf '%s' "$out" | jq -r '.reason // ""' 2>/dev/null | grep -Fq "jq failed"; then
  ok "deny() falls back when jq -cn returns non-deny JSON"
else
  fail "deny() non-deny JSON check failed (rc=$rc, out=$out, stderr=$(<"$jq_err"))"
fi

# 31. Builtin stdin reader works without cat, drains large input under pipefail, and denies NUL (kills S2)
nocat_repo="$root/no-cat-repo"
make_repo "$nocat_repo"
printf '#!/bin/bash\nexit 2\n' > "$nocat_repo/.agents/hooks/guard-collaborative-git.sh"
printf '#!/bin/bash\nexit 0\n' > "$nocat_repo/.agents/hooks/guard-protected-paths.sh"
chmod 755 "$nocat_repo/.agents/hooks/guard-collaborative-git.sh" "$nocat_repo/.agents/hooks/guard-protected-paths.sh"
nocat_force_payload=$(agy_run_payload "$nocat_repo" "echo ${big_cmd:0:90000} && git push --force origin feat/test")
out=$(
  set -uo pipefail
  cd "$nocat_repo/.agents"
  command() {
    if [ "${1:-}" = "-v" ] && [ "${2:-}" = "cat" ]; then return 1; fi
    builtin command "$@"
  }
  cat() { return 127; }
  export -f command cat
  printf '%s' "$nocat_force_payload" | bash "$nocat_repo/.agents/hooks/agy-pretool-adapter.sh" 2>&1
)
rc=$?
if [ "$rc" -eq 0 ] \
  && [ "$(printf '%s' "$out" | jq -r '.decision // ""' 2>/dev/null)" = deny ] \
  && printf '%s' "$out" | jq -r '.reason // ""' 2>/dev/null | grep -Fq "refused command (exit 2)"; then
  ok "adapter denies large payload without cat under pipefail"
else
  fail "adapter without cat deny check failed (rc=$rc, out=$out)"
fi

nocat_read_payload=$(jq -cn --arg cwd "$repo" --arg path "${big_cmd:0:90000}" '{cwd:$cwd,hookEventName:"PreToolUse",toolCall:{name:"read_file",args:{Path:$path}}}')
out=$(
  set -uo pipefail
  cd "$hook_cwd"
  command() {
    if [ "${1:-}" = "-v" ] && [ "${2:-}" = "cat" ]; then return 1; fi
    builtin command "$@"
  }
  cat() { return 127; }
  export -f command cat
  printf '%s' "$nocat_read_payload" | bash "$hook_cwd/hooks/agy-pretool-adapter.sh" 2>&1
)
rc=$?
if [ "$rc" -eq 0 ] && [ -z "$out" ]; then
  ok "adapter passes large non-run_command payload without cat under pipefail"
else
  fail "adapter without cat pass check failed (rc=$rc, out=$out)"
fi

out=$(cd "$hook_cwd" && printf '{"a":"b"\0"c"}' | bash "$hook_cwd/hooks/agy-pretool-adapter.sh" 2>&1)
rc=$?
if [ "$rc" -eq 0 ] \
  && [ "$(printf '%s' "$out" | jq -r '.decision // ""' 2>/dev/null)" = deny ] \
  && printf '%s' "$out" | jq -r '.reason // ""' 2>/dev/null | grep -Fq "NUL"; then
  ok "adapter denies raw NUL byte in stdin"
else
  fail "raw NUL stdin test failed (rc=$rc, out=$out)"
fi

# 32. Preprocessing counts against the deadline (kills S3)
pre_repo="$root/preproc-timeout"
pre_g1_ran="$root/preproc-g1.ran"
pre_jq_slept="$root/preproc-jq.slept"
export pre_jq_slept
make_repo "$pre_repo"
cat > "$pre_repo/.agents/hooks/guard-collaborative-git.sh" <<SH
#!/bin/bash
: > "$pre_g1_ran"
exit 0
SH
chmod 755 "$pre_repo/.agents/hooks/guard-collaborative-git.sh"
pre_payload=$(agy_run_payload "$pre_repo" "pwd")
out=$(
  cd "$pre_repo/.agents"
  jq() {
    if [ ! -f "$pre_jq_slept" ]; then
      : > "$pre_jq_slept"
      command sleep 2
    fi
    command jq "$@"
  }
  export -f jq
  AGY_ADAPTER_TIMEOUT=1 bash "$pre_repo/.agents/hooks/agy-pretool-adapter.sh" <<< "$pre_payload" 2>"$jq_err"
)
rc=$?
if [ "$rc" -eq 0 ] \
  && [ "$(printf '%s' "$out" | jq -r '.decision // ""' 2>/dev/null)" = deny ] \
  && printf '%s' "$out" | jq -r '.reason // ""' 2>/dev/null | grep -Fq "guard timed out" \
  && [ ! -f "$pre_g1_ran" ]; then
  ok "denies before starting guard 1 when preprocessing exceeds deadline"
else
  fail "preprocessing deadline test failed (rc=$rc, g1_ran=$(test -f "$pre_g1_ran" && echo yes || echo no), out=$out, stderr=$(<"$jq_err"))"
fi

# 33. Missing sleep denies up front (kills S4a) and broken sleep in watcher fails closed (kills S4b)
out=$(
  set -uo pipefail
  cd "$hook_cwd"
  command() {
    if [ "${1:-}" = "-v" ] && [ "${2:-}" = "sleep" ]; then return 1; fi
    builtin command "$@"
  }
  export -f command
  printf '%s' "$big_pipe_payload" | bash "$hook_cwd/hooks/agy-pretool-adapter.sh" 2>&1
)
rc=$?
if [ "$rc" -eq 0 ] \
  && [ "$(printf '%s' "$out" | jq -r '.decision // ""' 2>/dev/null)" = deny ] \
  && printf '%s' "$out" | jq -r '.reason // ""' 2>/dev/null | grep -Fq "sleep"; then
  ok "denies when required executable sleep is missing"
else
  fail "missing sleep test failed (rc=$rc, out=$out)"
fi

bsleep_repo="$root/broken-sleep"
make_repo "$bsleep_repo"
printf '#!/bin/bash\nexit 0\n' > "$bsleep_repo/.agents/hooks/guard-collaborative-git.sh"
printf '#!/bin/bash\nperl -e "sleep 15"\nexit 0\n' > "$bsleep_repo/.agents/hooks/guard-protected-paths.sh"
chmod 755 "$bsleep_repo/.agents/hooks/guard-collaborative-git.sh" "$bsleep_repo/.agents/hooks/guard-protected-paths.sh"
bsleep_payload=$(agy_run_payload "$bsleep_repo" "pwd")
t0=$SECONDS
out=$(
  cd "$bsleep_repo/.agents"
  sleep() { return 127; }
  export -f sleep
  AGY_ADAPTER_TIMEOUT=10 bash "$bsleep_repo/.agents/hooks/agy-pretool-adapter.sh" <<< "$bsleep_payload" 2>&1
)
rc=$?
elapsed=$((SECONDS - t0))
if [ "$rc" -eq 0 ] \
  && [ "$(printf '%s' "$out" | jq -r '.decision // ""' 2>/dev/null)" = deny ] \
  && printf '%s' "$out" | jq -r '.reason // ""' 2>/dev/null | grep -Fq "guard timed out" \
  && [ "$elapsed" -lt 6 ]; then
  ok "watcher fails closed when sleep fails at runtime (${elapsed}s)"
else
  fail "broken sleep in watcher test failed (rc=$rc, elapsed=${elapsed}s, out=$out)"
fi

# 34. Remaining time recomputed after temp-file setup (kills S5)
setup_repo="$root/setup-timeout"
setup_g1_ran="$root/setup-g1.ran"
setup_mk_slept="$root/setup-mk.slept"
export setup_mk_slept
setup_tdir="$root/tmp-setup-tmo"
mkdir -p "$setup_tdir"
make_repo "$setup_repo"
cat > "$setup_repo/.agents/hooks/guard-collaborative-git.sh" <<SH
#!/bin/bash
: > "$setup_g1_ran"
exit 0
SH
chmod 755 "$setup_repo/.agents/hooks/guard-collaborative-git.sh"
setup_payload=$(agy_run_payload "$setup_repo" "pwd")
out=$(
  cd "$setup_repo/.agents"
  mktemp() {
    if [ ! -f "$setup_mk_slept" ]; then
      : > "$setup_mk_slept"
      command sleep 2
    fi
    command mktemp "$@"
  }
  export -f mktemp
  TMPDIR="$setup_tdir" AGY_ADAPTER_TIMEOUT=1 bash "$setup_repo/.agents/hooks/agy-pretool-adapter.sh" <<< "$setup_payload" 2>&1
)
rc=$?
leftovers=$(ls -A "$setup_tdir")
if [ "$rc" -eq 0 ] \
  && [ "$(printf '%s' "$out" | jq -r '.decision // ""' 2>/dev/null)" = deny ] \
  && printf '%s' "$out" | jq -r '.reason // ""' 2>/dev/null | grep -Fq "guard timed out" \
  && [ ! -f "$setup_g1_ran" ] \
  && [ -z "$leftovers" ]; then
  ok "denies and cleans temp files when temp-file setup exhausts deadline"
else
  fail "setup deadline recompute test failed (rc=$rc, g1_ran=$(test -f "$setup_g1_ran" && echo yes || echo no), leftovers='$leftovers', out=$out)"
fi

# 35. Physical path ending in trailing newline via symlink denies (kills S6)
nl_phys="$root/nl-phys"
make_repo "$nl_phys"
mkdir -p "$nl_phys/sub" "$nl_phys/"$'sub\n'
ln -s $'sub\n' "$nl_phys/slink"

expect_deny "denies symlink resolving to physical path ending in newline (pwd)" "$nl_phys/.agents" \
  "$(agy_run_payload_with_cwd "$nl_phys" "pwd" '"slink"')" \
  "control characters"

expect_deny "denies symlink resolving to physical path ending in newline (write)" "$nl_phys/.agents" \
  "$(agy_run_payload_with_cwd "$nl_phys" "echo x > ../CLAUDE.md" '"slink"')" \
  "control characters"

# agy cannot ask the person, so what Git can undo stays refused, and no ask
# reaches the adapter, which would pass it.
ask_repo="$root/ask-repo"
make_repo "$ask_repo"
for recoverable in 'git branch -d x' 'git tag -d v1' 'git worktree remove w' 'git rm a' \
  'git remote remove origin' 'git remote rm origin' 'git remote set-url origin u'; do
  expect_deny "denies what Claude Code would ask: $recoverable" "$ask_repo/.agents" \
    "$(agy_run_payload "$ask_repo" "$recoverable")" \
    "permanently agent-prohibited"
done

echo
if [ "$fails" -gt 0 ]; then echo "$fails of $total failed"; exit 1; fi
echo "all $total passed"
