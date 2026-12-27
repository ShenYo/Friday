# Verification and tests

> **中文摘要**：如何用 `tests/` 底下的測試驗證 Friday 本身。
> 本文件只有英文版。

Run `bash` [`tests/install-smoke.sh`](../tests/install-smoke.sh)
`/absolute/path/to/retained-test-output`.
The check creates disposable Git fixtures, installs the repository's actual
payload with `--working-tree`, and retains evidence for review. It never
installs into an existing project. Cleanup is a separate, explicitly authorized
operation.

[`tests/install-release.sh`](../tests/install-release.sh) proves the release
install and `--managed-only` in scratch Friday repositories with their own
origin and tags: the newest release or a named one is installed whatever branch
or edits the checkout holds, a tag `friday-propagate` would refuse is refused, a
release older than the flags installs under its old interface, and the seeds of
an existing project are left byte for byte alone. It prints `all N passed`.

[`tests/setup.sh`](../tests/setup.sh) proves the setup script case by case, each
in a scratch clone, and prints `all N passed`.

[`tests/pre-commit.sh`](../tests/pre-commit.sh) proves the shipped `pre-commit`
in scratch repositories: a new file named like a credential is refused, however
Git spells its name, and so is a commit whose names or secret rules the hook
cannot read. It prints `all passed`.

[`tests/sandbox.sh`](../tests/sandbox.sh) proves that no suite touches the
repository around its output directory. It runs every suite that creates
repositories with a `git` whose `init` and `clone` fail, inside a scratch
repository, and compares that repository before and after. A suite under `set -e`
(`install-smoke`, `pre-commit`) stops at its first fixture there, so for these
two it proves no more than that. A suite that creates
repositories makes its directory with `make_sandbox`, from
[`tests/lib/sandbox.sh`](../tests/lib/sandbox.sh). It takes about two minutes
and prints `all N passed`.

`install-release` and `install-smoke` run their cases in parts at the same time,
with [`tests/lib/parts.sh`](../tests/lib/parts.sh).
[`tests/parts.sh`](../tests/parts.sh) proves that a part which fails, dies or
ends early fails its suite, and that an interrupt stops every part. It takes a
few seconds and prints `all N passed`.
