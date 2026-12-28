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
  'gh -t \中 api -X PUT repos/o/r/pulls/12/merge' \
  'echo \中; git "reset" --hard' \
  'git "reset" --hard $'\''\中'\'; do
  expect "blocked in a UTF-8 locale: $bad" 2 "BLOCKED" "$bad"
done
for allowed in \
  'gh pr view 12 -q \中' \
  'gh pr comment 1 -b "路徑 C:\文件"' \
  'git commit -m "gh \中"'; do
  expect "allowed in a UTF-8 locale: $allowed" 0 "" "$allowed"
done
unset LC_ALL

# The rules also read a copy of the command in which each command stands on its
# own line at any depth and a quoted word is plain.
wrappers=('(%s)' '$(%s)' 'echo "$(%s)"' 'x=$(%s)' 'echo `%s`' 'cat <(%s)' '(cd a && %s)' '( (%s) )'
  '$(echo $(%s))' 'echo "$(echo `%s`)"' 'case $x in a) (%s);; esac' $'cat <<EOF\n$(%s)\nEOF'
  $'cat <<\'E\'\nit\'s\nE\n(%s)' $'# don\'t\n(%s)')
n=0
for refused in 'git push --force o x' 'git reset --hard' 'git clean' 'git branch -D x' 'git tag -d v1' \
  'git push o --delete x' 'git push o :x' 'git stash drop' 'git worktree remove x' 'git remote remove o' \
  'find . -delete' 'git commit --no-verify' 'git commit -n' 'git push --no-verify' 'rm -r' 'rm -rf x' \
  'gh repo delete o/r' 'gh release delete v1' 'gh api -X DELETE r' 'gh -X DELETE api r' \
  'gh api -iXDELETE r' 'gh pr merge 12' 'gh pr close 12' 'gh pr reopen 12' 'gh pr ready 12 --auto' \
  'gh --auto pr ready' 'gh api -X PUT repos/o/r/pulls/12/merge' 'gh -f q=mergePullRequest api graphql' \
  'git -c core.hooksPath=/x commit' 'git config core.hooksPath /x' 'GIT_CONFIG_KEY_0=core.hooksPath git x' \
  'gh $FLAGS pr merge 12'; do
  # Two wrappers a rule, moving along, so that each wrapper meets several rules.
  for k in 0 7; do
    # shellcheck disable=SC2059
    printf -v wrapped "${wrappers[(n + k) % ${#wrappers[@]}]}" "$refused"
    expect "blocked wrapped: $wrapped" 2 "BLOCKED" "$wrapped"
  done
  n=$((n + 1))
done
for bad in \
  'git "reset" --hard' 'git reset "--hard"' "git \$'reset' --hard" "g\"i\"t reset --h'ar'd" \
  $'git reset \\\n--hard' 'git reset --hard>log' 'git "push" --force' 'git push "--force"' 'git push "-f"' \
  'git "clean"' 'git branch "-D" x' 'git "tag" -d v1' 'git push o "--delete" x' 'git push o ":x"' \
  'git "stash" drop' 'git worktree "remove" x' 'git remote "remove" o' 'find . "-delete"' \
  'git commit "--no-verify"' 'git commit "-n"' 'git push "--no-verify"' 'rm "-r" x' '"rm" -rf x' \
  'gh pr "merge" 12' 'gh "pr" merge 12' '"gh" repo delete o/r' 'gh release "delete" v1' \
  'gh pr "close" 12' 'gh pr "reopen" 12' 'gh pr ready 12 "--auto"' 'gh api -X "DELETE" repos/o/r' \
  'gh "api" -X DELETE r' 'gh api -iXDELETE repos/o/r' \
  'gh "-Ro/r" pr merge 12' 'gh -t "it'"'"'s" pr merge 12 -b "don'"'"'t"' "gh -R \$(jq 'length(.)' f) pr merge 12" \
  'gh -F <(cat x) pr merge 12' 'gh api -q "a;b" repos/o/r/pulls/1/merge' $'gh -t "a\nb" pr merge 12' \
  'x=$(( $(git reset --hard) ))' 'a=($(git reset --hard))' 'echo $((1<<2)); (git reset --hard)' \
  $'cat <<E\nE\n(git reset --hard)' $'x=$(cat <<E\nE)\n(git reset --hard)' $'cat <<-E\n\tx\n\tE\n(git reset --hard)' \
  'cat <<<x; (git reset --hard)' 'echo $# ${#x} a#b; (git reset --hard)'; do
  expect "blocked behind quotes or nesting: $bad" 2 "BLOCKED" "$bad"
done
for allowed in \
  '(git status)' 'echo $(git status)' '(cd sub && git push origin x)' \
  'git commit -m "fix: refuse (git reset --hard) here"' "git commit -m 'fix: refuse (git reset --hard) here'" \
  'git commit -m "x; git reset --hard y"' 'grep -n "gh pr merge" file' 'echo "(gh pr merge 12)"' \
  'echo "x; gh pr merge 12 "' "awk '{print \$(NF)}' f" 'x=$((a - b)); git log' 'case $x in a) git status;; esac' \
  'a=(git status)' 'a=(git reset --hard)' 'f() { git status; }' 'ls # then git "clean" now' \
  $'cat <<EOF\ngit "clean" now\nEOF' $'gh pr create --title t --body "$(cat <<\'EOF\'\nIt refuses `git reset --hard`, (gh pr merge 12) and `git clean`; don\'t.\nEOF\n)"' \
  $'git commit -F - <<\'EOF\'\nfix: x\n\n(git reset --hard)\nEOF' 'gh pr view 12 --json "state"'; do
  expect "allowed as text or grouping: $allowed" 0 "" "$allowed"
done
# The copy reads bytes, so non-ASCII text and an unbalanced quote end in 0 or 2.
expect "non-ascii beside a quoted word" 2 "BLOCKED" 'echo "中 文" \中; git "reset" --hard'
for allowed in 'echo "git' 'echo git (' 'echo git ))' 'echo git `' 'echo git $(' 'cat <<git' 'echo git \'; do
  expect "unbalanced is judged: $allowed" 0 "" "$allowed"
done

# The copy shows quoted words plain, so a git rule takes its word only as the
# subcommand: these read history and change nothing.
for allowed in \
  'git show "$commit" -n 1' 'git log "$last_commit..HEAD" -n 20' 'git log --grep="commit" -n 5' \
  'git log --author="commit-bot" -n 10' 'git log "origin/feat/commit-guard" -n 1' \
  'git show "HEAD:.githooks/pre-push" -d' 'git commit -m "clean"' 'git log --grep "clean"' 'git grep "clean"' \
  'git add "clean"' 'git log "my-branch" -d' 'git log "old-tag" -d' 'git push origin "wip-f"'; do
  expect "allowed as an argument: $allowed" 0 "" "$allowed"
