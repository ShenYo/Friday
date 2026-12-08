#!/bin/bash
# Translate an agy PreToolUse hook payload to the shared consumer guards and
# answer in agy's exit-0 contract.
#
# agy CLI 1.5.25 bundled hooks.md ("PreToolUse Contract" and "Error Handling"):
#   - Pass:  exit 0 with empty stdout (neutral; matched the baseline on agy CLI
#            1.5.25 with machine-level hooks present in every run, and matches
#            Claude Code and Codex).
#   - Deny:  exit 0 with {"decision":"deny","reason":"..."} on stdout.
#   - Any non-zero exit code, missing binary, timeout, or invalid JSON fails
#     open on agy 1.5.25, so every refusal and internal error here exits 0
#     with a valid JSON deny decision.

set -uo pipefail

PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin${PATH:+:$PATH}"
export PATH

# Total deadline below agy's 30 s hook timeout so slow preprocessing, setup,
# or a slow guard denies instead of timing out and failing open. Tests may
# lower (never raise) via env.
timeout_s=25
if [[ "${AGY_ADAPTER_TIMEOUT:-}" =~ ^[1-9][0-9]*$ ]] && [ "$AGY_ADAPTER_TIMEOUT" -le 25 ]; then
  timeout_s=$AGY_ADAPTER_TIMEOUT
fi
deadline=$((SECONDS + timeout_s))

pass() {
  exit 0
}

deny() {
  local reason=${1:-"refused by project PreToolUse guard"}
  local json
  if command -v jq >/dev/null 2>&1; then
    if json=$(jq -cn --arg reason "$reason" '{decision:"deny",reason:$reason}' 2>/dev/null) \
      && [ -n "$json" ] \
      && [ "$(printf '%s\n' "$json" | jq -esr 'if length == 1 and (.[0] | type == "object" and .decision == "deny" and (.reason | type == "string")) then "ok" else empty end' 2>/dev/null)" = "ok" ]; then
      printf '%s\n' "$json"
    else
      printf '{"decision":"deny","reason":"jq failed; refusing"}\n'
    fi
  else
    # Fallback when jq is missing: emit a static valid JSON object.
    printf '{"decision":"deny","reason":"required executable unavailable: jq"}\n'
  fi
  exit 0
}

# Drain stdin using a bash builtin so external cat is not needed and large
# payloads never hit a broken pipe on early deny.
input=""
chunk=""
had_raw_nul=0
while IFS= read -r -d '' chunk; do
  had_raw_nul=1
  input="${input}${chunk}"
done
input="${input}${chunk}"

for required in jq git bash mktemp perl sleep; do
  if ! command -v "$required" >/dev/null 2>&1; then
    deny "required executable unavailable: $required"
  fi
done

[ "$had_raw_nul" -eq 0 ] || deny "invalid hook payload: contains NUL byte"
[ -n "$input" ] || deny "empty hook payload"

printf '%s' "$input" | jq -e 'type == "object"' >/dev/null 2>&1 \
  || deny "unable to parse hook payload"

