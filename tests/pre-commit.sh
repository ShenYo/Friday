#!/usr/bin/env bash
# The shipped pre-commit hook refuses a newly added file whose name normally
# holds credentials, and refuses the commit when it cannot read the staged names
# (#147). The hook is run directly in scratch repositories.
# CI passes an output directory as $1, which this test does not use. The scratch
# repositories stay in the temporary directory.
set -euo pipefail
root=$(cd "$(dirname "$BASH_SOURCE")/.." && pwd)
hook=$root/payload/.agents/githooks/pre-commit
. "$root/tests/lib/sandbox.sh"
make_sandbox "${TMPDIR:-/tmp}" pre-commit-test
work=$sandbox
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
failures=0

new_repo() { # <name>; leaves the shell in an empty repository
  cd "$work"
  git init -q "$1"
  cd "$1"
  git config user.name t
  git config user.email t@example.invalid
  git config commit.gpgsign false
}
commit_all() { git add -A; git commit -qm base; }
run() { # [command prefix...]; sets out and code
  set +e
  out=$("$@" "$hook" 2>&1)
  code=$?
  set -e
}
expect() { # <name> <exit> <output substring> [command prefix...]
  local name=$1 want=$2 text=$3
  shift 3
  run "$@"
  if [ "$code" -ne "$want" ] || [[ $out != *"$text"* ]]; then
    echo "FAIL: $name (exit $code, wanted $want and '$text'): $out"
    failures=$((failures + 1))
  else
    echo "ok: $name"
  fi
}
status_is() { # <letter>; the staged change must reach the branch a case names
  local got
  got=$(git diff --cached --name-status --diff-filter=ACR)
  [[ $got == "$1"* ]] \
    || { echo "FAIL: wanted a staged $1 entry, got '$got'"; failures=$((failures + 1)); }
}
kind="is the kind that normally holds credentials"

new_repo first
: > readme
git add readme
expect "the first commit of a repository passes" 0 ""
: > .env
git add .env
expect "a .env in the first commit is refused" 1 "'.env' $kind"

# The refusal's advice, followed to the letter, lets the next commit through
# and keeps the file (#187): in a new repository, in one with commits, and when
# the file changed after it was staged.
for state in unborn committed; do
  new_repo "advice-$state"
  : > readme
  [ "$state" = unborn ] || commit_all
  echo A=1 > .env
  git add -A
  echo A=2 > .env
  expect "$state: a refused .env comes with the way to unstage it" 1 "git reset -q -- ':(top,literal).env'"
  # Run from a subfolder: the path is the repository's, not the reader's.
  mkdir -p sub
  (cd sub && git reset -q -- ':(top,literal).env')
  echo '.env' >> .gitignore
  git add -A
  expect "$state: after the advice the commit passes" 0 ""
  [ "$(cat .env)" = A=2 ] || { echo "FAIL: $state: the advice changed the file"; failures=$((failures + 1)); }
done

new_repo added
: > readme
commit_all
: > notes
git add notes
expect "an ordinary new file passes" 0 ""
: > '[k].pem'
git add '[k].pem'
: > "$(printf 'A\tk.pem')"
expect "a staged name is not expanded as a glob" 1 "'[k].pem' $kind"