done
for bad in \
  'git "-C" . "reset" --hard' 'git -c "a=b c" "push" -f' 'git -C "$d" "reset" --hard' '(git $FLAGS reset --hard)' \
  'git -C "$(pwd)" push "-f"' 'git --git-dir "$d" "clean" -fd' '(git 2>/dev/null reset --hard)' \
  'git "-c" core.hooksPath=x commit' 'git "config" core.hooksPath x'; do
  expect "blocked as the subcommand: $bad" 2 "BLOCKED" "$bad"
done

# A name the gh api rules refuse counts inside quoted text too, on the line of
# the call and nowhere else.
for bad in \
  'gh api graphql -f title="a & b" -f query='\''mutation { mergePullRequest(input: {}) { x } }'\' \
  $'gh api graphql -f query=\'mutation($id: ID!) {\n  enablePullRequestAutoMerge(input: {pullRequestId: $id}) { x }\n}\'' \
  $'gh api graphql -f query="mutation {\n  mergePullRequest(input: {}) { x }\n}"' \
  'gh api -f note="a; b" "repos/o/r/pulls/1/merge?x=a b"'; do
  expect "blocked in quoted text: $bad" 2 "gh api is never allowed" "$bad"
done
for allowed in \
  'git commit -m "docs: a; mergePullRequest and enablePullRequestAutoMerge"' \
  'gh pr create --title t --body "a; mergePullRequest, repos/o/r/pulls/1/merge"' \
  'gh api repos/o/r -f body="a; see pulls/1/merged"'; do
  expect "allowed to name: $allowed" 0 "" "$allowed"
done

# Each of these keeps the walk's place, so what follows is still read.
reset='(git reset --hard)'
for bad in \
  $'x=`cat <<\'E\'\nit\'s\nE`; ' 'echo ${line%% #*}; ' 'echo ${x:-(}; ' 'echo "$(echo ${x%(*})"; ' \
  'echo "${v%%'\''"'\''*}"; ' 'echo "${v#'\''"'\''}"; ' 'echo "${v//'\''"'\''/}"; ' 'echo "${x:-"a b"}"; ' 'echo $${; ' 'echo $(date)#tag; ' \
  'echo `date`#tag; ' 'echo <(ls)#tag; ' 'echo $((1))#tag; ' 'echo $(( #x )); ' $'echo a \\\n# it\'s\n' $'echo $\'a\\\'b\'; ' \
  $'echo $(( (1)<<2 ))\n' $'((x<<=2))\n' $'x=$((1<<2))\n' $'cat <<<x\n' $'cat <<\\E\nit\'s\nE\n' \
  $'cat << E\nit\'s\nE\n' $'cat <<A <<B\nit\'s\nA\nit\'s\nB\n'; do
  expect "blocked after: $bad" 2 "BLOCKED" "$bad$reset"
done
for bad in \
  'git $"reset" --hard' 'x=`echo \`git reset --hard\``' $'gi\\\nt reset --hard' 'x=$(git "reset" --hard' \
  'git "reset" --hard $(x' 'echo "${x:-it'\''s}"; (git reset --hard)' $'cat <<-\'\'\nit\'s\n\t\n(git reset --hard)' \
  'export GIT_CONFIG_KEY_0=core."hooks"Path' '(gh -iXDELETE api r)' 'rm a; rm -r b' \
  'rm -f a && git rm -r --cached b' 'git commit -m "$(date)" -n'; do
  expect "blocked in the copy: $bad" 2 "BLOCKED" "$bad"
done
for allowed in \
  "(ls)#$reset" $'cat <<E\nE)\n(git reset --hard)\nE' 'rm -- -r' 'git commit -m "$(date)n"' \
  'rm -f "$(basename x)rc"' 'echo "${x:-"(git reset --hard)"}"' 'echo "${x:-it'\''s}"; git status' 'echo ${#x} # (git reset --hard)' \
  'grep "\rm" -r .' '"\git" commit -n'; do
  expect "allowed: $allowed" 0 "" "$allowed"
done

# A long heredoc delimiter is refused: reading one takes quadratic time.
printf -v long '%01000d' 0
expect "a delimiter of 1000 bytes is read" 0 "" $'echo git <<"'"$long"$'"\nx\n'"$long"
expect "a delimiter over 1000 bytes is refused" 2 "cannot split the command" $'echo git <<"'"${long}0"$'"\nx'

# Stripping a quote inside ${...} keeps the walk's place.
for strip in 'v="${v//\'\''/}"' 'v="${v//[\'\''\"]/}"' 'v="${v%\'\''}"' '"${v//$'\''\'\'''\''/ }"' \
  '"${a[0]#'\''"'\''}"' '"${a[$i]#'\''"'\''}"'; do
  for bad in "$reset" 'git "reset" --hard'; do
    expect "blocked after: $strip then $bad" 2 "BLOCKED" "$strip"$'\n'"$bad"
  done
done

# A global option that holds a blank does not hide the subcommand.
for option in '-C /a\ b' '"--git-dir=/a b/.git"' '"$A $B"'; do
  for bad in "(git $option reset --hard)" "git $option \"reset\" --hard"; do
    expect "blocked past a global option: $bad" 2 "BLOCKED" "$bad"
  done
  for allowed in "git $option status" "(git $option log -n 1)" "git $option show \"\$commit\" -n 1"; do
    expect "allowed past a global option: $allowed" 0 "" "$allowed"
  done
done
expect "a -c after clone is read" 2 "BLOCKED" 'git clone "-c" core.hooksPath=/x u'

# Nested "${x%" takes quadratic time, so the depth has a limit.
deep='' n=0
while [ "$n" -lt 50 ]; do deep+='${x%"'; n=$((n + 1)); done
expect "50 nested quotes are read" 0 "" "git x \"$deep"
expect "200 nested quotes are refused" 2 "cannot split the command" "git x \"$deep$deep$deep$deep"

