#!/bin/bash
# Translate an agy PreToolUse hook payload to the shared consumer guards and
# answer in agy's exit-0 JSON contract.
#
# agy CLI 1.5.25 bundled hooks.md ("PreToolUse Contract", lines 213-219, and
# "Error Handling", lines 441-445):
#   - Allow: exit 0 with {"decision":"allow"} on stdout.
#   - Deny:  exit 0 with {"decision":"deny","reason":"..."} on stdout.
#   - Any non-zero exit code, missing binary, timeout, or invalid JSON fails
#     open on agy 1.5.25, so every refusal and internal error here exits 0
#     with a valid JSON deny decision.

set -uo pipefail

PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin${PATH:+:$PATH}"
export PATH

allow() {
  printf '{"decision":"allow"}\n'
  exit 0
}

deny() {
  local reason=${1:-"refused by project PreToolUse guard"}
  if command -v jq >/dev/null 2>&1; then
    jq -cn --arg reason "$reason" '{decision:"deny",reason:$reason}'
  else
    # Fallback when jq is missing: emit a static valid JSON object.
    printf '{"decision":"deny","reason":"required executable unavailable: jq"}\n'
  fi
  exit 0
}

for required in cat jq git bash; do
  if ! command -v "$required" >/dev/null 2>&1; then
    deny "required executable unavailable: $required"
  fi
done

input=$(cat) || deny "unable to read hook payload"
[ -n "$input" ] || deny "empty hook payload"

printf '%s' "$input" | jq -e 'type == "object"' >/dev/null 2>&1 \
  || deny "unable to parse hook payload"

tool_name=$(printf '%s' "$input" | jq -er '
  if (.toolCall | type) == "object" and (.toolCall.name | type) == "string"
  then .toolCall.name else error("missing toolCall.name") end
' 2>/dev/null) || deny "invalid agy hook payload: missing toolCall.name"

if [ "$tool_name" != "run_command" ]; then
  allow
fi

command_line=$(printf '%s' "$input" | jq -er '
  if (.toolCall.args | type) == "object" and (.toolCall.args.CommandLine | type) == "string"
  then .toolCall.args.CommandLine else error("invalid CommandLine") end
' 2>/dev/null) || deny "invalid agy run_command payload: missing or non-string CommandLine"

cwd=$(printf '%s' "$input" | jq -er '
  if (has("cwd") | not) or .cwd == null or .cwd == "" then ""
  elif (.cwd | type) == "string" then .cwd
  else error("invalid cwd") end
' 2>/dev/null) || deny "invalid agy hook payload: cwd must be a string"

if [ -z "$cwd" ]; then
  cwd=$(pwd) || deny "unable to determine working directory"
fi
[ -d "$cwd" ] || deny "hook payload cwd does not exist: $cwd"

repo_root=$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null) \
  || deny "unable to resolve Git repository root from cwd: $cwd"
[ -n "$repo_root" ] || deny "unable to resolve Git repository root from cwd: $cwd"

bash_payload=$(jq -cn --arg cmd "$command_line" --arg cwd "$cwd" \
  '{tool_name:"Bash",cwd:$cwd,tool_input:{command:$cmd}}') \
  || deny "unable to build guard payload"

for guard_name in guard-collaborative-git.sh guard-protected-paths.sh; do
  guard_path="$repo_root/.agents/hooks/$guard_name"
  if [ ! -f "$guard_path" ] || [ ! -r "$guard_path" ]; then
    deny "required guard unavailable: $guard_path"
  fi

  guard_output=$(
    cd "$cwd" && printf '%s' "$bash_payload" | bash "$guard_path" 2>&1
  )
  guard_rc=$?

  if [ "$guard_rc" -ne 0 ]; then
    reason=$(printf '%s' "$guard_output" | tr '\r\n' '  ' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
    if [ -z "$reason" ]; then
      reason="$guard_name refused command (exit $guard_rc)"
    fi
    deny "$reason"
  fi
done

allow
