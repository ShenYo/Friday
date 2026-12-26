#!/usr/bin/env bash
# No suite touches the repository around its output directory (#164), even when
# a fixture cannot be made. Each suite that creates repositories runs here with
# a `git` whose `init` and `clone` fail, a relative output directory and a
# TMPDIR, both inside a scratch repository that has an unpushed commit,
# uncommitted work and an origin. What the suite reports does not matter;
# nothing in that repository or its origin may change.
# SUITES_UNDER_TEST=<directory> runs the suites of another checkout's tests/.
set -uo pipefail
[ "$#" -le 1 ] || { echo "usage: $0 [retained-output-directory]" >&2; exit 2; }

source_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
suites=${SUITES_UNDER_TEST:-$source_root/tests}
. "$source_root/tests/lib/sandbox.sh"
make_sandbox "${1:-${TMPDIR:-/tmp}}" sandbox-test
root=$sandbox
echo "sandboxes: $root"

fails=0
total=0
ok()   { total=$((total + 1)); echo "ok   $1"; }
fail() { total=$((total + 1)); echo "FAIL $1"; fails=$((fails + 1)); }
check() { local name=$1; shift; if "$@"; then ok "$name"; else fail "$name"; fi; }

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid

mkdir "$root/shim"
cat > "$root/shim/git" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do
  case "\$a" in init|clone) echo "\$*" >> "\$SHIM_LOG"; echo "shim: no \$a" >&2; exit 128 ;; esac
done
exec "$(command -v git)" "\$@"
EOF
# secret-scan stops before its fixtures without the gitleaks version it wants.
cat > "$root/shim/gitleaks" <<EOF
#!/usr/bin/env bash
echo "$(sed -n 's/^ *v=\([0-9.]*\)$/\1/p' "$source_root/payload/.github/workflows/secret-scan.yml")"
EOF
chmod +x "$root/shim/git" "$root/shim/gitleaks"

make_outer() { # <directory>
  git init -q --bare -b main "$1.git" && git init -q -b main "$1" || exit 1
  printf 'out/\ntmp/\n' > "$1/.git/info/exclude"
  mkdir "$1/out" "$1/tmp"
  echo one > "$1/file"
  git -C "$1" add file && git -C "$1" commit -q -m one \
    && git -C "$1" remote add origin "$1.git" && git -C "$1" push -q origin main || exit 1
  echo two > "$1/file"; git -C "$1" commit -q -am "not pushed" || exit 1
  echo three > "$1/file"; echo new > "$1/untracked"
}
snap() { # <directory>
  git -C "$1.git" for-each-ref
  git -C "$1" for-each-ref; git -C "$1" symbolic-ref HEAD
  git -C "$1" ls-files -s; git -C "$1" status --porcelain
  cat "$1/.git/config" "$1/file" "$1/untracked"
}
run_suite() { # <name>
  local outer="$root/$1"
  snap "$outer" > "$outer.before" 2>&1
  # The suite must set the ceiling itself, not inherit the one set above.
  (cd "$outer" && unset GIT_CEILING_DIRECTORIES && SHIM_LOG="$outer.shim" TMPDIR="$outer/tmp" PATH="$root/shim:$PATH" \
    bash "$suites/$1.sh" out) > "$outer.log" 2>&1 < /dev/null
  snap "$outer" > "$outer.after" 2>&1
}

names=()
for f in "$suites"/*.sh; do
  n=$(basename "$f" .sh)
  # auto-merge-hook only names these commands, as text for the guard to judge.
  case "$n" in sandbox|auto-merge-hook) continue ;; esac
  if grep -qE '(^|[^[:alnum:]_-])git .*(init|clone)( |$)' "$f"; then names+=("$n"); fi
done
[ "${#names[@]}" -gt 0 ] || { echo "no suite creates a repository" >&2; exit 1; }
for n in "${names[@]}"; do make_outer "$root/$n"; run_suite "$n" & done
wait
for n in "${names[@]}"; do
  check "$n: it calls make_sandbox" grep -q '^make_sandbox ' "$suites/$n.sh"
  check "$n: its git init or clone was made to fail" test -s "$root/$n.shim"
  check "$n: the repository around the output directory is unchanged" cmp "$root/$n.before" "$root/$n.after"
done

# The helper by itself, called from inside a repository.
helper() { # <directory to start in> [NAME=value]
  local dir=$1; shift
  (cd "$dir" && unset GIT_CEILING_DIRECTORIES && env "$@" bash -c '
    . "$1/lib/sandbox.sh"; make_sandbox out helper
    ! git -C "$sandbox" rev-parse --git-dir && printf "sandbox=%s\n" "$sandbox"' _ "$suites") 2>&1
}
makes()   { helper "$@" | grep -q '^sandbox=/'; }
refuses() { ! helper "$@" > "$root/refused" && grep -q "$why" "$root/refused"; }
make_outer "$root/helper"
make_outer "$root/co:lon"
check "helper: a relative directory gives an absolute sandbox" makes "$root/helper"
check "helper: an inherited GIT_DIR does not reach the sandbox" makes "$root/helper" "GIT_DIR=$root/helper/.git"
why='Git still finds a repository'
check "helper: a path the ceiling cannot hold is refused" refuses "$root/co:lon"
if [ -d "$root/HELPER" ]; then
  check "helper: a path typed in another case" makes "$root/HELPER"
else
  echo "skip helper: a path typed in another case (this disk tells cases apart)"
fi
rm -r "$root/helper/out" && : > "$root/helper/out"
why='cannot make a sandbox'
check "helper: it stops when the directory cannot be made" refuses "$root/helper"

echo
if [ "$fails" -gt 0 ]; then echo "$fails of $total failed"; exit 1; fi
echo "all $total passed"