# What Git can undo is asked of the person under Claude Code, known by the
# launcher's path and the payload, and refused everywhere else.
mkdir -p "$work/.codex/hooks"
ln -s ../../.agents/hooks/guard-collaborative-git.sh "$work/.codex/hooks/guard-collaborative-git.sh"
claude_hook=$work/.claude/hooks/guard-collaborative-git.sh
judged() { # <command> <hook> <permission mode>; sets out (stdout only) and code
  set +e
  out=$(jq -cn --arg c "$1" --arg m "$3" \
    '{hook_event_name:"PreToolUse", permission_mode:$m, tool_name:"Bash", tool_input:{command:$c}}' \
    | "$2" 2>/dev/null)
  code=$?
  set -e
}
asked() { # <command> <operation named in the reason>
  judged "$1" "$claude_hook" default
  if [ "$code" -ne 0 ] || ! printf '%s' "$out" | jq -es --arg op "$2" 'length == 1
    and .[0].hookSpecificOutput.hookEventName == "PreToolUse"
    and .[0].hookSpecificOutput.permissionDecision == "ask"
    and (.[0].hookSpecificOutput.permissionDecisionReason
      | contains($op) and contains("intent") and contains("checked"))' >/dev/null 2>&1; then
    echo "FAIL: not asked (exit $code): $1: $out"
    failures=$((failures + 1))
  else
    echo "ok: asked: $1"
  fi
}
refused() { # <command> [hook] [permission mode]
  judged "$1" "${2:-$claude_hook}" "${3:-default}"
  if [ "$code" -ne 2 ] || [ -n "$out" ]; then
    echo "FAIL: not refused (exit $code): $1 [${2:-claude} ${3:-default}]: $out"
    failures=$((failures + 1))
  else
    echo "ok: refused: $1 [${3:-default}]"
  fi
}
while IFS='|' read -r operation command; do
  asked "$command" "$operation"
  refused "$command" "$work/.codex/hooks/guard-collaborative-git.sh"
  refused "$command" "$work/.agents/hooks/guard-collaborative-git.sh"
done <<'CASES'
delete a local branch|git branch -d x
delete a local branch|git branch -D x
delete a local branch|git branch --delete x
delete a local tag|git tag -d v1
remove a worktree|git worktree remove w
remove tracked files|git rm a
remove tracked files|git rm --cached a
change a remote's URL|git remote set-url origin u
remove a remote|git remote remove origin
remove a remote|git remote rm origin
delete a local branch|git -C /tmp/r branch -d x
remove tracked files|git -C d rm a
remove tracked files|git rm "my file.txt"
remove tracked files|git rm 'my file.txt' b
delete a local branch|git status && git branch -d x
CASES
asked 'git branch -d x 2>&1 | tail -1' 'delete a local branch'
asked 'git tag -d v1 2>/dev/null; echo ok' 'delete a local tag'
asked 'git branch -d x &>/dev/null' 'delete a local branch'
asked 'git branch -d x >/dev/null 2>&1' 'delete a local branch'
asked 'git branch -d -- x' 'delete a local branch'
asked 'git tag -d -- v1' 'delete a local tag'
asked 'git worktree remove -- w' 'ignored files go too'
asked 'git remote remove origin' 'note it first'
asked 'git remote set-url --push origin u' 'note it first'
asked 'git branch -d -r -q o/x' 'delete a local branch'
asked 'git remote remove origin &>/dev/null' 'remove a remote'
asked 'git branch -D x 2>&-' 'delete a local branch'
asked 'cd /tmp/r && git worktree list; git worktree remove w && git branch -d x; echo "== done" $?' 'remove a worktree'
asked 'git rm "my file"; echo $?' 'remove tracked files'
asked 'git rm a; echo "git rm -f b"' 'remove tracked files'
asked 'git branch -d x; git log --oneline -3; git branch -a; git remote -v' 'delete a local branch'
asked 'git rm --dry-run --ignore-unmatch -q -n a' 'remove tracked files'
asked 'git --no-pager branch -d x' 'delete a local branch'
asked 'git remote -v rm origin' 'remove a remote'
asked 'git branch -d x; git status | cat' 'delete a local branch'
asked 'git remote -v remove origin' 'remove a remote'
asked 'git branch -d x; git remote -v remove y' 'delete a local branch, remove a remote'
for mode in acceptEdits auto; do
  judged 'git branch -d x' "$claude_hook" "$mode"
  if [ "$code" -eq 0 ] && [[ $out == *'"permissionDecision":"ask"'* ]]; then
    echo "ok: asked in $mode"
  else
    echo "FAIL: not asked in $mode (exit $code): $out"
    failures=$((failures + 1))
  fi
done
set +e
out=$(printf '%s' '{"hook_event_name":"Other","permission_mode":"default","tool_name":"Bash","tool_input":{"command":"git branch -d x"}}' \
  | "$claude_hook" 2>/dev/null)
code=$?
set -e
if [ "$code" -eq 2 ] && [ -z "$out" ]; then
  echo "ok: refused for another hook event"
else
  echo "FAIL: another hook event is not refused (exit $code): $out"
  failures=$((failures + 1))
fi

# A redirection with `&` hides nothing, and an ask covers only a line on which
# every command is one the guard knows.
for command in \
  'git &>/dev/null worktree remove --force w' 'git &>log branch -D x' 'git &>log tag -d v1' \
  'git >&log branch -D x' 'git &>>log branch -D x' 'git &>/dev/null branch -d x' \
  'git &>/dev/null remote remove origin' 'git 2>&- branch -D x' 'git worktree > log remove w; git branch -d x' \
  'git branch -d x; rm >&log -rf y' 'git branch -d x; gh >|log pr merge 1' 'git branch -d x; gh api -X &>/dev/null DELETE r' \
  'git branch -d x; "$v" reset --hard' 'git branch -d x; A=1 $v push -f' $'git branch -d x\ncat <<EOF\nhello\nEOF' \
  $'git branch -d x\nbash <<\'EOF\'\ngit worktree remove --force w\nEOF' \
  $'git branch -d x\nssh h <<EOF\ngit worktree remove --force w\nEOF' \
  $'git branch -d x\ncat <<EOF\ngit worktree remove --force w\nEOF' \
  'git branch -d x; bash -c "git worktree remove --force w"' \
  $'git branch -d x; sh -c "\ngit worktree remove --force w\n"' \
  'git branch -d x; eval "git worktree remove --force w"' \
  'git branch -d x; ssh h "git worktree remove --force w"' \
  'git branch -d x; python3 -c "import os; os.system(\"git worktree remove --force w\")"' \
  'git branch -d x; echo cm0= | base64 -d | sh' 'git branch -d x; . ./f' 'git branch -d x; g=git; $g push -f' \
  'git branch -d x <<< y' 'git branch -d x$y' \
  'git branch -d x; { . ./f; }' \
  'git branch -d x; python3 -c "f(\"gh repo delete o/r\")"' 'git branch -d x # gh pr merge 1' \
  $'git branch -d x; printf \'x:\n\t@git worktree remove --force w\n\' | make -f -' \
  "git branch -d x; git -c alias.z='!git push -f' z" "git branch -d x; git -c alias.z='push --force' z" \
  "git branch -d x; python3 -c 'import os;os.system(\"\\tgit push -f\")'" \
  'git branch -d x; git rebase -x"git push -f" main' 'git branch -d x; env $v push -f' \
  'git branch -d x; time $v push -f' 'git branch -d x; gi${z}t push -f' 'git branch -d x; ./$v push' \
  'git branch -d x; ./run' 'git branch -d x; make' 'git branch -d x; git z' 'git branch -d x; git restore .' \
  'git branch -d x; git push --mirror' 'git branch -d x; git branch -df y' 'git branch -d x; git branch -f y z' \
  'git branch -d x; git log --output=f' 'git branch -d x; git tag -f v1' 'git branch -d x; git fetch o +a:b' \
  '(git branch -d x)' 'git "rm" a' 'git add . && git branch -d x' 'gh pr view 1 && git branch -d x' \
  'git branch -d x; echo "$(git push -f)"' 'git branch -d x; echo a >f' 'git branch -d x; cat <f' \
  $'git branch -d x \\\n-D y' "git branch -d x; echo 'a; git push -f'" 'f() { ./run; }; git branch -d x' \
  'git worktree remove w && git tag v2' 'git branch -d x; git branch y main' \
  'git branch -d x; git branch 12>/dev/null' 'git branch -d x 12>/dev/null' \
  'echo git rm a' 'git branch -d x; git branch -m' \
  'git branch -d x; A=1 git status' 'git rm "-f" a' 'git rm "!x" a' $'git branch\r-d x'; do
  refused "$command"
  refused "$command" "$work/.codex/hooks/guard-collaborative-git.sh"
