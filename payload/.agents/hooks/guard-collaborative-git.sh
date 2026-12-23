#!/bin/bash

set -euo pipefail
# grep reads a text here through a process substitution, not through a pipe and
# not from a here-string. `grep -q` stops at its first match, so in a pipeline
# under pipefail the writer dies of SIGPIPE and the match reads as none. A
# here-string needs a temporary file, and when bash cannot make one the match
# reads as none too. POSIX mode, which POSIXLY_CORRECT in the environment turns
# on, cannot parse a process substitution.
set +o posix

block() {
  echo "BLOCKED: $1" >&2
  exit 2
}

PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin${PATH:+:$PATH}"
export PATH

for required in cat jq grep sed awk; do
  command -v "$required" >/dev/null 2>&1 \
    || block "required executable unavailable: $required"
done

# Where bash cannot open /dev/fd/N, a process substitution fails like "no
# match", which would allow everything. Read one known line first.
grep -q ok < <(printf 'ok\n') \
  || block "process substitution is unavailable; the guard cannot read the call."

input=$(cat) || block "unable to read hook payload"
tool_name=$(printf '%s' "$input" | jq -r '.tool_name // ""' 2>/dev/null) \
  || block "unable to parse hook payload"

case "$tool_name" in
  Bash)
    command=$(printf '%s' "$input" | jq -er '
      if (.tool_input | type) == "object" and (.tool_input.command | type) == "string"
      then .tool_input.command else error("invalid Bash payload") end
    ' 2>/dev/null) || block "invalid Bash hook payload"
    # A regex test, not ${command//[[:space:]]/}, which bash 3.2 (macOS) runs in
    # worse than n-squared time: a long command stalled the hook for minutes.
    [[ $command =~ [^[:space:]] ]] || block "invalid Bash hook payload"
    ;;
  apply_patch)
    patch=$(printf '%s' "$input" | jq -er '
      if (.tool_input | type) == "object" and (.tool_input.command | type) == "string"
      then .tool_input.command else error("invalid apply_patch payload") end
    ' 2>/dev/null) || block "invalid apply_patch hook payload"
    [ -n "$patch" ] || block "invalid apply_patch hook payload"
    first_line=${patch%%$'\n'*}
    last_line=${patch##*$'\n'}
    if [ "$first_line" != '*** Begin Patch' ] \
      || ! grep -Eq '^\*\*\* (Add|Update|Delete) File: .+$' < <(printf '%s\n' "$patch") \
      || [ "$last_line" != '*** End Patch' ]; then
      block "apply_patch payload was not a framed patch with a usable target; refusing it."
    fi

    if grep -Eq '^\*\*\* Delete File: .+$' < <(printf '%s\n' "$patch"); then
      block "deleting a file with apply_patch is permanently agent-prohibited by the collaborative Git safety boundary. Ask the user to delete it directly."
    fi

    if grep -Eq '^\*\*\* (Add|Update) File: .+$' < <(printf '%s\n' "$patch") \
      && ! grep -Eqv '^\*\*\* (Begin Patch|End Patch|(Add|Update|Delete) File: .+)$|^$' < <(printf '%s\n' "$patch"); then
      block "apply_patch Add/Update payload did not contain diff, hunk, or content; refusing it."
    fi

    exit 0
    ;;
  *)
    exit 0
    ;;
esac

# Replace every quoted argument with a single placeholder before matching.
#
# This replaces an earlier approach that forbade a quote between `git` and the
# subcommand. That was wrong in both directions. It let a flag escape whenever
# any quoted argument came first, so `git commit -m "feat: x" --no-verify` --
# the order a person actually types -- was not matched at all, and the entire
# commit-time hook layer was skippable. It also did nothing for the rm rule, so
# a commit message mentioning `rm -r` was refused.
#
# Normalising first fixes both: the message text is gone, so it cannot be
# mistaken for the operation it names, and the flags remain visible wherever
# they sit. A contrived `git "clean"` is not matched, which is accepted.
scan_command=$(printf '%s' "$command" \
  | sed -e "s/'[^']*'/QUOTED/g" -e 's/"[^"]*"/QUOTED/g') \
  || block "cannot read the command; refusing it."

# Auto-merge. Arming it is the agent's call only in one plain form, taken as
# the whole command, and only when check-auto-merge passes for that pull
# request: the base branch's rules must guarantee that the owner's approval of
# the latest push decides the merge. Every other `gh pr merge`, with or without
# --auto (extra flags, quoting, substitution, chaining), falls through to the
# patterns below and is blocked. Matched against the raw command: a quote is a
# reason to refuse here, so nothing is normalised away first.
auto_merge_form='^gh pr merge ([0-9]+) --auto --squash -R ([A-Za-z0-9_-][A-Za-z0-9._-]*/[A-Za-z0-9_-][A-Za-z0-9._-]*)$'
disable_auto_form='^gh pr merge [0-9]+ --disable-auto( -R [A-Za-z0-9_-][A-Za-z0-9._-]*/[A-Za-z0-9_-][A-Za-z0-9._-]*)?$'
if [[ $command =~ $disable_auto_form ]]; then
  exit 0
fi
# Reading the hooks path changes nothing, and the pattern on the config key
# below cannot tell a read from a write. Only these two whole commands pass.
read_hooks_path_form='^git config (--get )?core\.hooksPath$'
if [[ $command =~ $read_hooks_path_form ]]; then
  exit 0
fi
if [[ $command =~ $auto_merge_form ]]; then
  merge_number=${BASH_REMATCH[1]}
  merge_repo=${BASH_REMATCH[2]}
  guard_path=${BASH_SOURCE[0]}
  while [ -L "$guard_path" ]; do
    guard_link=$(readlink "$guard_path") || block "cannot resolve the guard's own path"
    case "$guard_link" in
      /*) guard_path=$guard_link ;;
      *) guard_path=$(dirname "$guard_path")/$guard_link ;;
    esac
  done
  # Without the `|| block`, a missing .agents/bin ends the hook with status 1
  # under errexit, which lets the command run.
  no_check="'$command' is refused: .agents/bin/check-auto-merge is missing, so auto-merge cannot be checked. Leave the merge to a person."
  auto_merge_check=$(CDPATH= cd "$(dirname "$guard_path")/../bin" 2>/dev/null && pwd)/check-auto-merge \
    || block "$no_check"
  [ -x "$auto_merge_check" ] || block "$no_check"
  if auto_merge_reason=$("$auto_merge_check" "$merge_number" -R "$merge_repo" 2>&1 </dev/null); then
    exit 0
  fi
  block "'$command' is refused: ${auto_merge_reason:-check-auto-merge failed}. Leave the merge to a person and say in the pull request which condition failed."
fi

# `gh` takes flags before its subcommand and between its words, as in
# `gh -R o/r pr merge 12` and `gh pr --repo=o/r merge 12`, so every gh rule
# below allows for them there. A flag may take the next word as its value. These
# match nothing as well, so a rule still matches what it matched without them.
# The first is for scan_command, the second for the raw command, where a value
# may still be quoted.
gh_flags='([[:space:]]+-[^[:space:];|&]*([[:space:]]+[^-[:space:];|&][^[:space:];|&]*)?)*'
raw_word='([^[:space:];|&"'"'"']|"[^"]*"|'"'"'[^'"'"']*'"'"')'
gh_flags_raw="([[:space:]]+-${raw_word}*([[:space:]]+([^-[:space:];|&\"']|\"[^\"]*\"|'[^']*')${raw_word}*)?)*"

# `gh` can be spelled so that the patterns below, which look for a bare `gh`
# word, miss it: a quoted `"gh"` (the quote removal above turns it into a
# placeholder), `\gh`, or a path such as /opt/homebrew/bin/gh. The patterns
# below also match the last two. The quoted spellings are matched here, on the
# raw command, and refused for every merge or arming form.
quoted_gh='(^|[[:space:];|&])["'"'"']([^"'"'"'[:space:]]*/)?gh["'"'"']'
# Merging or arming through the API skips every check above, so a gh api call
# that names the GraphQL mutations or the REST merge path is refused whatever
# its method, and so is anything that merely contains one of those names.
# The match stays inside one command (no `;`, `|`, `&` or newline between `gh api`
# and the name), so a read of another endpoint followed by a grep for the name
# is not refused. `pulls/<anything>/merge` catches `$n` and `${n}` too.
nl=$'\n'
api_name='(enablePullRequestAutoMerge|mergePullRequest)'
api_merge='(^|[^[:alnum:]_])gh["'"'"']?'"$gh_flags_raw"'[[:space:]]+api[[:space:]][^;|&'"$nl"']*('"$api_name"'|pulls/[^/[:space:]]+/merge([^[:alnum:]_-]|$))'
# A field may also come before `api`, so a mutation named there counts too.
api_field='(^|[^[:alnum:]_])gh["'"'"']?'"$gh_flags_raw"'[[:space:]]+(-f|-F|--field|--raw-field)[=[:space:]]*[^[:space:];|&"'"'"']*("[^"]*|'"'"'[^'"'"']*)?'"$api_name"'.*[[:space:]]api([[:space:]]|$)'
# The two checks that read the raw command, given as $1.
check_gh_raw() {
  if [[ $1 =~ ${quoted_gh}${gh_flags_raw}[[:space:]]+pr${gh_flags_raw}[[:space:]]+merge ||
    $1 =~ ${quoted_gh}${gh_flags_raw}[[:space:]]+(pr|repo)[[:space:]].*--auto ]]; then
    block "'$command' is refused: write gh unquoted and without a path, so that the guard can read it. Arm auto-merge only as 'gh pr merge <n> --auto --squash -R owner/repo'."
  fi
  if [[ $1 =~ $api_merge || $1 =~ $api_field ]]; then
    block "'$command' is refused: merging and arming auto-merge through gh api is never allowed. Merge or arm only through the plain 'gh pr merge <n> --auto --squash -R owner/repo' form, which checks the repository first."
  fi
}
check_gh_raw "$command"

