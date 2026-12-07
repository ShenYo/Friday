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

base=${1:-${TMPDIR:-/tmp}}
mkdir -p "$base"
root=$(mktemp -d "$base/agy-adapter-test.XXXXXX")
root=$(cd "$root" && pwd)
echo "sandboxes: $root"

fails=0
total=0
ok()   { total=$((total + 1)); echo "ok   $1"; }
fail() { total=$((total + 1)); echo "FAIL $1"; fails=$((fails + 1)); }

make_repo() {
  local dir="$1"
  mkdir -p "$dir/.agents/hooks"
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

# 12. Broken jq (exists but fails) -> valid JSON deny
broken_jq_payload=$(agy_run_payload "$repo" "git push --force origin main")
out=$(
  cd "$hook_cwd"
  jq() { return 1; }
  export -f jq
  bash "$hook_cwd/hooks/agy-pretool-adapter.sh" <<< "$broken_jq_payload" 2>&1
)
rc=$?
if [ "$rc" -eq 0 ] && [ "$(printf '%s' "$out" | jq -r '.decision // ""' 2>/dev/null)" = deny ]; then
  ok "denies with valid JSON when jq exists but fails"
else
  fail "broken jq test failed (rc=$rc, out=$out)"
fi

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
out=$(cd "$hook_cwd" && agy_run_payload "$repo" "git push --force origin feat/test" | /bin/sh -c "$launcher_cmd" 2>&1)
rc=$?
if [ "$rc" -eq 0 ] && [ "$(printf '%s' "$out" | jq -r '.decision // ""' 2>/dev/null)" = deny ]; then
  ok "seed launcher denies git push --force"
else
  fail "seed launcher denies git push --force (rc=$rc, out=$out)"
fi

out=$(cd "$hook_cwd" && agy_run_payload "$repo" "pwd" | /bin/sh -c "$launcher_cmd" 2>&1)
rc=$?
if [ "$rc" -eq 0 ] && [ -z "$out" ]; then
  ok "seed launcher passes pwd with empty stdout"
else
  fail "seed launcher passes pwd (rc=$rc, out=$out)"
fi

missing_adapter="$root/missing-adapter"
make_repo "$missing_adapter"
rm "$missing_adapter/.agents/hooks/agy-pretool-adapter.sh"
out=$(cd "$missing_adapter/.agents" && agy_run_payload "$missing_adapter" "pwd" | /bin/sh -c "$launcher_cmd" 2>&1)
rc=$?
if [ "$rc" -eq 0 ] && [ "$(printf '%s' "$out" | jq -r '.decision // ""' 2>/dev/null)" = deny ]; then
  ok "seed launcher denies with exit 0 when adapter is missing"
else
  fail "seed launcher denies when adapter is missing (rc=$rc, out=$out)"
fi

weird_repo="$root/we\"ird\\path"
make_repo "$weird_repo"
rm "$weird_repo/.agents/hooks/agy-pretool-adapter.sh"
out=$(cd "$weird_repo/.agents" && agy_run_payload "$weird_repo" "pwd" | /bin/sh -c "$launcher_cmd" 2>&1)
rc=$?
if [ "$rc" -eq 0 ] && [ "$(printf '%s' "$out" | jq -r '.decision // ""' 2>/dev/null)" = deny ]; then
  ok "seed launcher emits valid JSON deny when repo path contains quotes and backslashes"
else
  fail "seed launcher quote/backslash path failed (rc=$rc, out=$out)"
fi

echo
if [ "$fails" -gt 0 ]; then echo "$fails of $total failed"; exit 1; fi
echo "all $total passed"