done
for mode in bypassPermissions plan dontAsk unknown; do
  refused 'git branch -d x' "$claude_hook" "$mode"
done
for command in \
  'git worktree remove -f w' 'git worktree remove --force w' 'git worktree remove w --forc' \
  'git rm -f a' 'git rm a --force' 'git rm -rf a' 'git rm -r a' 'git rm -qf a' \
  'git push origin --delete x' 'git push origin :x' 'git branch -d x && git reset --hard' \
  'git reset --hard && git tag -d v1' 'git branch -d x; rm -r y' 'git rm a; git rm -f b' \
  'git branch -d x && git worktree remove -f w' 'git worktree remove "$F" w' 'git worktree remove $F w' \
  'git branch -d $(cat f)' 'git branch -d `cat f`' "git rm \$'\\x2df' a" 'git rm {-f,a}' 'git rm *.c' \
  'git rm "a ${x[@]}"' 'git rm \-f a' 'git rm "-f" a' 'git branch -d x > out' 'xargs git branch -d' \
  'GIT_DIR=y git branch -d x' 'git -c a=b branch -d x' 'git -C "$d" branch -d x' \
  'git status # git branch -d x' 'git branch -d x && git -c core.hooksPath=/x commit'; do
  refused "$command"
done
passed() { # <command>
  judged "$1" "$claude_hook" default
  if [ "$code" -ne 0 ] || [ -n "$out" ]; then
    echo "FAIL: not passed (exit $code): $1: $out"
    failures=$((failures + 1))
  else
    echo "ok: passed: $1"
  fi
}
for command in \
  'git log --grep clean' 'git log --grep=clean' 'git log -- clean' 'git -C d log --oneline --grep clean' \
  'git config --show-origin --get-all core.hooksPath' 'git config --local --show-scope core.hooksPath' \
  'git config --global --get core.hooksPath' 'git config --system --get-all core.hooksPath' \
  'git commit -m "git rm a"' 'git log --grep="git branch -d x"'; do
  passed "$command"
done
for command in \
  'git config --get core.hooksPath /x' 'git config --get --unset core.hooksPath' \
  'git config --show-origin core.hooksPath x' 'git -c core.hooksPath=/x log' 'git clean' \
  'git -C d clean -fd' 'git log --grep clean; git clean -f' 'git log -- clean && git clean' \
  'git -C log clean' 'git clean -e log -- clean'; do
  refused "$command"
done
# These change repository settings, which are a person's to change.
for command in \
  'gh repo edit o/r --visibility public' 'gh repo edit --visibility public o/r' 'gh repo edit' \
  'gh -R o/r repo edit --visibility private' 'gh repo -R o/r edit -d x' 'gh repo edit -R o/r --enable-wiki=false' \
  'gh --repo=o/r repo edit --default-branch x' 'gh repo --repo o/r edit --add-topic x' \
  '/opt/homebrew/bin/gh repo edit o/r' '\gh repo edit o/r' '"gh" repo edit o/r' 'gh "repo" "edit" o/r' \
  'gh repo ed\it o/r' 'gh $F repo edit o/r' 'gh repo >log edit o/r' 'gh repo 2>/dev/null edit o/r' \
  '(gh repo edit o/r)' 'x=$(gh repo edit o/r)' 'cd a && gh repo edit o/r' 'echo y | gh repo edit o/r' \
  "bash -c 'gh repo edit o/r'" "sh -ec 'cd x && gh repo edit o/r'" $'bash <<EOF\ngh repo edit o/r\nEOF' \
  'ls | xargs gh repo edit' "git submodule foreach 'gh repo edit o/r'" "git config alias.x '!gh repo edit o/r'" \
  'git branch -d x; gh repo edit o/r' 'gh repo archive o/r --yes' 'gh repo unarchive o/r' 'gh repo rename x' \
  'gh -R o/r repo rename x --yes' "bash -c 'gh repo archive o/r'"; do
  refused "$command"
  refused "$command" "$work/.codex/hooks/guard-collaborative-git.sh"
  expect "says who changes settings: $command" 2 "a person changes repository settings" "$command"
done
expect "says how to write it as text" 2 "--body-file or -F" 'echo gh repo edit'
for command in \
  'gh repo view o/r' 'gh repo view -R o/r --json visibility' 'gh repo list o --limit 5' 'gh repo clone o/r' \
  'gh repo clone o/edit' 'gh repo view o/r --json edit' 'gh repo list --archived' 'grep -rn "gh repo edit" docs' \
  'git commit -m "fix: refuse gh repo edit"' 'gh issue create --title "refuse gh repo edit" --body x'; do
  passed "$command"
done

# Plain text after a git subcommand that only reads may say `clean`.
for command in \
  'git diff --check: clean' 'git status: clean' 'git log --oneline clean' "echo 'git diff --check: clean'" \
  'git diff --check: passed' '`git diff --check`: clean' '- `git status`: clean' '* `git diff`, clean' \
  '- git diff: clean' 'git diff: clean; git status: clean' 'git diff: clean;git status: clean;git log: clean' \
  'git -C d status: clean' 'git --no-pager -C ../d diff --stat clean' 'git show clean' 'ls && git status clean' \
  $'cat >body <<EOF\n- `git diff --check`: clean\nEOF' \
  $'gh pr create --title t --body "$(cat <<\'EOF\'\n- `git diff --check`: clean\nEOF\n)"'; do
  passed "$command"