blocked_patterns=(
  # Matched against scan_command, in which every quoted argument has already
  # been replaced by a placeholder. So a dangerous word inside a commit message
  # cannot be mistaken for the operation it names, and a flag is still seen
  # wherever it sits on the line.
  "git[[:space:]][^;|&]*push[^;|&]*(--force-with-lease|--force|-f)(=|[[:space:];|&]|\$)"
  "git[[:space:]][^;|&]*reset[[:space:]]+--hard([[:space:];|&]|\$)"
  "git[[:space:]]([^;|&]*[[:space:]])?clean([[:space:];|&]|\$)"
  "git[[:space:]][^;|&]*branch[[:space:]]+(-[dD]|--delete)([[:space:];|&]|\$)"
  "git[[:space:]][^;|&]*tag[[:space:]]+(-d|--delete)([[:space:];|&]|\$)"
  "git[[:space:]][^;|&]*push[^;|&]*(--delete|-d)([=[:space:];|&]|\$)"
  "git[[:space:]][^;|&]*push[[:space:]][^;|&]*[[:space:]]:[^[:space:];|&]+([[:space:];|&]|\$)"
  "git[[:space:]][^;|&]*stash[[:space:]]+(clear|drop)([[:space:];|&]|\$)"
  "git[[:space:]][^;|&]*worktree[[:space:]]+remove([[:space:];|&]|\$)"
  "git[[:space:]][^;|&]*remote[[:space:]]+(remove|set-url)([[:space:];|&]|\$)"
  "(^|[[:space:];|&])find[[:space:]][^;|&]*-delete([[:space:];|&]|\$)"
  # Bypassing the commit-time hooks. Those hooks are where the secret scan and
  # the message checks actually run, so skipping them turns the whole contract
  # back into advice. `-n` is spelled out per subcommand on purpose: for commit
  # it means --no-verify, but for push it means --dry-run, which is harmless
  # and must keep working.
  # The short form may be bundled with other short options (-nm), so match a
  # single-dash cluster containing n. Requiring a space before the dash keeps
  # long options such as --no-edit out of it.
  "git[[:space:]][^;|&]*commit[^;|&]*--no-verify([[:space:];|&]|\$)"
  "git[[:space:]][^;|&]*commit[^;|&]*[[:space:]]-[A-Za-z]*n[A-Za-z]*([[:space:];|&]|\$)"
  "git[[:space:]][^;|&]*push[^;|&]*--no-verify([[:space:];|&]|\$)"
)

