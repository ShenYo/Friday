#!/bin/bash

set -euo pipefail
# grep reads a text here through a process substitution, not through a pipe and
# not from a here-string. `grep -q` stops at its first match, so in a pipeline
# under pipefail the writer dies of SIGPIPE and the match reads as none. A
# here-string needs a temporary file, and when bash cannot make one the match
# reads as none too. POSIX mode, which POSIXLY_CORRECT in the environment turns
# on, cannot parse a process substitution. The writer's stderr is dropped:
# where SIGPIPE is ignored, bash reports a write that `grep -q` did not wait for.
set +o posix

block() {
  echo "BLOCKED: $1" >&2
  exit 2
}

PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin${PATH:+:$PATH}"
export PATH

for required in cat jq grep sed awk tr; do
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
      || ! grep -Eq '^\*\*\* (Add|Update|Delete) File: .+$' < <(printf '%s\n' "$patch" 2>/dev/null) \
      || [ "$last_line" != '*** End Patch' ]; then
      block "apply_patch payload was not a framed patch with a usable target; refusing it."
    fi

    if grep -Eq '^\*\*\* Delete File: .+$' < <(printf '%s\n' "$patch" 2>/dev/null); then
      block "deleting a file with apply_patch is permanently agent-prohibited by the collaborative Git safety boundary. Ask the user to delete it directly."
    fi

    if grep -Eq '^\*\*\* (Add|Update) File: .+$' < <(printf '%s\n' "$patch" 2>/dev/null) \
      && ! grep -Eqv '^\*\*\* (Begin Patch|End Patch|(Add|Update|Delete) File: .+)$|^$' < <(printf '%s\n' "$patch" 2>/dev/null); then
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
# they sit. A quoted word such as `git "clean"` is read by the second copy below.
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
# below cannot tell a read from a write. Only a whole command that names the key
# last, after options that only read, passes.
read_hooks_path_form='^git config( (--get|--get-all|--show-origin|--show-scope|--local|--global|--system))* core\.hooksPath$'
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
  "git[[:space:]][^;|&]*push[^;|&]*(--delete|-d)([=[:space:];|&]|\$)"
  "git[[:space:]]([^;|&]*[[:space:]])?push[[:space:]]([^;|&]*[[:space:]])?--mirror([[:space:];|&]|\$)"
  "git[[:space:]][^;|&]*push[[:space:]][^;|&]*[[:space:]]:[^[:space:];|&]+([[:space:];|&]|\$)"
  "git[[:space:]][^;|&]*stash[[:space:]]+(clear|drop)([[:space:];|&]|\$)"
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
  "(^|[[:space:];|&\\/])gh${gh_flags}[[:space:]]+api[^;|&]*(-[A-Za-z]*X(=|[[:space:]]*)DELETE|--method(=|[[:space:]]+)DELETE)([[:space:];|&]|\$)"
  "(^|[[:space:];|&\\/])gh${gh_flags}[[:space:]]+(-[A-Za-z]*X(=|[[:space:]]*)DELETE|--method(=|[[:space:]]+)DELETE)${gh_flags}[[:space:]]+api([[:space:];|&]|\$)"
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

# `gh repo edit`, `archive`, `unarchive` and `rename` change repository settings,
# which are a person's to change. They are not among the patterns above, so that
# they have their own message; it reads each copy of the command that they read.
repo_edit="(^|[[:space:];|&\\/])gh${gh_flags}[[:space:]]+repo${gh_flags}[[:space:]]+(edit|archive|unarchive|rename)([[:space:];|&]|\$)"
check_repo_edit() {  # <text>
  local status=0
  grep -Eq "$repo_edit" < <(printf '%s\n' "$1" 2>/dev/null) || status=$?
  case $status in
    0) block "'$command' is refused: 'gh repo edit', 'archive', 'unarchive' and 'rename' change repository settings, and a person changes repository settings. Ask the user to run it. If it is only text, put the text in a file and pass the file with --body-file or -F." ;;
    1) ;;
    *) block "cannot search the command; refusing it." ;;
  esac
}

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
  if grep -Eq "$pattern" < <(printf '%s\n' "$command" 2>/dev/null); then
    block "'$command' would disable the commit-time Git hooks, which is permanently agent-prohibited by the collaborative Git safety boundary. Ask the user to run it directly."
  fi
done

auto_merge_words="(^|[[:space:];|&\\/])gh${gh_flags}[[:space:]]+pr${gh_flags}[[:space:]]+merge[[:space:]]([^;|&]*[[:space:]])?--auto([[:space:];|&=]|\$)"
if [[ $scan_command =~ $auto_merge_words ]]; then
  block "'$command' is refused: auto-merge is armed only as 'gh pr merge <n> --auto --squash -R owner/repo', alone on the line."
fi

# `git log --grep clean` and `git log -- clean` only read, so the word is taken
# out of the copy the patterns below search.
log_read='(^|[;&|][[:space:]]*)(git([[:space:]]+(--no-pager|-C[[:space:]]+[^-[:space:];&|$()<>`][^[:space:];&|$()<>`]*))*[[:space:]]+log([[:space:]][^;&|$()<>`]*)?[[:space:]](--grep[[:space:]=]|--[[:space:]]))clean([[:space:];&|]|$)'
if [[ $scan_command == *log*clean* ]]; then
  scan_command=$(printf '%s\n' "$scan_command" | sed -E "s#$log_read#\\1\\2PATH\\7#g") \
    || block "cannot read the command; refusing it."
fi