done
# Everything else that names `clean` after git is refused.
for command in \
  'git clean -fd' 'git -C d clean -f' 'git -c a=b clean' 'git --git-dir=x clean' 'git add clean' \
  'git help clean' 'git branch -D clean' 'git checkout clean' 'git stash push -- clean' 'git diff>x clean' \
  '(git diff) clean' 'git diff $x clean' 'git log `x` clean' 'git log "x" clean' "git status 'x' clean" \
  'git log \x clean' 'git -C $d log clean' 'git -C "d" log clean' 'git -c a=b log clean' $'git log\tclean' \
  $'git log clean \\\n -n1' 'git diff x`: clean' 'git status git clean' \
  'git difftool clean' 'git status; git clean' 'git diff: clean; git clean -f' 'git diff $(git clean -f)' \
 'git diff clean `git clean`' '`git diff clean `git clean``true`' 'git log clean $(x)' \
  $'bash <<\'EOF\'\ngit diff clean `git clean`\nEOF' $'bash <<\'EOF\'\ngit status: clean $(git clean)\nEOF' \
  'git x git log clean' 'git x \; git log clean' 'git x >| git log clean' $'git x \\\ngit log clean' \
  'git submodule foreach $GIT clean -fd' 'git submodule foreach "$GIT" clean -fd' \
  'git submodule foreach $(which git) clean -fd' 'git submodule foreach git\ clean -fd' \
  'git bisect run $GIT clean -fd' 'git bisect run "$GIT" clean -fd' 'git rebase -x "$G" clean' \
  'git rebase --exec git\ clean main' \
  "git config alias.g '!git' && git g clean -fd" "git config --global Alias.g '!git'; git g clean" \
  'git config al"ias".g "!git"; git g clean -fd' \
  "GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=alias.g GIT_CONFIG_VALUE_0='!git' git g clean -fd" \
  'git -c Alias.g="!git" g clean -fd' 'git --config-env=Alias.g=V g clean -fd' \
  'git -C "${@}" log clean' 'git -C d/"$@" log clean' 'git -c a="$@" log clean' 'git --git-dir="$@" log clean' \
  $'git -C a\rlog clean -fd' $'git -C a\x0blog clean -fd' $'git -C a\x0clog clean -fd' \
  $'bash <<\'EOF\'\ngit -C "$(dirname "my old dir/x")" clean -fd\nEOF' \
  $'bash <<\'EOF\'\ngit -C "$(cd "a b" && pwd)" clean -fd\nEOF' \
  'git() { command git -C "$@"; }; git log clean -fd' 'function git { x; }; git log clean' \
  $'alias git=\'git -C\'\ngit log clean -fd' 'export GIT_PAGER=x; git log clean' 'eval x; git log clean' \
  $'sed s/log/-p/ <<\'EOF\' | bash\ngit log clean -fd\nEOF' $'sed s/log/-p/ <<\'EOF\' | /bin/sh -s\ngit log clean -fd\nEOF' \
  $'while read a b c; do $a $c -fd; done <<\'EOF\'\ngit log clean\nEOF'; do
  refused "$command"
  refused "$command" "$work/.codex/hooks/guard-collaborative-git.sh"
done
expect "names the matched words" 2 "the guard reads 'git -C d clean' as git clean" 'cd x && git -C d clean -fd'
expect "says how to write it as text" 2 "--body-file or -F" 'git help clean'

# A mirror push deletes every remote ref the clone does not have.
for command in \
  'git push --mirror' 'git push --mirror origin' 'git push origin --mirror' 'git -C /r push --mirror o' \
  'git "push" "--mirror" o' '(git push --mirror o)' 'x=$(git push o --mirror)' 'git push --mirror>log' \
  $'bash <<EOF\ngit push --mirror o\nEOF' \
  'git -c remote.origin.mirror=true push' 'git -c remote.origin.mirror push origin' \
  'git -c "remote.origin.mirror=true" push' 'git -C d -c Remote.a.b.Mirror=1 -c a.b=c push' \
  'git -c remote.origin.mirror=true -C d push' 'git -c remote.o.mirror=yes push' 'git -c remote.o.mirror=on push'; do
  refused "$command"
done
for command in \
  'git -c remote.origin.mirror=false push' 'git -c remote.origin.mirror=true fetch' \
  'git clone --mirror https://h/o/r.git' 'git clone --mirror https://h/o/push.git' \
  'git remote add --mirror=push backup u' 'git push origin feat/mirror' 'git push origin feat--mirror' \
  'git push --no-prune origin x' 'git fetch --prune' 'git push --progress origin x' \
  'git push --no-mirror origin x' 'git push origin x; ls --mirror' 'git commit -m "fix: refuse git push --mirror"' \
  'git log --grep="push --mirror"'; do
  passed "$command"
done

# What overwrites files in the working tree is refused; what moves the index or
# the branch is not.
for command in \
  'git restore a' 'git restore .' 'git restore -- a' 'git restore --source=HEAD~1 a' 'git restore -s HEAD a' \
  'git restore --staged --worktree a' 'git restore --worktree --staged a' 'git restore -SW a' 'git restore -WS a' \
  'git restore -W a' 'git restore -S -W a' 'git -C d restore a' '(cd d && git restore a)' 'git "restore" "a b"' \
  'git restore a 2>/dev/null' 'git restore --staged a && git restore a' 'git restore "$f"' \
  'git checkout -- a' 'git checkout -- .' 'git checkout .' 'git checkout ./a' 'git checkout ../a b' \
  'git checkout HEAD -- a' 'git checkout main -- a b' 'git checkout HEAD .' 'git checkout -q -- a' \
  'git checkout -- "a b"' 'git -C d checkout -- a' 'git checkout -- a 2>&1 | tail' 'git checkout "--" a' \
  'git diff --name-only | xargs git checkout --' 'git diff --name-only -z | xargs -0 git checkout --' \
  'git ls-files -m | xargs git checkout HEAD --' 'git ls-files -m | xargs -n 1 git -C d checkout -q -- 2>/dev/null; ls' \
  'git ls-files -m | xargs git restore' 'git restore -sWIP a' 'git restore -qW --staged a'; do
  refused "$command"
  refused "$command" "$work/.codex/hooks/guard-collaborative-git.sh"
done
for command in \
  'git restore --staged a' 'git restore --staged .' 'git restore -S a b' 'git restore --staged -- a' \
  'git restore --staged "$f" "a b"' 'git restore --staged --source=HEAD~1 a' 'git restore --staged a 2>/dev/null' \
  'git restore -q --staged a; git status' 'git restore a --staged' 'git restore --staged a && git checkout main' \
  'git restore --ours a' 'git restore --theirs -- a' 'grep -rn "git restore" docs' 'git log --grep=restore' \
  'git switch restore' 'git commit -m "git checkout -- x"' \
  'git checkout main' 'git checkout -' 'git checkout -b feat/x' 'git checkout -b feat/x origin/main' \
  'git checkout --detach' 'git checkout -q main 2>&1 | tail -1' 'git checkout main > ./log' \
  'git checkout main 2> .log' 'git checkout main --' 'git checkout main -- 2>&1' 'git checkout main; ls .' \
  'git checkout main && cat ./x' 'git checkout v1.2.3' 'git checkout --track origin/x' 'git checkout "$branch"' \
  'git checkout $(git merge-base a b)' 'git checkout --ours -- a' 'git checkout --theirs -- a b' \
  'git log --oneline -- checkout .' 'git branch --list "f*" | xargs git log --' 'ls | xargs echo; git checkout main --' \
  'git diff --name-only --diff-filter=U | xargs git checkout --theirs --' 'ls | xargs git restore --staged' \
  'git restore --staged "$(git rev-parse --show-toplevel)/src/MainWindow.swift"' \
  'git restore --staged `pwd`/Widget.tsx' 'git restore -qS a' 'git restore -Sq a' 'git restore --staged -sWIP a' \
  'git restore --stage a' 'git restore -h' 'git restore --help'; do
  passed "$command"
