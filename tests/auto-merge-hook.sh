#!/usr/bin/env bash
# The shipped Bash guard allows `gh pr merge <n> --auto --squash -R owner/repo`
# as the whole command, and only when .agents/bin/check-auto-merge passes for
# that pull request; any other form with --auto stays blocked. The guard is
# copied beside a stub check script, so no network is involved. It is also run
# through a symlink, the way the Claude Code launcher reaches it.
# CI passes an output directory as $1, which this test does not use.
set -euo pipefail
root=$(cd "$(dirname "$BASH_SOURCE")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/.agents/hooks" "$work/.agents/bin" "$work/.claude/hooks"
cp "$root/payload/.agents/hooks/guard-collaborative-git.sh" "$work/.agents/hooks/"
ln -s ../../.agents/hooks/guard-collaborative-git.sh "$work/.claude/hooks/guard-collaborative-git.sh"
stub=$work/.agents/bin/check-auto-merge
failures=0

stub_check() { # <exit status> <reason>
  printf '#!/bin/bash\necho "$*" > "%s/args"\necho "%s" >&2\nexit %s\n' "$work" "$2" "$1" > "$stub"
  chmod +x "$stub"
  rm -f "$work/args"
}
guard() { # <command> [guard path]; sets out and code
  local g=${2:-$work/.agents/hooks/guard-collaborative-git.sh}
  set +e
  out=$(jq -cn --arg c "$1" '{tool_name:"Bash", tool_input:{command:$c}}' | "$g" 2>&1)
  code=$?
  set -e
}
expect() { # <name> <exit> <output substring> <command> [guard path]
  guard "$4" "${5:-}"
  if [ "$code" -ne "$2" ] || [[ $out != *"$3"* ]]; then
    echo "FAIL: $1 (exit $code, wanted $2 and '$3'): $out"
    failures=$((failures + 1))
  else
    echo "ok: $1"
  fi
}
armed='gh pr merge 12 --auto --squash -R o/r'

stub_check 0 'check-auto-merge: ok'
expect "armed form with a passing check is allowed" 0 "" "$armed"
[ "$(cat "$work/args")" = "12 -R o/r" ] \
  || { echo "FAIL: the check got '$(cat "$work/args")', wanted '12 -R o/r'"; failures=$((failures + 1)); }
expect "armed form through the launcher symlink is allowed" 0 "" "$armed" "$work/.claude/hooks/guard-collaborative-git.sh"
stub_check 1 'check-auto-merge: not armed (rules: cannot read repos/o/r/rules/branches/main: HTTP 403)'
expect "armed form with a failing check is blocked, with the reason" 2 "rules: cannot read repos/o/r/rules/branches/main: HTTP 403" "$armed"
expect "the same through the launcher symlink" 2 "HTTP 403" "$armed" "$work/.claude/hooks/guard-collaborative-git.sh"

stub_check 0 'check-auto-merge: ok'
for bad in \
  'gh pr merge 12 --auto --squash' \
  'gh pr merge 12 --auto --squash -R o/r --admin' \
  'gh pr merge 12 --auto --merge -R o/r' \
  'gh pr merge 12 --squash --auto -R o/r' \
  'gh pr merge 12 --auto -R o/r' \
  'gh pr merge --auto --squash -R o/r' \
  'gh pr merge 12 --auto --squash -R "o/r"' \
  "gh pr merge 12 --auto --squash -R 'o/r'" \
  'gh pr merge $(echo 12) --auto --squash -R o/r' \
  'gh pr merge 12 --auto --squash -R $(echo o/r)' \
  'gh pr merge 12 --auto --squash -R `echo o/r`' \
  'gh pr merge 12 --auto --squash -R o/r && echo done' \
  'gh pr merge 12 --auto --squash -R o/r; echo done' \
  'gh pr merge 12 --auto --squash -R o/r | cat' \
  'echo x && gh pr merge 12 --auto --squash -R o/r' \
  'gh  pr merge 12 --auto --squash -R o/r' \
  'gh pr merge 12 --auto --squash -R o/r --match-head-commit abc' \
  'gh pr merge 12 --auto --squash -R ../..' \
  'gh pr merge 12 --auto --squash -R ./r' \
  'gh pr merge 12 --merge' \
  'gh pr merge 12' \
  "gh api graphql -f query='mutation{enablePullRequestAutoMerge(input:{pullRequestId:\"X\",mergeMethod:SQUASH}){clientMutationId}}'" \
  "gh api graphql -f query='mutation{mergePullRequest(input:{pullRequestId:\"X\"}){clientMutationId}}'" \
  'gh api -X PUT repos/o/r/pulls/12/merge' \
  'gh api repos/o/r/pulls/12/merge --method PUT' \
  'gh api repos/o/r/pulls/12/merge' \
  '\gh pr merge 12 --auto --squash' \
  '\gh pr merge 12 --auto --squash -R o/r' \
  '/opt/homebrew/bin/gh pr merge 12 --auto --squash' \
  '/opt/homebrew/bin/gh pr merge 12 --auto --squash -R o/r' \
  '"gh" pr merge 12 --auto' \
  "'gh' pr merge 12 --auto --squash -R o/r" \
  '"/opt/homebrew/bin/gh" pr merge 12 --auto --squash -R o/r' \
  '\gh api -X PUT repos/o/r/pulls/12/merge' \
  'gh api -X PUT "repos/o/r/pulls/$n/merge"' \
  'gh api -X PUT repos/o/r/pulls/${n}/merge'; do
  expect "blocked even with a passing check: $bad" 2 "BLOCKED" "$bad"
done
[ ! -e "$work/args" ] \
  || { echo "FAIL: the check ran for a form that is not the plain armed form"; failures=$((failures + 1)); }
expect "gh pr merge without --auto is unchanged" 2 "permanently agent-prohibited" 'gh pr merge 12'

for allowed in \
  'gh pr merge 12 --disable-auto' \
  'gh pr merge 12 --disable-auto -R o/r'; do
  expect "--disable-auto is allowed: $allowed" 0 "" "$allowed"
done
expect "--disable-auto with a chained command is blocked" 2 "BLOCKED" 'gh pr merge 12 --disable-auto && gh pr merge 12 --auto'

# Ordinary reads and non-merge gh calls stay allowed (the merge rules must not
# make the guard unusable).
for allowed in \
  'gh api repos/o/r/pulls/12' \
  'gh api repos/o/r/pulls/12/comments' \
  'gh api repos/o/r/pulls/12/merge-readiness' \
  'gh api repos/o/r/pulls/12/comments; grep -r "pulls/12/merge" docs' \
  "gh api repos/o/r/pulls/12/comments | jq 'test(\"mergePullRequest\")'" \
  'gh pr view 12' \
  'gh pr view 12 -R o/r --json state'; do
  expect "ordinary read is allowed: $allowed" 0 "" "$allowed"
done

# gh takes flags before its subcommand and between its words, so no rule may
# depend on the words being adjacent.
for bad in \
  'gh -R o/r pr merge 12' \
  'gh -Ro/r pr merge 12' \
  'gh --repo o/r pr merge 12' \
  'gh --repo=o/r pr merge 12' \
  'gh -R "o/r" pr merge 12' \
  "gh --repo='o/r' pr merge 12" \
  'gh -R o/r -t title pr merge 12' \
  'gh pr -R o/r merge 12' \
  'gh -R o/r pr merge 12 --auto --squash' \
  'gh -R o/r pr merge 12 --disable-auto' \
  'gh -R o/r pr close 12' \
  'gh pr --repo o/r reopen 12' \
  'gh --auto=true pr ready 12' \
  'gh -R o/r repo edit --auto' \
  'gh -R o/r repo delete o/r --yes' \
  'gh repo --yes=true delete o/r' \
  'gh release delete v1' \
  'gh -R o/r release delete v1 --yes' \
  'gh release --repo=o/r delete v1' \
  'gh release delete-asset v1 app.zip' \
  'gh -R o/r release delete-asset v1 app.zip' \
  'gh -X DELETE api repos/o/r' \
  'gh --method=DELETE api repos/o/r' \
  'gh -XDELETE api repos/o/r' \
  'gh -q .x api -X DELETE repos/o/r' \
  'gh -X PUT api repos/o/r/pulls/12/merge' \
  "gh -f query='mutation{mergePullRequest(input:{})}' api graphql" \
  'gh -f "query=mutation{enablePullRequestAutoMerge(input:{})}" api graphql' \
  '\gh -R o/r pr merge 12' \
  '/opt/homebrew/bin/gh -R o/r pr close 12' \
  '"gh" -R o/r pr merge 12' \
  "'gh' pr --repo \"o/r\" merge 12" \
  '"gh" -R o/r pr ready 12 --auto'; do
  expect "blocked with flags in between: $bad" 2 "BLOCKED" "$bad"
done
for allowed in \
  'gh -R o/r pr view 12' \
  'gh pr -R o/r view 12' \
  'gh -R o/r pr create --title "merge the docs"' \
  'gh -R o/r issue list --search "pr merge"' \
  'gh -R o/r pr create --title "do not merge yet"' \
  'gh -R o/r issue list --search "pr merge queue"' \
  'gh -R o/r issue comment 3 --body "then gh pr merge 12"' \
  'gh -R o/r release view v1' \
  'gh release view delete' \
  'gh -R o/r repo view' \
  'gh -X GET api repos/o/r' \
  'gh -f "query={viewer{login}}" api graphql' \
  'gh -R o/r pr checks 12 && grep -r delete docs' \
  'git config --get core.hooksPath' \
  'git config core.hooksPath'; do
  expect "allowed with flags in between: $allowed" 0 "" "$allowed"
done
for bad in \
  'git config core.hooksPath /dev/null' \
  'git config --get core.hooksPath && git config core.hooksPath /tmp/x' \
  'git config --get core.hooksPath; gh pr merge 12' \
  $'git config --get core.hooksPath\ngh pr merge 12' \
  'git config --unset core.hooksPath'; do
  expect "a hooks path command that is not the plain read stays blocked: $bad" 2 "BLOCKED" "$bad"
done

# A value can be one word to the shell and several to the patterns, and a
# variable can hold flags.
for bad in \
  'gh -R $(gh repo view --json nameWithOwner -q .nameWithOwner) pr merge 12' \
  'gh -R `cat repo` pr merge 12' \
  'gh pr -R $(cat repo) merge 12' \
  'gh -R $(cat repo) pr close 12' \
  'gh -R $(cat repo) pr reopen 12' \
  'gh -R $(cat repo) repo delete o/r --yes' \
  'gh -R $(cat repo) release delete v1' \
  'gh -R $(cat repo) repo edit --auto' \
  'gh -H $(cat h) api -X DELETE repos/o/r' \
  'gh -H $(cat h) api repos/o/r/pulls/12/merge -X PUT' \
  'gh -t my\ title pr merge 12' \
  'gh -t "a \" b" pr merge 12' \
  'gh -R $(cat $(pwd)/repo) pr merge 12' \
  'gh -R $(cat $(echo $(pwd))) pr merge 12' \
  'x=$( gh -R $(cat repo) pr merge 12 )' \
  '"gh" -R $(cat repo) pr merge 12' \
  'gh $FLAGS pr merge 12' \
  'gh ${REPO:+-R $REPO} pr merge 12' \
  'gh "${args[@]}" pr merge 12' \
  'gh "$A$B" pr merge 12' \
  'gh "-R$R" pr merge 12' \
  'gh "--repo=$R" pr merge 12' \
  '"gh" "-R$R" pr merge 12' \
  '"$(brew --prefix)/bin/gh" pr merge 12' \
  $'gh api \\\n  -X PUT "repos/$R/pulls/$n/merge"' \
  $'gh api \\\n  --method PUT "repos/${R}/pulls/${n}/merge"' \
  'gh -H $(cat h) api "repos/$R/pulls/$n/merge" -X PUT' \
  'gh $FLAGS api "repos/$R/pulls/$n/merge" -X PUT' \
  'gh "-H$h" api "repos/$R/pulls/$n/merge" -X PUT' \
  $'gh api graphql \\\n  -f query="mutation{mergePullRequest(input:{pullRequestId:$id})}"' \
  'gh $F api graphql -f query="mutation{enablePullRequestAutoMerge(input:{pullRequestId:$id})}"' \
  'gh $1 pr merge 12' \
  'gh p\r merge 12' \
  $'gh -R o/r \\\npr merge 12' \
  $'gh pr \\\nmerge 12' \
  "gh --field 'query=mutation{mergePullRequest(input:{})}' api graphql" \
  "gh --raw-field 'query=mutation{mergePullRequest(input:{})}' api graphql" \
  "gh -F 'query=mutation{mergePullRequest(input:{})}' api graphql" \
  'gh -q .x -X DELETE api repos/o/r' \
  'gh -X DELETE -q .x api repos/o/r' \
  'gh -R o/r --auto pr ready 12' \
  'gh --auto -R o/r pr ready 12' \
  'gh --auto repo edit' \
  '"gh" -R o/r -t title pr merge 12' \
  '"gh" -t "a title" pr merge 12' \
  "\"gh\" -t 'a title' pr merge 12" \
  'git log; git config core.hooksPath'; do
  expect "blocked behind an expansion or flag: $bad" 2 "BLOCKED" "$bad"
done
# Smoke checks that the gh rules do not refuse more than they name.
for allowed in \
  'gh -R $(cat repo) pr view 12' \
  'gh $FLAGS pr list' \
  'gh -H $(cat h) api "repos/$R/pulls/12/comments"' \
  'gh pr view "$n" --json state' \
  $'gh -R o/r \\\npr view 12' \
  'gh release view deleted-notes' \
  'gh -X DELETE apis'; do
  expect "allowed with an expansion or a near word: $allowed" 0 "" "$allowed"
done

# An escape before a multi-byte character cuts it in the copy. In a UTF-8 locale
# that must neither end the hook with an error nor hide what comes after it.
utf8=$(locale -a | awk 'tolower($0) ~ /^(en_us|c)\.utf-?8$/ && !n++')
[ -n "$utf8" ] || { echo "FAIL: no UTF-8 locale to test with"; failures=$((failures + 1)); }
export LC_ALL=$utf8
for bad in \
  'gh -R $(cat repo) pr merge 12 --subject "\中"' \
  'gh pr comment 1 -b "\中"; gh $F repo delete o/r' \
  'gh -R $(cat repo) -t \中 pr merge 12' \
  'gh -t \中 pr merge 12' \
  '"gh" -t \中 pr merge 12' \
  'gh -t \中 api -X PUT repos/o/r/pulls/12/merge'; do
  expect "blocked in a UTF-8 locale: $bad" 2 "BLOCKED" "$bad"
done
for allowed in \
  'gh pr view 12 -q \中' \
  'gh pr comment 1 -b "路徑 C:\文件"' \
  'git commit -m "gh \中"'; do
  expect "allowed in a UTF-8 locale: $allowed" 0 "" "$allowed"
done
unset LC_ALL

# A tool that fails or is missing refuses the call; any other error status would
# let the command run.
hook=$work/.agents/hooks/guard-collaborative-git.sh
broken=$work/.agents/hooks/broken.sh
break_hook() { # <sed expression>
  sed "$1" "$hook" > "$broken"
  chmod +x "$broken"
  if cmp -s "$hook" "$broken"; then echo "FAIL: '$1' changes nothing"; failures=$((failures + 1)); fi
}
break_hook "s/^  awk /  false /"
expect "a failing awk blocks" 2 "cannot read the command" 'gh pr view $n' "$broken"
break_hook "s/^    | sed -E /    | false /"
expect "a failing sed in the copy blocks" 2 "cannot read the command" 'gh pr view $n' "$broken"
break_hook "s/^  | sed -e /  | false /"
expect "a failing sed on the command blocks" 2 "cannot read the command" 'gh pr view 12' "$broken"
for text in copy flags_copy; do
  break_hook "s/\"\$$text\" | sed -e /\"\$$text\" | false /"
  expect "a failing sed on the $text blocks" 2 "cannot read the command" 'gh pr view $n' "$broken"
done
for missing in sed awk; do
  mkdir "$work/no-$missing"
  for tool in cat jq grep sed awk; do
    [ "$tool" = "$missing" ] || ln -s "$(command -v "$tool")" "$work/no-$missing/$tool"
  done
  break_hook "s|^PATH=.*|PATH=$work/no-$missing|"
  expect "a missing $missing blocks" 2 "executable unavailable: $missing" 'git status' "$broken"
done

rm -f "$stub"
expect "a missing check script blocks the armed form" 2 "check-auto-merge is missing" "$armed"
mkdir -p "$work/nobin/.agents/hooks"
cp "$work/.agents/hooks/guard-collaborative-git.sh" "$work/nobin/.agents/hooks/"
expect "a missing bin directory blocks the armed form" 2 "check-auto-merge is missing" "$armed" \
  "$work/nobin/.agents/hooks/guard-collaborative-git.sh"

if [ "$failures" -ne 0 ]; then echo "FAILED: $failures case(s)"; exit 1; fi
echo "all auto-merge hook cases passed"