# `git diff`, `status`, `log` and `show` only read, and no alias can replace
# them, so the word `clean` is taken out of the copy too where all that follows
# one of them is plain text: `git diff --check: clean`. The git must start a
# command or a line, a Markdown list mark or backquote aside, with only
# --no-pager or -C <path> before the
# subcommand. Plain text holds nothing the shell acts on; a quoted word, marked
# with \003 here, is not plain. A closing backquote before `:` or `,` is allowed
# where one opened before the git.
# Nothing is taken out where the same command could make `git` or the text mean
# something else: an alias, a function, a GIT_ variable, eval, a pipe into a
# shell, or a variable run as a command.
# Regex tests: a glob with two stars takes bash 3.2 seconds on a long text.
redefines='alias|function|git[[:space:]]*\(|GIT_|eval|\|&?[[:space:]]*([^[:space:];|&]*[[:space:]/])?(ba|z|da|k)?sh([[:space:];|&)]|$)|(^|[;&|({[:cntrl:]]|(do|then|else)[[:space:]])[[:space:]]*"?\$[A-Za-z_{@*1-9]'
if [[ $scan_command =~ git && $scan_command =~ clean && $command != *$'\\\n'* \
  && ! $command =~ $redefines ]]; then
  plain='[^][:cntrl:]$`()"'"'"'\\<>;|&]'
  read_start='(^|(^|[^\\<>])[;&|])[[:space:]]*([-*+] +)?'
  read_git='git( +--no-pager| +-C +[A-Za-z0-9_./~][A-Za-z0-9_./~-]*)* +(diff|status|log|show)([: ]'"$plain"'*)?'
  read_end=' clean(( '"$plain"'*)?([;&|]|$))'
  typed_read="s#(${read_start}${read_git})${read_end}#\\1 PATH\\8#g"
  marked_read="s#(${read_start}\`${read_git}(\`[:,]${plain}*))${read_end}#\\1 PATH\\9#g"
  # Twice each, since a match can hold the separator before the next one.
  scan_command=$(printf '%s\n' "$scan_command" \
    | sed -E -e $'s/QUOTED/\003/g' -e "$typed_read" -e "$typed_read" \
      -e "$marked_read" -e "$marked_read" -e $'s/\003/QUOTED/g') \
    || block "cannot read the command; refusing it."
fi

clean_pattern="git[[:space:]]([^;|&]*[[:space:]])?clean([[:space:];|&]|\$)"
for pattern in "${blocked_patterns[@]}"; do
  if grep -Eq "$pattern" < <(printf '%s\n' "$scan_command" 2>/dev/null); then
    if [ "$pattern" = "$clean_pattern" ]; then
      words=$(grep -Eo "$pattern" < <(printf '%s\n' "$scan_command" 2>/dev/null)) \
        || block "cannot search the command; refusing it."
      # Cut first: trimming a long text takes bash 3.2 seconds.
      words=${words:0:200}
      words=${words%%$'\n'*}
      words=${words%"${words##*[![:space:];|&]}"}
      block "'$command' is permanently agent-prohibited by the collaborative Git safety boundary: the guard reads '$words' as git clean. Ask the user to run it directly. If it is only text, put it in a file and pass the file, with --body-file or -F."
    fi
    block "'$command' is permanently agent-prohibited by the collaborative Git safety boundary. Ask the user to run it directly."
  fi
done

if [[ $scan_command =~ gh ]]; then
  check_repo_edit "$scan_command"
fi

# What Git can undo: deleting a local branch or tag, a worktree or a tracked
# file without force, and changing a remote. These are judged last, after every
# refusal, and Claude Code asks the person instead of refusing.
recoverable=false
for pattern in \
  "git[[:space:]][^;|&]*branch[[:space:]]+(-[dD]|--delete)([[:space:];|&]|\$)" \
  "git[[:space:]][^;|&]*tag[[:space:]]+(-d|--delete)([[:space:];|&]|\$)" \
  "git[[:space:]][^;|&]*worktree[[:space:]]+remove([[:space:];|&]|\$)" \
  "git[[:space:]][^;|&]*remote[[:space:]]+(remove|set-url)([[:space:];|&]|\$)"; do
  if grep -Eq "$pattern" < <(printf '%s\n' "$scan_command" 2>/dev/null); then recoverable=true; fi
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
check_gh_rewritten() {  # <text>
  local copy=$1 next flags_copy copy_scan pattern
  [[ $copy =~ $rewritable ]] || return 0
  # An escape may cut a multi-byte character. In a UTF-8 locale sed then stops,
  # and grep and bash find no match, so all that follows reads bytes.
  export LC_ALL=C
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
      if grep -Eq "$pattern" < <(printf '%s\n' "$copy_scan" 2>/dev/null); then
        block "'$command' is permanently agent-prohibited by the collaborative Git safety boundary. Ask the user to run it directly."
      fi
    done
    check_repo_edit "$copy_scan"
  done
}
if [[ $command =~ gh ]]; then
  check_gh_rewritten "$command"
fi