done

# A branch is deleted wherever its flag stands. With force it is no plain form.
for command in 'git branch -r -d x' 'git branch -q -D x' 'git branch -rd o/x' 'git branch --quiet --delete x'; do
  asked "$command" 'delete a local branch'
  refused "$command" "$work/.codex/hooks/guard-collaborative-git.sh"
done
for command in \
  'git branch -df x' 'git branch -fd x' 'git branch -f -d x' 'git branch --force -d x' 'git branch -v -d x' \
  'git branch x -d'; do
  refused "$command"
done
for command in \
  'git branch -a' 'git branch -vv' 'git branch -r --sort -committerdate' 'git branch --sort=-committerdate' \
  'git branch -f x main' 'git branch --list "feat-d"' 'git branch -m old-d new' 'git branch -u origin/d' \
  'git branch --contains HEAD'; do
  passed "$command"
done

# A redirection between the words hides nothing.
for command in \
  'rm >&log -rf x' 'rm &>log -r x' 'git reset >log --hard' 'git reset 2>/dev/null --hard' 'git push >|log -f' \
  'git push >&log -f' 'git push &>>log --force o' 'git stash >log drop' 'gh >|log pr merge 1' \
  'gh -R o/r 2>/dev/null pr merge 12' 'gh pr >&log merge 1' 'gh api >|log repos/o/r/pulls/1/merge -X PUT' \
  'git worktree >&log remove --force w' 'git reset <<<x --hard'; do
  refused "$command"
done
for command in \
  'rm -f x >log 2>&1' 'rm -f x 2>/dev/null; ls -r' 'rm x >log; grep -r y .' 'git push origin x > log 2>&1; tail -f log' \
  'git push origin x 2>&1 | grep -f pats' 'gh pr view 1 >| log' 'git log >& log' '[[ a > b ]] && git status' \
  'echo "a > b" && git status' 'git commit -m "a > b -n"' 'git diff > x-n' 'git reset --soft HEAD~1 >log'; do
  passed "$command"
done

# A quoted word is one word at any length.
printf -v long '%0250d' 0
passed "git add \"x;git-clean;$long\""

# Text that git runs as a command is read like one, but a message quoted inside
# it is a message.
for command in \
  "git -c alias.x='!git push -f' x" 'git -c alias.x="!git push -f" x' "git -c 'alias.x=!git push -f' x" \
  "git -c alias.x='push --force' x" 'git -c "alias.x=reset --hard" x' "git -c alias.x='!rm -rf y' x" \
  "git -c alias.x='!make; git push -f' x" \
  "git rebase -x 'git push -f' main" 'git rebase -x"git push -f" main' \
  'git rebase -i --exec "make && git reset --hard" main' "git rebase --exec='git clean -fd' main" \
  "git -C d rebase main -x 'rm -rf build'" "git rebase -x 'gh pr merge 1' main" \
  "git submodule foreach 'git reset --hard'" "git submodule foreach --recursive 'git clean -fd'" \
  'git submodule foreach "git checkout -- ."' "git submodule --quiet foreach 'cd a && git push -f'" \
  'git submodule foreach git restore .' "git submodule foreach 'git branch -D x'" \
  $'git submodule foreach \'\ngit restore a\n\'' "git rebase -ix 'git push -f' main" \
  "git submodule foreach 'git commit -m \"a b\" --no-verify'" "git submodule foreach 'git \"push\" \"-f\"'" \
  "git submodule foreach \"echo don't; git push -f\"" "git submodule foreach 'echo \\\" ; git push -f; echo \\\"'"; do
  refused "$command"
done
for command in \
  "git -c alias.x='!git push origin x' x" "git -c alias.x='log --oneline' x" "git rebase -x 'npm test' main" \
  "git rebase -x 'npm test && git status' main" 'git rebase --onto main feat' "git submodule foreach 'git status'" \
  "git submodule foreach 'git checkout main && git pull'" 'git submodule update --init --recursive' \
  "git commit -m \"rebase -x 'git push -f'\"" "git commit -m \"docs: alias.x='reset --hard' and foreach\"" \
  'git -c user.name="git push -f" log; echo rebase' 'git log --grep "submodule foreach git push -f"' \
  "git submodule foreach 'git commit -m \"say -n flag\" || true'" \
  "git rebase --exec 'echo \"git reset --hard is refused\"' main" "git -c alias.x='!echo \"do not git push -f\"' x" \
  "git submodule foreach \"git commit -m 'say -n flag'\"" "git submodule foreach \"git commit -m \\\"say -n flag\\\"\"" \
  "git submodule foreach 'git add \"x;git-clean\"'" 'echo rebase -x "git push -f"' 'git rebase main; note -x "git push -f"' \
  'git rebase main; echo "git push -f"' "git rebase -x 'make' main; git commit -m \"git reset --hard\""; do
  passed "$command"
done

# A dashed program is git, and so is a variable before a word that is hardly any
# other program's. Both count only where a command starts.
for command in \
  'git-worktree remove --force w' 'git-push -f' 'git-push --mirror o' '/usr/lib/git-core/git-push --force' \
  'cd a && git-reset --hard' 'git-clean -fd' 'git-restore a' 'git-checkout -- a' 'A=1 git-push -f' \
  'env $v push -f' '$v push -f' '"$GIT" reset --hard' '${GIT:-git} push --force' 'A=1 $v push -f' 'time $v push -f' \
  $'"$v" push \\\n -f' 'command $v stash drop' '$g -C d push -f' '$g push --mirror' '$g worktree remove --force w' '$g branch -D x' \
  '$g worktree remove w' 'exec git-push -f' 'nohup $v push -f' 'sudo git-push -f' 'if git-push -f; then ls; fi' \
  'if a; then git-push -f; fi' 'if a; then b; elif $v push -f; then c; fi' 'if a; then b; else $v push -f; fi' \
  'while $v push -f; do ls; done' 'until git-push -f; do ls; done' 'for f in a; do git-push -f; done' \
  'git-tag -d v1' 'git-remote remove o' 'git-rm -f a' 'git-config core.hooksPath x'; do
  refused "$command"