tool_name=$(printf '%s' "$input" | jq -er '
  if (.toolCall | type) == "object" and (.toolCall.name | type) == "string"
  then .toolCall.name else error("missing toolCall.name") end
' 2>/dev/null) || deny "invalid agy hook payload: missing toolCall.name"
[ -n "$tool_name" ] || deny "invalid agy hook payload: missing toolCall.name"

if [ "$tool_name" != "run_command" ]; then
  pass
fi

printf '%s' "$input" | jq -e '
  (.toolCall.args | type) == "object" and
  (.toolCall.args.CommandLine | type) == "string"
' >/dev/null 2>&1 || deny "invalid agy run_command payload: missing or non-string CommandLine"

printf '%s' "$input" | jq -e '
  (.toolCall.args.CommandLine | explode | any((. < 32 and . != 9 and . != 10) or . == 127)) | not
' >/dev/null 2>&1 || deny "invalid agy run_command payload: CommandLine contains disallowed control characters"

command_line=$(printf '%s' "$input" | jq -r '.toolCall.args.CommandLine' 2>/dev/null) \
  || deny "invalid agy run_command payload: unable to extract CommandLine"

cwd=$(printf '%s' "$input" | jq -er '
  if (.cwd | type) == "string" and (.cwd | length) > 0 and (.cwd | startswith("/"))
    and ((.cwd | explode | any(. < 32 or . == 127)) | not)
  then .cwd else error("invalid cwd") end
' 2>/dev/null) || deny "invalid agy hook payload: missing or non-absolute cwd"

[ -d "$cwd" ] || deny "hook payload cwd does not exist: $cwd"

printf '%s' "$input" | jq -e '
  (.toolCall.args | has("Cwd") | not) or
  .toolCall.args.Cwd == null or
  .toolCall.args.Cwd == "" or
  ((.toolCall.args.Cwd | type) == "string" and ((.toolCall.args.Cwd | explode | any(. < 32 or . == 127)) | not))
' >/dev/null 2>&1 || deny "invalid agy run_command payload: Cwd must be a string without control characters"

arg_cwd=$(printf '%s' "$input" | jq -r '
  if (.toolCall.args.Cwd | type) == "string" then .toolCall.args.Cwd else "" end
' 2>/dev/null) || deny "invalid agy run_command payload: unable to extract Cwd"

if [ -n "$arg_cwd" ]; then
  case "$arg_cwd" in
    /*) raw_cwd="$arg_cwd" ;;
    *)  raw_cwd="$cwd/$arg_cwd" ;;
  esac
else
  raw_cwd="$cwd"
fi

phys_cwd=$(cd -P "$raw_cwd" 2>/dev/null && pwd -P && printf x) \
  || deny "hook payload cwd does not exist: $raw_cwd"
phys_cwd=${phys_cwd%x}
phys_cwd=${phys_cwd%$'\n'}

logical_phys=$(cd -L "$raw_cwd" 2>/dev/null && pwd -P && printf x) \
  || deny "hook payload cwd does not exist: $raw_cwd"
logical_phys=${logical_phys%x}
logical_phys=${logical_phys%$'\n'}

if [ "$phys_cwd" != "$logical_phys" ]; then
  deny "ambiguous symlink traversal in hook payload cwd: $raw_cwd"
fi
printf '%s' "$phys_cwd" | jq -Rs -e '(explode | any(. < 32 or . == 127)) | not' >/dev/null 2>&1 \
  || deny "resolved hook payload cwd contains disallowed control characters"
effective_cwd="$phys_cwd"

script_path=$(perl -MCwd=abs_path -e 'my $p = abs_path($ARGV[0]); exit 1 unless defined $p; print $p, "x"' -- "${BASH_SOURCE[0]:-$0}" 2>/dev/null) \
  || deny "unable to resolve adapter path"
script_path=${script_path%x}
printf '%s' "$script_path" | jq -Rs -e '(explode | any(. < 32 or . == 127)) | not' >/dev/null 2>&1 \
  || deny "resolved adapter path contains disallowed control characters"
adapter_dir=$(dirname "$script_path")
[ -d "$adapter_dir" ] || deny "unable to resolve adapter directory"

bash_payload=$(jq -cn --arg cmd "$command_line" --arg cwd "$effective_cwd" \
  '{tool_name:"Bash",cwd:$cwd,tool_input:{command:$cmd}}') \
  || deny "unable to build guard payload"

run_guard_with_timeout() {
  local guard_path=$1
  local rem in_file out_file flag_file guard_pid watcher_pid rc timed_out

  in_file=$(mktemp "${TMPDIR:-/tmp}/agy-guard-in.XXXXXX") || deny "unable to create temporary file"
  out_file=$(mktemp "${TMPDIR:-/tmp}/agy-guard-out.XXXXXX") || { rm -f "$in_file"; deny "unable to create temporary file"; }
  flag_file=$(mktemp "${TMPDIR:-/tmp}/agy-guard-tmo.XXXXXX") || { rm -f "$in_file" "$out_file"; deny "unable to create temporary file"; }
  rm -f "$flag_file"

  printf '%s' "$bash_payload" >"$in_file"

  rem=$((deadline - SECONDS))
  if [ "$rem" -le 0 ]; then
    rm -f "$in_file" "$out_file" "$flag_file"
    deny "guard timed out"
  fi

  (
    cd "$effective_cwd" || exit 1
    exec perl -e 'setpgrp(0, 0) or die $!; exec { $ARGV[0] } @ARGV or die $!' -- bash "$guard_path" <"$in_file"
  ) >"$out_file" 2>&1 &
  guard_pid=$!

  (
    spid=""
    stopped=0
    trap 'stopped=1; if [ -n "$spid" ]; then kill -TERM "$spid" 2>/dev/null || true; fi; exit 0' TERM INT
    sleep "$rem" &
    spid=$!
    wait "$spid" 2>/dev/null
    if [ "$stopped" -eq 0 ] && kill -0 "$guard_pid" 2>/dev/null; then
      : >"$flag_file"
      kill -TERM -- -"$guard_pid" 2>/dev/null || kill -TERM "$guard_pid" 2>/dev/null || true
      sleep 1 2>/dev/null || true
      kill -KILL -- -"$guard_pid" 2>/dev/null || kill -KILL "$guard_pid" 2>/dev/null || true
    fi
  ) </dev/null >/dev/null 2>&1 &
  watcher_pid=$!

  { wait "$guard_pid"; } 2>/dev/null
  rc=$?

  kill -TERM "$watcher_pid" 2>/dev/null || true
  { wait "$watcher_pid"; } 2>/dev/null || true

  timed_out=0
  if [ -f "$flag_file" ]; then
    timed_out=1
    if kill -0 -- -"$guard_pid" 2>/dev/null; then
      sleep 1 2>/dev/null || true
      kill -KILL -- -"$guard_pid" 2>/dev/null || true
    fi
  fi
  guard_output=""
  if [ -r "$out_file" ]; then
    IFS= read -r -d '' guard_output <"$out_file" || true
  fi
  rm -f "$in_file" "$out_file" "$flag_file"

  if [ "$timed_out" -eq 1 ]; then
    deny "guard timed out"
  fi
  return "$rc"
}

for guard_name in guard-collaborative-git.sh guard-protected-paths.sh; do
  guard_path="$adapter_dir/$guard_name"
  if [ ! -f "$guard_path" ] || [ ! -r "$guard_path" ]; then
    deny "required guard unavailable: $guard_path"
  fi

  rem=$((deadline - SECONDS))
  if [ "$rem" -le 0 ]; then
    deny "guard timed out"
  fi

  guard_output=""
  run_guard_with_timeout "$guard_path"
  guard_rc=$?

  if [ "$guard_rc" -ne 0 ]; then
    reason=$(printf '%s' "$guard_output" | tr '\r\n' '  ' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
    if [ -z "$reason" ]; then
      reason="$guard_name refused command (exit $guard_rc)"
    fi
    deny "$reason"
  fi
done

pass