# Each of these needs a literal `gh`, and each costs a pass over the whole
# command, so a command without one skips them.
gh_patterns=(
  "(^|[[:space:];|&\\/])gh${gh_flags}[[:space:]]+repo${gh_flags}[[:space:]]+delete([[:space:];|&]|\$)"
  # Deleting a release, or one of its files, destroys what was published.
  "(^|[[:space:];|&\\/])gh${gh_flags}[[:space:]]+release${gh_flags}[[:space:]]+delete(-asset)?([[:space:];|&]|\$)"
  "(^|[[:space:];|&\\/])gh${gh_flags}[[:space:]]+api[^;|&]*(-X(=|[[:space:]]*)DELETE|--method(=|[[:space:]]+)DELETE)([[:space:];|&]|\$)"
  "(^|[[:space:];|&\\/])gh${gh_flags}[[:space:]]+(-X(=|[[:space:]]*)DELETE|--method(=|[[:space:]]+)DELETE)${gh_flags}[[:space:]]+api([[:space:];|&]|\$)"
  # Human-review checkpoints. Not irreversible; reserved because integrating a
  # change, delegating that decision to CI, or altering a shared review
  # artifact is a person's call however many automated checks passed.
  # Approving a pull request is reserved too but cannot be matched here: the
  # guard sees a command and cannot tell an author from an independent
  # reviewer, so that rule lives in safety-boundary.md and is enforced by
  # instruction rather than by this guard.
  "(^|[[:space:];|&\\/])gh${gh_flags}[[:space:]]+pr${gh_flags}[[:space:]]+merge([[:space:];|&]|\$)"
  "(^|[[:space:];|&\\/])gh${gh_flags}[[:space:]]+pr${gh_flags}[[:space:]]+(close|reopen)([[:space:];|&]|\$)"
  "(^|[[:space:];|&\\/])gh${gh_flags}[[:space:]]+(pr|repo)[[:space:]][^;|&]*--auto([[:space:];|&=]|\$)"
  "(^|[[:space:];|&\\/])gh${gh_flags}[[:space:]]+--auto(=[^[:space:];|&]*)?${gh_flags}[[:space:]]+(pr|repo)([[:space:];|&]|\$)"
)
if [[ $scan_command =~ gh ]]; then
  blocked_patterns+=("${gh_patterns[@]}")