done
for command in \
  'git-lfs push origin x' 'git-worktree list' 'git-lfs prune' 'cat git-push -f' 'ls skills/git-commit -n' \
  'bash tests/git-push -d' 'git-cliff --tag v1' '$v push origin x' '$MAKE clean' '$ADB push a b' '$DOCKER rm -f x' \
  'env $v status' 'echo $v push -f' '$KUBECTL config view' './deploy.sh $v push -f' '$RESTIC restore x' \
  'for f in a; do $f push x; done'; do
  passed "$command"
done
# Other ordinary spellings of what the boundary keeps from an agent. Each is
# refused on every path.
codex_hook=$work/.codex/hooks/guard-collaborative-git.sh
everywhere() { # <command>
  refused "$1"
  refused "$1" "$codex_hook"
}
for command in \
  'git push -uf origin x' 'git push -fu origin x' 'git push -qd origin x' 'git push origin x -ud' \
  'git push origin +main' 'git push origin +HEAD:main' 'git push origin "+refs/heads/x:refs/heads/x"' \
  'git push --prune origin' 'git push origin --prun "refs/heads/*"' \
  'git push --mirr origin' 'git push --m origin' 'git push --fo origin x' 'git push origin x --forc' \
  'git push --force-w origin x' 'git push --force-with=origin/x origin x' \
  'git reset --merge' 'git reset --keep HEAD~1' 'git reset HEAD~1 --keep' 'git -C d reset -q --merge ORIG_HEAD' \
  'git checkout -f' 'git checkout -f main' 'git checkout main --force' 'git checkout -qf main' \
  'git checkout -fb x' 'git switch -f main' 'git switch main -f' 'git switch --force main' 'git switch -fc x' \
  'git switch --discard-changes main' 'git switch main --discard-changes' \
  'git update-ref -d refs/heads/x' 'git update-ref --no-deref -d HEAD' 'git reflog expire --expire=now --all' \
  'git gc --prune=now' 'git gc --aggressive --prune="now"' 'git gc --prune=all' \
  'git filter-branch --tree-filter x HEAD' 'git -C d filter-branch HEAD' \
  "bash -c 'git push -f'" 'sh -c "git reset --hard"' "zsh -c 'git clean -fd'" "bash -lc 'cd x && git push --force'" \
  "sh -ec 'git stash drop'" "bash -o pipefail -c 'git push -f'" "bash -euo pipefail -c 'git push -f'" \
  "/bin/bash -c 'git branch -D x'" "env A=1 bash -c 'git push -f'" "timeout 60 bash -c 'git push -f'" \
  "xargs -I{} sh -c 'git push o :{}'" "bash -c 'rm -rf x'" "bash -c '(cd x && git push -f)'" \
  "bash -c 'gh pr merge 12'" 'bash -c "gh api -X PUT repos/o/r/pulls/12/merge"' "sh -c 'gh repo delete o/r --yes'" \
  "bash -c 'git restore a'" 'bash -c "git commit --no-verify -m x"' "bash -c 'git checkout -f main'" \
  "bash -c 'git-push -f'" "echo x && bash -c 'git push -f'" \
  "git config alias.x 'push -f'" "git config --global alias.x '!git push -f'" 'git config alias.x "reset --hard"' \
  "git config set alias.x 'clean -fd'" "git -C d config alias.x '!f() { git branch -D x; }; f'" \
  'git tag $(cat v) -d' 'git tag "$(cat v)" -d' 'git tag `cat v` --delete' 'git tag -d $(cat v)' \
  'sudo -u x git-push -f' 'env -u X git-push -f' 'timeout 60 git-push -f' 'xargs git-push -f' \
  'sudo -E -u x git-reset --hard' 'sudo timeout 60 git-push -f' 'timeout -s KILL 60 git-push --mirror o' \
  'env -i A=1 git-clean -fd' 'xargs -n 1 git-branch -D' 'xargs -I{} git-push o :{}' \
  'timeout -k 5 1m /usr/lib/git-core/git-push -f' 'xargs git-checkout --' 'sudo -u x git-switch -f main' \
  'timeout 60 git-gc --prune=now' 'git-update-ref -d refs/heads/x' 'env -u X git-reflog expire --all' \
  'git-filter-branch HEAD' '$g reset --keep HEAD~1' '$g reset --merge' '$g push origin +x' '$g push --m o'; do
  everywhere "$command"
done
# The neighbours of those, and text that only names them, stay free.
for command in \
  'git push -u origin x' 'git push --follow-tags' 'git push -o ci.skip origin x' 'git push -of origin x' \
  'git push -q -v --porcelain --progress origin x' 'git push -4 -nv origin x' 'git push --force-if-includes origin x' \
  'git push origin feat/a+b' 'git push origin x && date +%s' 'git push origin "v1-$(date +%s)"' \
  'git stash push -m wip' 'git reset --soft HEAD~1' 'git reset HEAD~1' 'git log --merges' 'git rebase --keep-empty main' \
  'git checkout main' 'git checkout -b fix-f' 'git checkout -bfix-f' 'git checkout -q -B fix-f origin/x' \
  'git checkout --ours a' 'git switch -c x' 'git switch -cfix' 'git switch -C wip-f' 'git switch --force-create x' \
  'git switch --detach v1' 'git gc' 'git gc --auto' 'git gc --prune=2.weeks.ago' 'git reflog' 'git reflog show expire' \
  'git update-ref refs/heads/x HEAD' 'git help filter-branch' 'git log --grep filter-branch' \
  "git config alias.x 'log --oneline'" "git config alias.x '!git commit -m \"never push -f\"'" 'git config --get alias.x' \
  "bash -c 'git status'" "bash -c 'git push -u origin x'" "sh -c \"git commit -m 'refuse git push -f'\"" \
  'bash -c "git commit -m \"docs: git reset --hard\""' "bash -c 'grep -rn \"git reset --keep\" docs'" \
  "bash script.sh -c 'git push -f'" "./run.sh -c 'git push -f'" \
  'git commit -m "fix: refuse git push -uf and +main"' \
  "git commit -m \"fix: refuse git checkout -f and bash -c 'git push -f'\"" \
  'git commit -m "docs: git update-ref -d, git reflog expire, git gc --prune=now"' \
  "gh pr create --title 'refuse git push -uf' --body \"bash -c 'git push -f' and git config alias.x 'push -f'\"" \
  'gh issue comment 3 --body "sudo -u x git-push -f"' 'grep -rn "push -f\|reset --keep\|checkout -f" docs' \
  "grep -n 'git update-ref -d' f" "grep -rn \"bash -c 'git push -f'\" tests" 'git log --grep="reflog expire"' \
  'git tag -a v1 -m x' 'git tag v1 $(git rev-parse HEAD)' 'git tag -l "$(cat p)"' \
  'sudo -u x git-status' 'timeout 60 git-push origin x' 'xargs git-log --oneline' 'env -u X git-lfs push origin x' \
  'sudo -u x ls git-push.log' 'xargs grep -l git-push' 'echo sudo -u x git-push -f' 'cat git-push -f'; do
  passed "$command"