# Everything above reads the command as one text, so `(git reset --hard)`,
# `$(…)`, a backquote or a quoted `"merge"` hides what it refuses. The same
# rules now also read a second copy, made by walking the command as the shell
# does: each command on its own line at any depth, a quoted
# word without a blank plain, a quoted text with one as QUOTED, and neither a
# comment nor a heredoc body, except for what runs inside an unquoted one. It
# can only add a refusal.
split_program='
# Writes each command of a shell text on its own line, at any depth: a quoted
# word without a blank is written plain, a quoted text with one as QUOTED, a
# substitution as -x in the word that holds it, a comment or the body of a
# heredoc not at all. With texts set, a quoted text that runs as a command (an
# alias given with -c or set with git config, rebase --exec, submodule foreach,
# bash, sh or zsh with -c) is also written apart, each of its lines after \002,
# and a line that is only \002 ends it: the caller walks it again as a command
# of its own. One that git itself is given is written on a line of its own as
# well, only unquoted. Types: c command, a arithmetic, l array, q double quotes,
# s single quotes, e $ quotes, h the body of an unquoted heredoc.
function push(t, cl) { d++; type[d] = t; close_[d] = cl; n[d] = 0; tail[d] = ""; blank[d] = 0; par[d] = 0; brace[d] = 0; keep[d] = "" }
# A frame keeps its text in chunks: one string that grows would be quadratic.
function add(x) { tail[d] = tail[d] x; if (length(tail[d]) > 200) { piece[d, ++n[d]] = tail[d]; tail[d] = "" } }
function lit(x) {  # text taken literally: it can end no word and no command
  # A name the gh api rules refuse is kept beside the QUOTED that hides it.
  if (match(x, /enablePullRequestAutoMerge|mergePullRequest|pulls\/[^\/ \t]+\/merge($|[^A-Za-z0-9_-])/)) {
    keep[d] = "/" substr(x, RSTART, RLENGTH)
  }
  if (x ~ /[ \t]/) blank[d] = 1
  else if (type[d] !~ /[qse]/) x = plain(x)  # a quoted one waits for pop()
  add(x)
}
function plain(x) { gsub(/[;|&<>()\047"`#\\\n]/, "_", x); return x }
function run_out(x,   c) {  # prints x; a text quoted inside it as the walk would
  while (inner == "\047" ? match(x, /\047/) : match(x, /\\.|["\047]/)) {
    c = substr(x, RSTART, RLENGTH)
    if (length(c) > 1 || inner != "" && c != inner) {
      run_part(substr(x, 1, RSTART + RLENGTH - 1))
    } else {
      run_part(substr(x, 1, RSTART - 1))
      if (inner == "") inner = c; else run_end(1)
    }
    x = substr(x, RSTART + RLENGTH)
  }
  run_part(x)
}
function run_part(x) {
  if (inner == "") { printf "%s", x; return }
  held[++helds] = x
  if (x ~ /[ \t]/) wide = 1
}
function run_end(closed,   i) {  # a quote that is never closed hides nothing
  if (closed && wide) printf "QUOTED"
  else for (i = 1; i <= helds; i++) printf "%s", closed ? plain(held[i]) : held[i]
  inner = ""; helds = 0; wide = 0
}
function run_text(   p, i, shell, git, set, prefix, x) {  # the frame above d is a quoted text with a blank
  p = (n[d] ? piece[d, n[d]] : "") tail[d]
  if (!index(p, "rebase") && !index(p, "foreach") && !index(p, "-c") && !index(p, "alias.") && p !~ /sh[ \t]/) return
  sub(/^.*[;|&\n]/, "", p)
  shell = p ~ /(^|[^A-Za-z0-9_.-])(ba|z)?sh([ \t]+([-+][A-Za-z]*[oO][ \t]+[A-Za-z_]+|[-+][^ \t]+))*[ \t]+-[A-Za-z]*c[A-Za-z]*([ \t]+-[-A-Za-z]*)*[ \t]*$/
  git = p ~ /(^|[^A-Za-z0-9_-])git[ \t]/
  if (!shell && !git) return
  piece[d + 1, ++n[d + 1]] = tail[d + 1]; tail[d + 1] = ""
  if (git) {
    if (p ~ /[ \t]-c[ \t]*$/ && sub(/^alias\.[^=]*=/, "", piece[d + 1, 1]) || p ~ /[ \t]-c[ \t]*alias\.[^= \t]*=$/) {
      if (!sub(/^!/, "", piece[d + 1, 1])) prefix = "git "
    } else if (p ~ /[ \t]config[ \t](.*[ \t])?alias\.[^= \t]+[ \t]+$/) {
      set = 1  # only walked
      if (!sub(/^!/, "", piece[d + 1, 1])) prefix = "git "
    } else if (p !~ /[ \t]rebase[ \t](.*[ \t])?(-[a-z]*x|--exec)[= \t]*$/ && p !~ /[ \t]submodule[ \t](.*[ \t])?foreach[ \t]/) git = 0
  }
  if (!shell && !git) return
  if (git && !set) {
    printf "%s", prefix
    for (i = 1; i <= n[d + 1]; i++) run_out(piece[d + 1, i])
    run_end(0)
    printf "\n"
  }
  printf "\002%s", prefix
  for (i = 1; i <= n[d + 1]; i++) {
    x = piece[d + 1, i]
    gsub(/\n/, "\n\002", x)
    printf "%s", x
  }
  printf "\n\002\002\n"
}
function flush(   i) { for (i = 1; i <= n[d]; i++) printf "%s", piece[d, i]; printf "%s\n", tail[d]; n[d] = 0; tail[d] = "" }
function pop(   i, t) {
  t = type[d]
  if (t == "q" || t == "s" || t == "e") {
    d--
    if (blank[d + 1]) { if (texts) run_text(); add("QUOTED" keep[d + 1]) }
    else { for (i = 1; i <= n[d + 1]; i++) add(plain(piece[d + 1, i])); add(plain(tail[d + 1])) }
    return
  }
  if (t == "c" || t == "a") flush()
  d--
  if (close_[d + 1] != "" && t != "h") add(sub_[d + 1] ? "-x_" : ";")
}
function take(   c) {  # the next character, off the next token
  c = substr(ch[i + 1], 1, 1)
  if (length(ch[i + 1]) == 1) i++
  else ch[i + 1] = substr(ch[i + 1], 2)
  return c
}
function open(t, cl, isSub) { if (!isSub) add(";"); push(t, cl); sub_[d] = isSub }
BEGIN { d = 0; push("c", ""); hn = 0; hi = 0; prev = "\n" }
$0 == "" { next }
$0 != "\001\001" { ch[++len] = $0; next }
len == 1 && ch[1] == "\002" {  # one text has ended: the next starts afresh
  while (d > 0) pop()
  push("c", ""); hn = 0; hi = 0; skipping = 0; len = 0; prev = "\n"
  next
}
{  # one line of the command has been read
  first = 1
  if (type[d] == "h" || skipping) {
    w = delim[hi]; k = 0; line = ""
    while (k < len && length(line) < length(w)) {
      x = ch[++k]
      if (k == 1 && tabs[hi]) sub(/^\t+/, "", x)
      line = line x
    }
    if (k == 0 && len == 1 && tabs[hi] && ch[1] ~ /^\t+$/) k = 1
    if (line == w && (k == len || ch[k + 1] == close_[skipping ? d : d - 1])) {
      if (!skipping) d--
      skipping = 0
      if (hi < hn) { hi++; if (quoted[hi]) skipping = 1; else push("h", "") }
      else { hi = 0; hn = 0 }
      if (k == len) { len = 0; next }
      first = k + 1
    } else if (skipping) { len = 0; next }
  }
  joined = 0
  for (i = first; i <= len; i++) {
    x = ch[i]; y = i < len ? ch[i + 1] : ""; t = type[d]
    if (t == "s") {
      if (x == "\047") pop(); else lit(x)
    } else if (t == "e") {
      if (x == "\047") pop()
      else if (x == "\\" && i < len) { take(); lit("_") }
      else lit(x)
    } else if (x == "\\") {
      if (i == len) { joined = 1; continue }  # prev stays: the line goes on
      else if (t == "h") take()
      else if (close_[d] == "`" && y == "`") { i++; open("c", "\\`", 1) }
      else if (close_[d] == "\\`" && y == "`") { i++; pop() }
      else if (t != "q" || brace[d] || index("\"\\$`", substr(y, 1, 1))) { z = take(); if (t != "q" && z ~ /[ \t]/) z = "_"; lit(z) }
      else add("_")
    } else if (x == "$" && y == "$") {
      i++; add("$$"); prev = "x"; continue
    } else if (x == "$" && y == "(") {
      i++
      if (i < len && ch[i + 1] == "(") { i++; open("a", "))", 1) } else open("c", ")", 1)
      prev = "("; continue
    } else if (x == "`") {
      if (close_[d] == "`") { pop(); prev = "x" } else { open("c", "`", 1); prev = "`" }
      continue
    } else if (t == "h") {
      continue
    } else if (x == "$" && substr(y, 1, 1) == "{") {
      # Inside ${...} a quote, # or parenthesis is not what it is outside. A
      # single quote counts within double quotes only after %, # or /.
      brace[d]++
      z = y
      for (j = i + 2; j <= len && j < i + 8; j++) z = z ch[j]
      pat[d] = z ~ /^\{!?[A-Za-z0-9_@*]+(\[[^]]*\])?[#%\/]/
      add(x)
    } else if (x == "}" && brace[d] > 0) {
      brace[d]--; add(x)
    } else if (t == "q") {
      if (x == "\"") {
        if (!brace[d]) pop()
        else if (d > 100) exit 3
        else push("q", "")
      } else if (x == "\047" && brace[d] && pat[d]) push("s", "")
      else if (x == "$" && y == "\047" && brace[d] && pat[d]) { i++; push("e", "") }
      else lit(x)
    } else if (x == "\047") {
      push("s", "")
    } else if (x == "\"") {
      push("q", "")
    } else if (x == "$" && y == "\047") {
      i++; push("e", "")
    } else if (x == "$" && y == "\"") {
      continue
    } else if (brace[d] > 0 && index("#()<>", x)) {
      add(x)
    } else if (x == "#" && t != "a" && index(" \t\n;|&()`", prev)) {  # in zsh, $((#x)) is no comment
      break
    } else if (x == "(") {
      if (t == "a") { par[d]++; add(";") }
      else if (y == "(") { i++; open("a", "))", 0) }
      else if (prev == "=") open("l", ")", 1)
      else open("c", ")", prev == "<" || prev == ">")
    } else if (x == ")") {
      if (t == "a") {
        if (par[d] > 0) { par[d]--; add(";") }
        else { if (y == ")") i++; isq = sub_[d]; pop(); if (isq) { prev = "x"; continue } }
      } else if (close_[d] == ")") {
        # `$(date)#tag` is one word, so no comment starts there.
        isq = sub_[d]; pop(); if (isq) { prev = "x"; continue }
      } else add(";")
    } else if (x == "<" && y == "<" && t != "a") {
      i += 2
      dash = 0; isq = 0; w = ""; q = ""
      if (i <= len && substr(ch[i], 1, 1) == "-") { dash = 1; if (length(ch[i]) == 1) i++; else ch[i] = substr(ch[i], 2) }
      for (; i <= len; i++) {
        # Built one token at a time, so a long delimiter takes quadratic time.
        if (length(w) > 1000) exit 3
        z = ch[i]
        if (q != "") { if (z == q) q = ""; else w = w z; continue }
        if (w == "" && !isq) { sub(/^[ \t]+/, "", z); if (z == "") continue }
        if (z == "\047" || z == "\"") { q = z; isq = 1 }
        else if (z == "\\") { isq = 1; if (i < len) w = w take() }
        else if (z ~ /^[;|&()<>`]$/) break
        else if (match(z, /[ \t]/)) {
          w = w substr(z, 1, RSTART - 1); ch[i] = substr(z, RSTART); break
        } else w = w z
      }
      i--
      if (length(w) > 1000) exit 3
      if (w != "" || isq) { hn++; delim[hn] = w; quoted[hn] = isq; tabs[hn] = dash }
      add(" ")
    } else if (x == "<" || x == ">") {
      if (!index("<>0123456789&", prev)) add(" ")
      add(x)
    } else {
      add(x)
    }
    prev = length(x) == 1 ? x : substr(x, length(x))
  }
  len = 0
  if (joined) next
  t = type[d]
  if (t == "q" || t == "s" || t == "e") add("\n")
  else if (t == "c" || t == "a" || t == "l") {
    add("\n")
    if (t == "c" && hn > 0 && hi == 0) { hi = 1; if (quoted[1]) skipping = 1; else push("h", "") }
  }
  prev = "\n"
}
END { while (d > 0) pop() }
'
export LC_ALL=C
# A command in which no quote, escape or line break can be hiding git, gh, rm or
# find has nothing this part could add, so it is not walked, unless a variable may
# stand for git: then it also holds a git word and what makes that one refused.
bare=$(printf '%s' "$command" | tr -d '"\\\\$\n'"'") \
  || block "cannot read the command; refusing it."
if ! [[ $bare =~ git|GIT|gh|rm|find ]]; then
  [[ $command =~ \$ ]] || exit 0
  status=0
  grep -Eq '(push|reset|stash|worktree|branch)[^;|&]*[[:space:]](-[[:alpha:]]*[dDf]|--(force|fo|hard|de|m|keep|pru|no-veri)|:|\+|drop|clear|remove)' \
    < <(printf '%s\n' "$bare" 2>/dev/null) || status=$?
  [ "$status" -ne 1 ] || exit 0
fi
# sed puts each character that means something to the shell on a line of its own,
# and ends each line of the command with two \001, so awk need not walk a long
# word character by character.
texts=''
if [[ $bare =~ rebase|foreach|alias|sh[[:space:]]+[-+] ]]; then texts=1; fi
special=$'[\\\\\'"$()}`<>#;|&\001]'
split_copy=$(printf '%s\n' "$command" \
  | sed -e $'s/\002//g' -e "s/$special/\\
&\\
/g" -e $'s/$/\\\n\001\001/' \
  | awk -v texts="$texts" "$split_program") \
  || block "cannot split the command; refusing it."
# The texts that run as commands are walked in their turn, substitutions and
# groups included, and the result joins the copy. Once: a text quoted again
# inside one stays a quoted word.
if [ -n "$texts" ]; then
  run_texts=$(printf '%s\n' "$split_copy" | sed -n $'s/^\002//p') \
    || block "cannot split the command; refusing it."
  if [ -n "$run_texts" ]; then
    walked=$(printf '%s\n' "$run_texts" \
      | sed -e "s/$special/\\
&\\
/g" -e $'s/$/\\\n\001\001/' \
      | awk -v texts='' "$split_program") \
      || block "cannot split the command; refusing it."
    split_copy=$(printf '%s\n' "$split_copy" | sed $'/^\002/d') \
      || block "cannot split the command; refusing it."
    split_copy+=$'\n'$walked
  fi
fi
check_gh_raw "$split_copy"
# The rm rule above reads the first `rm` only, so the copy gets it as a pattern:
# a recursive option before any `--`.
rm_word='([^-[:space:];|&][^[:space:];|&]*|-[^-[:space:];|&][^[:space:];|&]*|--[^[:space:];|&]+)'
# The git rules above find their word anywhere on the line. The copy shows quoted
# words plain, as in `git log --grep="commit" -n 5`, so here each rule takes the
# word only where git takes a subcommand: after git and what may precede it.
word='[^[:space:];|&]'
git_value_flag='(-[cC]|--git-dir|--work-tree|--namespace|--config-env|--attr-source)'
git_redirect='[0-9&]*[<>]+&?[[:space:]]*[^[:space:];|&<>]+'
git_options="([[:space:]]+(${git_value_flag}[[:space:]]+${word}+|[-\$]${word}*|QUOTED${word}*|${git_redirect}))*"
git_global="(^|[^[:alnum:]_-])git${git_options}[[:space:]]+"
rest='([[:space:]][^;|&]*)?[[:space:]]'
end='([[:space:];|&]|$)'
hooks_path='[cC][oO][rR][eE]\.[hH][oO][oO][kK][sS][pP][aA][tT][hH]'
split_patterns=(
  "${git_global%'[[:space:]]+'}[[:space:]]+-c[[:space:]]*${hooks_path}"
  "${git_global}config([[:space:]][^;|&]*)?${hooks_path}"
  "${git_global}clone${rest}-c[[:space:]]*${hooks_path}"
  "${raw_patterns[2]}"
  "${git_global}push${rest}(--force-with-lease|--force|-f)(=|[[:space:];|&]|\$)"
  "${git_global}push${rest}(--delete|-d)(=|[[:space:];|&]|\$)"
  "${git_global}push${rest}--mirror${end}"
  "${git_global%'[[:space:]]+'}[[:space:]]+-c[[:space:]]*[rR][eE][mM][oO][tT][eE]\.${word}+\.[mM][iI][rR][rR][oO][rR](=([tT][rR][uU][eE]|[yY][eE][sS]|[oO][nN]|[1-9][0-9]*))?${git_options}[[:space:]]+push${end}"
  "${git_global}push${rest}:${word}+${end}"
  "${git_global}(commit|push)${rest}--no-verify${end}"
  "${git_global}commit${rest}-[A-Za-z]*n[A-Za-z]*${end}"
  "${git_global}reset${rest}--hard${end}"
  "${git_global}clean${end}"
  "${git_global}stash[[:space:]]+(clear|drop)${end}"
  "(^|[[:space:];|&])find[[:space:]][^;|&]*-delete${end}"
  "(^|[[:space:];|&])([^[:space:];|&]*/)?rm([[:space:]]+${rm_word})*[[:space:]]+(--recursive|-[[:alnum:]]*[rR][[:alnum:]]*)([[:space:];|&]|\$)"
)
if [[ $split_copy =~ gh ]]; then
  split_patterns+=("${gh_patterns[@]}")
fi
split_args=()
for pattern in "${split_patterns[@]}"; do
  split_args+=(-e "$pattern")
done
# A third copy says the same more plainly: no redirection, so that none cuts a
# command or separates its words; and where a command starts, a dashed program
# such as git-push, or a variable before a word that is hardly any other
# program's, reads as git.
command_start='(^|[;|&{!])[[:space:]]*((env|command|exec|time|nohup|sudo|if|elif|then|else|while|until|do|[[:alpha:]_][[:alnum:]_]*=[^[:space:];|&]*)[[:space:]]+)*'
variable='\$([[:alpha:]_][[:alnum:]_]*|\{[[:alpha:]_][^{}[:space:]]*\})'
plain_copy=$split_copy
if [[ $plain_copy =~ [\<\>] ]]; then
  plain_copy=$(printf '%s\n' "$plain_copy" | sed -E \
    -e 's/(^|[[:space:]])[0-9]+([<>])/\1\2/g' \
    -e 's/(&>>?|<>|<<<|>>|>\||[<>]&|[<>])[[:space:]]*[^[:space:];|&<>]*/ /g') \
    || block "cannot read the command; refusing it."
fi
git_word='(branch|checkout|clean|commit|config|filter-branch|gc|push|reflog|remote|reset|restore|rm|stash|switch|tag|update-ref|worktree)'
if [[ $plain_copy =~ git-$git_word ]]; then
  # A dashed program also counts after these programs, their options and what
  # an option takes.
  value='[[:space:]]+[^[:space:];|&]+'
  dash='[[:space:]]+-[^[:space:];|&]*'
  wrapper="sudo(${dash}|[[:space:]]+(-[[:alnum:]]*[CDRTUghprtu]|--(user|group|chdir|host|prompt|role|type))${value})*"
  wrapper+="|env(${dash}|[[:space:]]+(-[[:alnum:]]*[CPSu]|--(chdir|unset))${value})*"
  # The duration is any one word: it may come from a variable.
  wrapper+="|timeout(${dash}|[[:space:]]+(-[[:alnum:]]*[ks]|--(kill-after|signal))${value})*${value}"
  wrapper+="|xargs(${dash}|[[:space:]]+(-[[:alnum:]]*[EIJLPRSadns]|--(arg-file|delimiter|max-args|max-procs))${value})*"
  # One list of what may stand before it: two repeated groups would be searched
  # many times over.
  dashed_start="(^|[;|&{!])[[:space:]]*((${wrapper}|command|exec|time|nohup|if|elif|then|else|while|until|do|[[:alpha:]_][[:alnum:]_]*=[^[:space:];|&]*)[[:space:]]+)*"
  # Each dashed name is marked first, so that the prefix is one group, kept as
  # it is: the xargs rule below still sees its xargs.
  mark=$'\003'
  plain_copy=$(printf '%s\n' "$plain_copy" \
    | sed -E -e "s#git-${git_word}([[:space:];|&]|\$)#${mark}\\1\\2#g" \
      -e "s#(${dashed_start})([^[:space:];|&]*/)?${mark}#\\1 git #g" \
      -e "s#${mark}#git-#g") \
    || block "cannot read the command; refusing it."
fi
if [[ $plain_copy =~ \$ ]]; then
  plain_copy=$(printf '%s\n' "$plain_copy" \
    | sed -E "s#${command_start}${variable}(${git_options}[[:space:]]+(push|reset|stash|worktree|branch)[[:space:]])#\\1 git\\5#g") \
    || block "cannot read the command; refusing it."
fi
search_copy() {  # <text>
  local status=0
  grep -Eq "${split_args[@]}" < <(printf '%s\n' "$1" 2>/dev/null) || status=$?
  case $status in
    0) block "'$command' is permanently agent-prohibited by the collaborative Git safety boundary. Ask the user to run it directly." ;;
    1) ;;
    *) block "cannot search the command; refusing it." ;;
  esac
}
search_copy "$split_copy"
if [[ $split_copy =~ gh ]]; then check_repo_edit "$split_copy"; fi
if [ "$plain_copy" != "$split_copy" ]; then
  search_copy "$plain_copy"
  if [[ $plain_copy =~ gh ]]; then
    check_gh_raw "$plain_copy"
    check_repo_edit "$plain_copy"
  fi
fi

# More spellings of what the rules above refuse, each the rest of a git command
# and what to write instead. Searched after them, so that what they refuse keeps
# its message. One pattern holds them all, which keeps a long command quick.
spelled=(
  "push${rest}(-[46nquv]*[df][46dfnquv]*(o[^[:space:];|&]*)?|--(fo(r(c(e-w[a-z-]*)?)?)?|m(i(r(r(o)?)?)?)?|pru(ne?)?|de(l(e(t)?)?)?|no-verif?)(=${word}*)?|\+${word}+)${end}"
  "push without that option or the leading +, as in 'git push -u origin <branch>'. A forced push, a remote deletion, a mirror push or skipping the hooks is the user's to run."
  "commit${rest}--no-verif?${end}"
  "commit without that option and let the hooks run. Skipping them is the user's to run."
  "reset${rest}--(merge|keep)${end}"
  "write 'git reset --soft <commit>' to move the branch and keep the files, or 'git revert <commit>' to undo a commit. Otherwise ask the user to run it."
  "(checkout${rest}(-[23dlmpqt]*f[[:alnum:]]*|--force)|switch${rest}(-[dmqt]*f[[:alnum:]]*|--force|--discard-changes))${end}"
  "write 'git switch <branch>' without the option that discards changes. If uncommitted changes are in the way, commit them first, or ask the user."
  "update-ref${rest}-d${end}"
  "leave the ref in place, and ask the user to delete it."
  "(reflog[[:space:]]+expire|gc${rest}--prune=(now|all))${end}"
  "write 'git gc' without --prune, or 'git reflog' to read. Expiring or pruning what can still be recovered is the user's to run."
  "filter-branch${end}"
  "add a commit instead, such as 'git revert <commit>'. Rewriting history is the user's to run."
)
spelled_any=''
for ((i = 0; i < ${#spelled[@]}; i += 2)); do
  spelled_any+="${spelled_any:+|}${spelled[i]}"
done
spelled_any="${git_global}(${spelled_any})"
# Asking these two for help changes nothing.
help_asked='(git[[:space:]]+)(reflog[[:space:]]+expire|filter-branch)([[:space:]][^;|&]*)?[[:space:]](-h|--help)[[:space:]]*($|[;|&])'
search_spelled() {  # <text>
  local status=0 i text=$1
  if [[ $text =~ (expire|filter-branch)[^$'\n']*(-h|--help) ]]; then
    text=$(printf '%s\n' "$text" | sed -E "s#$help_asked#\\1help\\5#g") \
      || block "cannot read the command; refusing it."
  fi
  grep -Eq "$spelled_any" < <(printf '%s\n' "$text" 2>/dev/null) || status=$?
  case $status in
    0) ;;
    1) return 0 ;;
    *) block "cannot search the command; refusing it." ;;
  esac
  # Something matched; search again, rule by rule, for what to say.
  for ((i = 0; i < ${#spelled[@]}; i += 2)); do
    if grep -Eq "${git_global}${spelled[i]}" < <(printf '%s\n' "$text" 2>/dev/null); then
      block "'$command' is permanently agent-prohibited by the collaborative Git safety boundary: ${spelled[i + 1]}"
    fi
  done
  block "cannot search the command; refusing it."
}
search_spelled "$split_copy"
if [ "$plain_copy" != "$split_copy" ]; then search_spelled "$plain_copy"; fi

# Overwriting files in the working tree loses what is not committed, and the
# guard cannot see whether anything is. `git restore` does it unless it names
# --staged and not --worktree. `git checkout` does it when it is given a path:
# after `--`, or as a word with a leading dot, which no branch name has; xargs adds
# the paths after a `--` that ends the command. Naming a side of a conflict stays
# free.
if [[ $plain_copy =~ restore|checkout ]]; then
  # A word that is not --worktree or a cluster with W: what follows -s is its
  # value, and -x_ stands for a substitution.
  no_worktree='([^-[:space:]][^[:space:]]*|-x_[^[:space:]]*|-[Smpq]*(s[^[:space:]]*)?|--([^w[:space:]][^[:space:]]*)?)'
  status=0
  discards=$(grep -Eo \
    -e "${git_global}(restore([[:space:]][^;|&]*)?|checkout${rest}(--[[:space:]]+${word}|\.)[^;|&]*)" \
    -e "(^|[^[:alnum:]_-])xargs([[:space:]][^;|&]*)?${git_global}checkout${rest}--[[:space:]]*([;|&]|\$)" \
    < <(printf '%s\n' "$plain_copy" 2>/dev/null)) || status=$?
  [ "$status" -le 1 ] || block "cannot search the command; refusing it."
  if [ -n "$discards" ]; then
    status=0
    grep -Evq \
      -e "restore([[:space:]]+${no_worktree})*[[:space:]]+(--st[aged]*|-[mpq]*S[Smpq]*(s[^[:space:]]*)?)([[:space:]]+${no_worktree})*[[:space:]]*\$" \
      -e "restore[[:space:]]+(-h|--help)[[:space:]]*\$" \
      -e "(restore|checkout)[[:space:]](.*[[:space:]])?--(ours|theirs)[[:space:]]" \
      < <(printf '%s\n' "$discards" 2>/dev/null) || status=$?
    [ "$status" -eq 1 ] \
      || block "'$command' would overwrite uncommitted changes, which is permanently agent-prohibited by the collaborative Git safety boundary. Ask the user to run it directly."
  fi
fi
if [[ $split_copy =~ gh ]]; then
  check_gh_rewritten "$split_copy"
fi

# Every refusal has been judged. What is left is what Git can undo.
named() { printf '%s' "git[[:space:]]([^;|&]*[[:space:]])?$1([[:space:]]|\$)"; }
candidate_patterns=(
  -e "${git_global}branch${rest}(-[afilqrv]*[dD][afilqrvdD]*|--delete)${end}"
  -e "$(named 'tag[[:space:]]+(-d|--delete)')"
  -e "${git_global}tag([[:space:]]+([^-[:space:]]|-x_)${word}*)+[[:space:]]+(-d|--delete)${end}"
  -e "$(named 'worktree[[:space:]]+remove')"
  -e "$(named 'remote[[:space:]]+(remove|set-url)')"
  -e "${git_global}rm${end}"
  -e "${git_global}remote([[:space:]]+(-v|--verbose))*[[:space:]]+(remove|rm|set-url)${end}"
)
# The `&` of a redirection ends no command, so it goes before the typed text is cut
# there. One digit: zsh reads more of them as a word.
harmless='([0-9]?>&[0-9]+|[0-9]?[<>]&-|(&|[0-9]?)>>?[[:space:]]*/dev/null)'
segments=$(printf '%s\n' "$plain_copy" | tr ';|&' '\n\n\n') || block "cannot read the command; refusing it."
status=0
grep -Eq "${candidate_patterns[@]}" < <(printf '%s\n' "$segments" 2>/dev/null) || status=$?
[ "$status" -le 1 ] || block "cannot search the command; refusing it."
if [ "$status" -eq 1 ] && ! "$recoverable"; then
  exit 0
fi

refusal="'$command' is permanently agent-prohibited by the collaborative Git safety boundary. Ask the user to run it directly."
# Claude Code is known by the path its launcher runs and by its payload. It is
# asked only in the permission modes where an ask reaches the person.
case ${BASH_SOURCE[0]} in
  .claude/hooks/guard-collaborative-git.sh | */.claude/hooks/guard-collaborative-git.sh) ;;
  *) block "$refusal" ;;
esac
printf '%s' "$input" | jq -e '.hook_event_name == "PreToolUse"
  and (.permission_mode == "default" or .permission_mode == "acceptEdits" or .permission_mode == "auto")' \
  >/dev/null 2>&1 || block "$refusal"

# The person sees one reason for the whole line, so the ask needs every command
# on it, as typed, to be one of the forms below; the list says what may be there,
# and all else is refused. No form takes an expansion, a substitution, a heredoc,
# a comment, a group or a redirection to a file.
unclear="'$command' is refused: it deletes or changes something Git can undo, and the guard asks the user only when it can read the whole line. Run that Git command on its own line, written plainly: no variable, substitution, group, comment, heredoc, redirection to a file, and no forced, recursive or abbreviated option. Or ask the user to run it."
b=$'[ \t]'
# A word: no option, and nothing in it that can turn into one or into a command.
value="([[:alnum:]_./@:~][][:alnum:]_./@:~%+,=*?-]*|\"[^]\"\$\`\\!-][^\"\$\`\\!]*\"|'[^'-][^']*')"
git_plain="^${b}*git(${b}+(--no-pager|-C${b}+${value}))*${b}+"
forms=(
  'delete a local branch' "branch(${b}+(-[rq]|--remotes|--quiet))*${b}+(-[qr]*[dD][dDrq]*|--delete)(${b}+(-[dDrq]+|--delete|--remotes|--quiet|--|${value}))+"
  'delete a local tag' "tag${b}+(-d|--delete)(${b}+(--|${value}))+"
  'remove a worktree (its ignored files go too, and Git cannot restore them)' "worktree${b}+remove(${b}+(--|${value}))+"
  'remove tracked files' "rm(${b}+(--cached|--quiet|--dry-run|--ignore-unmatch|-[qn]|--|${value}))+"
  'remove a remote (its URL is not kept, so note it first)' "remote(${b}+(-v|--verbose))*${b}+(remove|rm)(${b}+${value})+"
  "change a remote's URL (the old URL is not kept, so note it first)" "remote${b}+set-url(${b}+(--push|--add|--delete|${value}))+"
)
# What may stand beside one: commands that change nothing.
plain=(
  -e "^${b}*\$"
  -e "^${b}*(cd${b}+${value}|pwd|true)${b}*\$"
  -e "^${b}*echo(${b}+(-+|\\\$\\?|${value}))*${b}*\$"
  -e "^${b}*(cat|head|tail|wc)(${b}+(-[[:alnum:]]+|${value}))*${b}*\$"
  -e "${git_plain}(status|worktree${b}+list|branch|remote)(${b}+(-[abrsv]|-vv|-sb|--short|--porcelain|--list|--show-current))*${b}*\$"
  -e "${git_plain}log(${b}+(--oneline|-[0-9]+))*${b}*\$"
)
typed=$(printf '%s\n' "$command" | sed -E -e "s#(${b}+${harmless})+${b}*([;|&]|\$)# \\4#g" \
  | tr ';|&' '\n\n\n') || block "cannot read the command; refusing it."
operations=''
for ((i = 0; i < ${#forms[@]}; i += 2)); do
  pattern="${git_plain}${forms[i + 1]}${b}*\$"
  plain+=(-e "$pattern")
  if grep -Eq "$pattern" < <(printf '%s\n' "$typed" 2>/dev/null); then
    operations="${operations:+$operations, }${forms[i]}"
  fi
done
[ -n "$operations" ] || block "$unclear"
status=0
grep -Evq "${plain[@]}" < <(printf '%s\n' "$typed" 2>/dev/null) || status=$?
[ "$status" -eq 1 ] || block "$unclear"

jq -cn --arg reason "This would $operations. Agent: before calling it again, state the intent, why it is needed and what you checked. Person: allow it only if that is what you want." \
  '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"ask",permissionDecisionReason:$reason}}' \
  || block "$refusal"
