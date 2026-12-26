# shellcheck shell=bash
# Sourced by every suite that creates Git repositories (#164).
#
# make_sandbox <parent directory> <name> makes <parent>/<name>.XXXXXX and sets
# $sandbox to its absolute path. The suite ends here when it cannot be made.
#
# Git run in the sandbox finds no repository above it. Without that, a fixture
# whose `git init` or `git clone` failed is a plain directory, and the suite's
# next `git add`, `commit` or `push` acts on the repository around the output
# directory. The ceiling is the sandbox's parent, not the sandbox: Git ignores a
# ceiling that is the directory it starts in. /bin/pwd gives the path as the
# disk spells it, which Git compares with; the builtin keeps the typed case.
# The last check stops the suite where the ceiling has no effect, such as a path
# holding a colon, which separates the entries of the list.
make_sandbox() {
  unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
  mkdir -p "$1" \
    && sandbox=$(mktemp -d "$1/$2.XXXXXX") \
    && sandbox=$(CDPATH='' cd "$sandbox" && pwd) \
    && GIT_CEILING_DIRECTORIES=$(CDPATH='' cd "$sandbox/.." && /bin/pwd -P) \
    || { echo "cannot make a sandbox in $1" >&2; exit 1; }
  export GIT_CEILING_DIRECTORIES
  if git -C "$sandbox" rev-parse --git-dir >/dev/null 2>&1; then
    echo "Git still finds a repository around $sandbox; use another output directory" >&2
    exit 1
  fi
}