done
# A text that runs as a command is judged like one typed by itself: what a
# substitution or a group holds, and what follows it.
printf -v filler '%0600d' 0
for command in \
  "git submodule foreach bash -c 'git push origin \$(cat b) -f'" \
  "git submodule foreach sh -c 'git push origin \$(git branch --show-current) --force'" \
  $'bash -c \'cd x\ngit push origin $(git branch | head -1) -f\'' \
  "git submodule foreach sh -c 'git reset \$(cat b) --hard'" \
  "git submodule foreach bash -c 'git commit \$(cat o) --no-verify -m x'" \
  "git submodule foreach bash -c 'rm \$(cat o) -rf'" \
  "git submodule foreach bash -c 'git branch \$(cat o) -D'" \
  "git submodule foreach -q bash -ec 'echo x | xargs git -C \$(pwd) stash drop'" \
  "git submodule foreach --recursive bash -c '{ git -C \$(pwd) worktree remove x; }'" \
  "bash -c 'git push origin \$(git branch --show-current) --force'" \
  "bash -c 'git reset \$(git merge-base HEAD main) --hard'" \
  "bash -c 'git -C \$(git rev-parse --show-toplevel) reset --hard'" \
  'bash -c "git -C \$(git rev-parse --show-toplevel) reset --hard"' \
  'bash -c "git -C $(pwd) reset --hard"' "bash -c 'git -C \`pwd\` reset --hard'" \
  "bash -c 'git branch \$(git branch --merged) -D'" "bash -c 'rm -v \$(cat list) -rf'" \
  "bash -c 'gh -R \$(cat repo) pr merge 12'" "bash -c 'git reset \$((1)) --hard'" \
  "bash -c 'git -C \$(cat \$(echo \$(pwd))) push -f'" "bash -c 'git push origin \$(echo $filler) --force'" \
  "bash -c 'git push origin \$(echo \$(echo $filler) x) -f'" "bash -c 'echo \$(git push -f)'" \
  "bash -c 'x=\$(git -C \$(pwd) reset --hard)'" "bash -c \"echo '\"; bash -c 'git -C \$(pwd) push -f'" \
  "sh -ce 'git push -f'" "bash -ce 'git push -f'" "bash -cex 'git reset --hard'" "bash -c -e 'git push -f'" \
  "git config alias.x '!(git push -f)'" "git config alias.x '!f() (git push -f); f'" \
  "git config alias.x '!git -C \$(cat b) push -f'" "git -c alias.x='!(git push -f)' x" \
  "git submodule foreach '(cd x && git push -f)'" "git rebase -x '(git push -f)' main" \
  $'git submodule foreach \'sh <<E\ngit "reset" --hard\nE\'' $'echo "a\n\002\n"; git "reset" --hard' \
  'timeout $T git-push -f' 'timeout "$T" git-push -f' 'timeout ${T} git-push -f' 'timeout $((60*5)) git-push -f' \
  'git push origin --del x' 'git push --delet origin x' 'git push --no-verif' 'git commit --no-verif -m x' \
  '$g push --de origin x' 'git push -fo ci.skip origin x' 'env -i A=1 B=2 git-push -f' \
  'sudo --user x git-push -f' 'timeout --kill-after 5 60 git-push -f' 'xargs --max-args 1 git-push -f' \
  '$g push --fo origin x' 'git reflog expire --all; git status --help' 'git filter-branch -h HEAD' \
  'git push -uf origin filter-branch -h'; do
  everywhere "$command"
done
for command in \
  "bash -c 'echo \$(git branch --show-current)'" "sh -c '(cd x && ls)'" \
  "bash -c 'git push origin \$(git branch --show-current)'" "bash -c 'git -C \$(git rev-parse --show-toplevel) status'" \
  "bash -c 'git restore --staged \$(git ls-files -m)'" "bash -ce 'git status'" "bash -c 'ls # git reset --hard'" \
  "bash -c 'case x in a) ls;; esac'" "git submodule foreach 'git log \$(git rev-parse HEAD) -n 1'" \
  "git config alias.x '!(git status)'" 'timeout $T git-push origin x' 'timeout "$T" git-status' \
  'git push --no-verbose origin x' 'git commit --no-verbose -m x' 'git push --dry-run origin x' \
  'git commit -m "refuse git push --del and --no-verif"' 'git reflog expire --help' 'git reflog expire --all -h' \
  'git filter-branch --help' 'git filter-branch -h; git status' "bash -c 'git reflog expire --help'"; do
  passed "$command"
done

while IFS='|' read -r advice command; do
  expect "says what to write instead: $command" 2 "$advice" "$command"
done <<'CASES'
git push -u origin <branch>|git push -uf origin x
git reset --soft <commit>|git reset --keep HEAD~1
git switch <branch>|git checkout -f main
git switch <branch>|git switch main --discard-changes
ask the user to delete it|git update-ref -d refs/heads/x
without --prune|git gc --prune=now
without --prune|git reflog expire --all
git revert <commit>|git filter-branch HEAD
git push -u origin <branch>|bash -c 'git push origin +main'
let the hooks run|git commit --no-verif -m x
CASES

expect "an incomplete --auto names the accepted form" 2 \
  "gh pr merge <n> --auto --squash -R owner/repo', alone on the line" 'gh pr merge 12 --auto'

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
break_hook 's/^  | awk -v .*"\$split_program") /  | false) /'
expect "a failing walk blocks" 2 "cannot split the command" 'git status' "$broken"
break_hook 's/^      | awk -v texts=.*/      | false) \\/'
expect "a failing walk of a text blocks" 2 "cannot split the command" "bash -c 'git status'" "$broken"
break_hook 's/^bare=.*/bare=$(false) \\/'
expect "a failing tr blocks" 2 "cannot read the command" 'git status' "$broken"
break_hook 's/^  grep -Eq "\${split_args\[@\]}"/  (exit 2)/'
expect "a failing search of the copy blocks" 2 "cannot search the command" 'git status' "$broken"
break_hook 's/^  grep -Eq "\$spelled_any"/  (exit 2)/'
expect "a failing search for more spellings blocks" 2 "cannot search the command" 'git status' "$broken"
break_hook 's/^  discards=\$(grep -Eo /  discards=$(sh -c "exit 2" /'
expect "a failing search for overwrites blocks" 2 "cannot search the command" 'git restore --staged a' "$broken"
break_hook 's/^    grep -Evq /    sh -c "exit 2" /'
expect "a failing search for what is free blocks" 2 "overwrite uncommitted" 'git restore --staged a' "$broken"
for missing in sed awk tr; do
  mkdir "$work/no-$missing"
  for tool in cat jq grep sed awk tr; do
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
