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
# ceiling that is the directory it starts in.
make_sandbox() {
  mkdir -p "$1" \
    && sandbox=$(mktemp -d "$1/$2.XXXXXX") \
    && sandbox=$(CDPATH='' cd "$sandbox" && pwd) \
    && GIT_CEILING_DIRECTORIES=$(CDPATH='' cd "$sandbox/.." && pwd -P) \
    || { echo "cannot make a sandbox in $1" >&2; exit 1; }
  export GIT_CEILING_DIRECTORIES
}