fi

rm_command_pattern="(^|[[:space:];|&'\"])([^[:space:];|&'\"]*/)?rm[[:space:]]+([^;|&]*)"

if [[ "$scan_command" =~ $rm_command_pattern ]]; then
  rm_arguments=${BASH_REMATCH[3]}
  if [[ "$rm_arguments" == --[[:space:]]* ]]; then
    rm_options=""
  else
    rm_options=${rm_arguments%%[[:space:]]--[[:space:]]*}
  fi

  if [[ "$rm_options" =~ (^|[[:space:]])--recursive([[:space:]]|$) ||
    "$rm_options" =~ (^|[[:space:]])-[[:alnum:]]*[rR][[:alnum:]]*([[:space:]]|$) ]]; then
    block "'$command' is permanently agent-prohibited by the collaborative Git safety boundary. Ask the user to run it directly."
  fi
fi

# Matched against the UNNORMALISED command. Normalisation replaces a quoted
# argument with a placeholder, which is right for a commit message but hides a
# quoted flag value such as -c "core.hooksPath=...". A config assignment is
# never prose, so it is matched raw. Config keys are case-insensitive, and the
# transient -c form, the persistent `git config` form and the environment form
# are all refused: closing one alone moves the bypass a single command earlier.
raw_patterns=(
  "git[[:space:]][^;|&]*-c[[:space:]]*[\"']?[cC][oO][rR][eE]\\.[hH][oO][oO][kK][sS][pP][aA][tT][hH]"
  "git[[:space:]][^;|&]*config[^;|&]*[cC][oO][rR][eE]\\.[hH][oO][oO][kK][sS][pP][aA][tT][hH]"
  "GIT_CONFIG_KEY_[0-9]+=[^;|&]*[cC][oO][rR][eE]\\.[hH][oO][oO][kK][sS][pP][aA][tT][hH]"
)
for pattern in "${raw_patterns[@]}"; do
  if grep -Eq "$pattern" < <(printf '%s\n' "$command"); then
    block "'$command' would disable the commit-time Git hooks, which is permanently agent-prohibited by the collaborative Git safety boundary. Ask the user to run it directly."
  fi