for name in '憑證.pem' 'é/.env' "$(printf 'a\tb/.env')" 'quo"te.key' 'back\slash.p12' "$(printf '.env.a\tb')"; do
  repo=$((${repo:-0} + 1))
  new_repo "quoted$repo"
  case "$name" in */*) mkdir "${name%/*}" ;; esac
  : > "$name"
  git add -A
  expect "a name Git would quote is refused: $name" 1 "$kind"
done
cd "$work/quoted1"
expect "a non-ASCII name is shown as it is" 1 "'憑證.pem' $kind"
new_repo quoted-pass
: > '說明.txt'
: > "$(printf 'a\tb')"
git add -A
expect "an ordinary name Git would quote passes" 0 ""

new_repo renamed
echo notes > notes.txt
commit_all
git mv notes.txt .env
status_is R
expect "a rename to .env is refused" 1 "'.env' $kind"

new_repo copied
git config diff.renames copies
printf 'a\nb\nc\n' > notes.txt
commit_all
cp notes.txt .env
echo d >> notes.txt
git add -A
status_is C
expect "a copy to .env is refused" 1 "'.env' $kind"

new_repo tracked
echo one > .env
commit_all
echo two > .env
git add .env
expect "an edit to a tracked .env passes" 0 ""

new_repo deletions
: > readme
: > .env
commit_all
git rm -q .env
expect "a commit with only deletions passes" 0 ""

new_repo many
: > readme
commit_all
i=0
while [ "$i" -lt 5000 ]; do i=$((i + 1)); : > "file$i"; done
git add -A
expect "5,000 new files pass" 0 ""
mkdir zz
: > zz/.env
git add zz/.env
expect "a .env after 5,000 new files is refused" 1 "'zz/.env' $kind"

new_repo unreadable
: > readme
commit_all
: > .env
git add .env
# A git that fails for the name list only. BASH_ENV, because the hook puts the
# system directories ahead of PATH.
cat > "$work/failing-git" <<'EOF'
git() {
  case " $* " in
    *" --name-status "*) return 128 ;;
  esac
  command git "$@"
}
EOF
expect "a failing git diff refuses the commit" 1 "unable to read the staged file names" \
  env BASH_ENV="$work/failing-git"

no_fd='(version 1)(allow default)(deny file-read* (subpath "/dev/fd"))'
if ! command -v sandbox-exec >/dev/null 2>&1; then
  echo "SKIP: no sandbox-exec here; the case that denies /dev/fd did not run"
elif sandbox-exec -p "$no_fd" /bin/bash -c 'read -r x < <(echo x)' 2>/dev/null; then
  echo "FAIL: the sandbox does not deny /dev/fd, so the case would prove nothing"
  failures=$((failures + 1))
else
  expect "without /dev/fd a staged .env is still refused" 1 "'.env' $kind" \
    sandbox-exec -p "$no_fd"
fi

# The rule table is a heredoc, for which bash 3.2 needs a temporary file.
new_repo rules
printf 'password = "%s%s"\n' abcdefghij klmnopqrstuvwx > settings # secret-scan:allow, made up
git add settings
expect "a staged secret is refused" 1 "look like they carry a secret"
no_temp='(version 1)(allow default)(deny file-write* (subpath "/private/tmp") (subpath "/private/var"))'
if ! command -v sandbox-exec >/dev/null 2>&1; then
  echo "SKIP: no sandbox-exec here; the case without a temporary file did not run"
else
  expect "without a temporary file a staged secret is still refused" 1 "unable to read the secret rules" \
    env TMPDIR=/private/tmp sandbox-exec -p "$no_temp"
fi

# A tool that replaces Git's diff, and here prints nothing, must not blind the
# scan (#149). `true` is that tool.
blinded() { # <repo> <label> [command prefix...]; the setting is already made
  local label=$2
  shift 2
  echo plain > notes
  git add notes
  expect "an ordinary commit passes with $label" 0 "" "$@"
  printf 'password = "%s%s"\n' abcdefghij klmnopqrstuvwx > settings # secret-scan:allow, made up
  git add settings
  expect "a staged secret is refused with $label" 1 "look like they carry a secret" "$@"
}
new_repo external
git config diff.external true
blinded external "diff.external set"

new_repo external-env
blinded external-env "GIT_EXTERNAL_DIFF set" env GIT_EXTERNAL_DIFF=true

new_repo textconv
git config diff.blind.textconv true
echo '* diff=blind' > .gitattributes
blinded textconv "a textconv driver"

new_repo driver
git config diff.blind.command true
echo '* diff=blind' > .gitattributes
blinded driver "a diff driver command"

# Git shows no lines of a file it takes for binary, unless --text is given.
new_repo binary
printf 'password = "%s%s"\n\0\n' abcdefghij klmnopqrstuvwx > settings # secret-scan:allow, made up
git add settings
expect "a staged secret in a file with a NUL byte is refused" 1 "settings"

new_repo no-diff
echo '* -diff' > .gitattributes
printf 'password = "%s%s"\n' abcdefghij klmnopqrstuvwx > settings # secret-scan:allow, made up
git add .gitattributes settings
expect "a staged secret in a file with the -diff attribute is refused" 1 "settings"

# A line of content that looks like a file header is still content.
new_repo plus
printf '++ password = "%s%s"\n' abcdefghij klmnopqrstuvwx > settings # secret-scan:allow, made up
git add settings
expect "a staged secret on a line that starts with ++ is refused" 1 "settings"

# The rule file is exempt, and the file after it in the diff is not.
new_repo exempt-first
real_hook=$hook
hook=.agents/githooks/pre-commit
mkdir -p .agents/githooks
cp "$real_hook" "$hook"
git add .agents
expect "the rule file itself can be committed" 0 ""
printf 'password = "%s%s"\n' abcdefghij klmnopqrstuvwx > zz-settings # secret-scan:allow, made up
git add zz-settings
expect "a staged secret after the rule file is refused" 1 "zz-settings"
hook=$real_hook

# commit-msg counts the changed lines to ask for a body. Under
# diff.renames=copies a copied file must still count.
hook=$root/payload/.agents/githooks/commit-msg
new_repo copy-count
git config diff.renames copies
seq 1 100 > source
commit_all
echo 'chore: add a second list' > "$work/message"
message() { "$1" "$work/message"; } # run takes the hook as the last word
echo 101 >> source
git add source
expect "an ordinary commit needs no body with diff.renames=copies" 0 "" message
cp source copy
git add copy
expect "a copied file counts toward the body rule" 1 "with no body" message
git reset -q --hard
git config diff.renames false
git mv source moved
expect "a renamed file needs no body with diff.renames=false" 0 "" message

[ "$failures" -eq 0 ] || { echo "$failures failed"; exit 1; }
echo "all passed"
