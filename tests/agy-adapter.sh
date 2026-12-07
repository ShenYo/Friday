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
  out=$(cd "$run_dir" && printf '%s' "$payload" | bash "$adapter" 2>&1)
  rc=$?
}

expect_decision() {
  local label=$1 want=$2 run_dir=$3 payload=$4 reason_substr=${5:-}
  run_adapter "$run_dir" "$payload"
  if [ "$rc" -ne 0 ]; then
    fail "$label (expected exit 0, got $rc: $out)"
    return
  fi
  local got
  got=$(printf '%s' "$out" | jq -r '.decision // ""' 2>/dev/null)
  if [ "$got" != "$want" ]; then
    fail "$label (expected decision=$want, got '$got': $out)"
    return
  fi
  if [ "$want" = deny ]; then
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
  fi
  ok "$label"
}

repo="$root/consumer"
make_repo "$repo"

# agy invokes workspace hooks with cwd = <repo>/.agents while payload.cwd = <repo>.
hook_cwd="$repo/.agents"

# 1. Refused collaborative-Git command -> deny
expect_decision "refuses git push --force" deny "$hook_cwd" \
  "$(agy_run_payload "$repo" "git push --force origin feat/test")" \
  "permanently agent-prohibited"

expect_decision "refuses git reset --hard" deny "$hook_cwd" \
  "$(agy_run_payload "$repo" "git reset --hard HEAD")" \
  "permanently agent-prohibited"

# 2. Write to a protected path -> deny (verifies payload cwd is used, not .agents/)
expect_decision "refuses write to protected path CLAUDE.md" deny "$hook_cwd" \
  "$(agy_run_payload "$repo" "echo hi > CLAUDE.md")" \
  "protected-paths"

# 3. Harmless commands -> allow
expect_decision "allows git status" allow "$hook_cwd" \
  "$(agy_run_payload "$repo" "git status")"

expect_decision "allows pwd" allow "$hook_cwd" \
  "$(agy_run_payload "$repo" "pwd")"

expect_decision "allows write to unprotected file" allow "$hook_cwd" \
  "$(agy_run_payload "$repo" "echo hi > notes.md")"

# 4. Malformed / invalid JSON -> deny
expect_decision "denies malformed JSON" deny "$hook_cwd" "not-json"
expect_decision "denies empty stdin" deny "$hook_cwd" ""
expect_decision "denies missing CommandLine" deny "$hook_cwd" \
  "$(jq -cn --arg cwd "$repo" '{cwd:$cwd,hookEventName:"PreToolUse",toolCall:{name:"run_command",args:{}}}')"
expect_decision "denies non-string CommandLine" deny "$hook_cwd" \
  "$(jq -cn --arg cwd "$repo" '{cwd:$cwd,hookEventName:"PreToolUse",toolCall:{name:"run_command",args:{CommandLine:123}}}')"

# 5. Missing guard -> deny
missing_git="$root/missing-git-guard"
make_repo "$missing_git"
rm "$missing_git/.agents/hooks/guard-collaborative-git.sh"
expect_decision "denies when guard-collaborative-git.sh is missing" deny "$missing_git/.agents" \
  "$(agy_run_payload "$missing_git" "git status")" \
  "required guard unavailable"

missing_prot="$root/missing-protected-guard"
make_repo "$missing_prot"
rm "$missing_prot/.agents/hooks/guard-protected-paths.sh"
expect_decision "denies when guard-protected-paths.sh is missing" deny "$missing_prot/.agents" \
  "$(agy_run_payload "$missing_prot" "git status")" \
  "required guard unavailable"

# 6. Non-run_command tool -> allow
expect_decision "allows non-run_command tool (read_file)" allow "$hook_cwd" \
  "$(jq -cn --arg cwd "$repo" '{cwd:$cwd,hookEventName:"PreToolUse",toolCall:{name:"read_file",args:{Path:"README.md"}}}')"

# 7. Seed payload/.agents/hooks.json structure and launcher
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
if [ "$rc" -eq 0 ] && [ "$(printf '%s' "$out" | jq -r '.decision // ""' 2>/dev/null)" = allow ]; then
  ok "seed launcher allows pwd"
else
  fail "seed launcher allows pwd (rc=$rc, out=$out)"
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

echo
if [ "$fails" -gt 0 ]; then echo "$fails of $total failed"; exit 1; fi
echo "all $total passed"