done

for pattern in "${blocked_patterns[@]}"; do
  if grep -Eq "$pattern" < <(printf '%s\n' "$scan_command"); then
    block "'$command' is permanently agent-prohibited by the collaborative Git safety boundary. Ask the user to run it directly."
  fi
done

# A flag's value can be one word to the shell and several to the patterns, as in
# `gh -R $(cat repo) pr merge 12` or `gh -t my\ title pr merge 12`, and a
# variable can hold flags. So the gh rules also read a copy of the command:
# continued lines joined, an escaped character made plain, and each expansion or
# substitution turned into the flag `-x`. It can only add a refusal; everything
# above has already matched the command as written. Each round replaces the
# innermost level, and the copy is checked after each, twice: as it is, and with
# each quoted word that starts with a dash and has no space, such as "-R$repo" or
# "$a$b", read as a flag. Other quoted words stay: they may name what is refused.
normalise() {
  awk '{ if (sub(/\\$/, "")) printf "%s", $0; else print }' \
    | sed -E \
      -e 's/\\([A-Za-z0-9])/\1/g' -e 's/\\./x/g' \
      -e 's/\$\{[^{}]*\}/-x/g' -e 's/\$([A-Za-z_][A-Za-z0-9_]*|[0-9@*#?!$-])/-x/g' \
      -e 's/`[^`]*`/-x/g' -e 's/\$\([^()`]*\)/-x/g' -e 's/"-x"/-x/g'
}
rewritable='[\\$`]'
if [[ $command =~ gh && $command =~ $rewritable ]]; then
  # An escape may cut a multi-byte character. In a UTF-8 locale sed then stops,
  # and grep and bash find no match, so all that follows reads bytes.
  export LC_ALL=C
  copy=$command
  for _ in 1 2 3; do
    next=$(printf '%s\n' "$copy" | normalise) || block "cannot read the command; refusing it."
    [ "$next" != "$copy" ] || break
    copy=$next
    check_gh_raw "$copy"
    flags_copy=$(printf '%s' "$copy" | sed -e 's/"-[^"[:space:]]*"/-x/g') \
      || block "cannot read the command; refusing it."
    check_gh_raw "$flags_copy"
    copy_scan=$(printf '%s' "$flags_copy" | sed -e "s/'[^']*'/QUOTED/g" -e 's/"[^"]*"/QUOTED/g') \
      || block "cannot read the command; refusing it."
    for pattern in "${gh_patterns[@]}"; do
      if grep -Eq "$pattern" < <(printf '%s\n' "$copy_scan"); then
        block "'$command' is permanently agent-prohibited by the collaborative Git safety boundary. Ask the user to run it directly."
      fi
    done
  done
fi
