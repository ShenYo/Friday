#!/usr/bin/env bash
# A committed fresh install passes the managed secret scan with the shipped
# .gitleaks.toml, run the way payload/.github/workflows/secret-scan.yml runs it,
# with the gitleaks version that workflow pins (#76).
#
# The lock Friday writes records a sha256 beside the name `secret-scan`, which
# gitleaks reads as a key, and the pre-commit hook carries deliberately fake
# credentials; the scan reads the whole history, so a finding there never goes
# away. Both are allowlisted in the seed, and this test is what notices if not.
#
# gitleaks is found on PATH when it is the pinned version. Otherwise, in CI
# (GITHUB_ACTIONS or CI set), the pinned release is downloaded and its sha256
# checked against the table below before it is unpacked; a version this table
# does not hold, or a checksum that does not match, fails the test. Outside CI a
# missing or different gitleaks skips the test, and says so.
set -uo pipefail
[ "$#" -le 1 ] || { echo "usage: $0 [retained-output-directory]" >&2; exit 2; }

source_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
workflow="$source_root/payload/.github/workflows/secret-scan.yml"
. "$source_root/tests/lib/sandbox.sh"
make_sandbox "${1:-${TMPDIR:-/tmp}}" secret-scan-test
root=$sandbox
echo "sandboxes: $root"

fails=0
total=0
ok()   { total=$((total + 1)); echo "ok   $1"; }
fail() { total=$((total + 1)); echo "FAIL $1"; fails=$((fails + 1)); }

# Hermetic: no global or system Git config, and a fixed identity.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid

# The version the managed workflow pins, and the command it runs.
want=$(sed -n 's/^ *v=\([0-9][0-9.]*\)$/\1/p' "$workflow" | sed -n 1p)
[ -n "$want" ] || { echo "FAIL cannot read the pinned gitleaks version from $workflow"; exit 1; }
scan_args='git . --no-banner --redact --config .gitleaks.toml --exit-code 1'
if grep -qF "\"\$RUNNER_TEMP/gitleaks\" $scan_args" "$workflow"; then
  ok "the workflow still runs: gitleaks $scan_args"
else
  fail "the workflow no longer runs 'gitleaks $scan_args'; update this test with it"
fi

# sha256 of the release archives, from gitleaks_<version>_checksums.txt of that
# release. The linux_x64 one is the checksum the workflow itself verifies.
checksum_for() { # <version> <platform>
  case "$1 $2" in
    "8.30.1 darwin_arm64") echo b40ab0ae55c505963e365f271a8d3846efbc170aa17f2607f13df610a9aeb6a5 ;;
    "8.30.1 darwin_x64")   echo dfe101a4db2255fc85120ac7f3d25e4342c3c20cf749f2c20a18081af1952709 ;;
    "8.30.1 linux_x64")    echo 551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb ;;
  esac
}
sha256_of() { if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi; }

in_ci=false
{ [ -n "${GITHUB_ACTIONS:-}" ] || [ -n "${CI:-}" ]; } && in_ci=true

gl=
if command -v gitleaks >/dev/null && [ "$(gitleaks version 2>/dev/null)" = "$want" ]; then
  gl=$(command -v gitleaks)
elif $in_ci; then
  case "$(uname -s)/$(uname -m)" in
    Darwin/arm64) platform=darwin_arm64 ;;
    Darwin/x86_64) platform=darwin_x64 ;;
    Linux/x86_64) platform=linux_x64 ;;
    *) platform= ;;
  esac
  sum=$(checksum_for "$want" "$platform")
  if [ -z "$platform" ] || [ -z "$sum" ]; then
    fail "no pinned checksum for gitleaks $want on $(uname -s)/$(uname -m): add one to this test"
    echo "$fails of $total failed"; exit 1
  fi
  f="gitleaks_${want}_${platform}.tar.gz"
  mkdir -p "$root/gitleaks-bin"
  if curl -fsSL -o "$root/gitleaks-bin/$f" "https://github.com/gitleaks/gitleaks/releases/download/v${want}/$f" \
     && [ "$(sha256_of "$root/gitleaks-bin/$f")" = "$sum" ] \
     && tar -xzf "$root/gitleaks-bin/$f" -C "$root/gitleaks-bin" gitleaks; then
    gl="$root/gitleaks-bin/gitleaks"
  else
    fail "could not download gitleaks $want ($platform) with the pinned checksum"
    echo "$fails of $total failed"; exit 1
  fi
else
  echo "SKIP: gitleaks $want is not on PATH (found: $(command -v gitleaks >/dev/null && gitleaks version 2>/dev/null || echo none)); the fresh-install scan did not run. CI runs it."
  exit 0
fi
[ "$("$gl" version 2>/dev/null)" = "$want" ] && ok "gitleaks $want is the version the workflow pins" \
  || fail "the gitleaks used is not $want"

# A fresh install, committed as a consumer would commit it.
fresh="$root/fresh"
git init -q -b main "$fresh"
if bash "$source_root/install.sh" --working-tree "$fresh" > "$root/install.log" 2>&1; then ok "the fresh install succeeds"
else fail "the fresh install failed: $(tail -3 "$root/install.log")"; fi
git -C "$fresh" add -A
if git -C "$fresh" commit -q -m "chore: adopt friday" -m "A fresh install, committed so the scan can read its history." > "$root/commit.log" 2>&1; then
  ok "the fresh install is committed"
else fail "the fresh install could not be committed: $(sed -n 1p "$root/commit.log")"; fi
if git -C "$fresh" cat-file -e "HEAD:.friday-lock.json" 2>/dev/null; then ok "the commit holds the lock"
else fail "the commit does not hold .friday-lock.json"; fi

scan() { (cd "$1" && "$gl" git . --no-banner --redact --config .gitleaks.toml --exit-code 1); }
if scan "$fresh" > "$root/scan.log" 2>&1; then ok "the shipped .gitleaks.toml finds nothing in a committed fresh install"
else fail "the scan of a committed fresh install reports findings: $(sed 's/\x1b\[[0-9;]*m//g' "$root/scan.log" | grep -E 'WRN|ERR' | head -3 | tr '\n' ' ')"; fi

# Control: the same history under the default rules alone is not clean, so a
# pass above is the allowlist at work, and this test would notice its removal.
control="$root/control"
git clone -q "$fresh" "$control"
printf 'title = "default rules only"\n\n[extend]\nuseDefault = true\n' > "$control/.gitleaks.toml"
if scan "$control" > "$root/control.log" 2>&1; then fail "control: the default rules alone found nothing, so this test proves nothing"
else ok "control: the default rules alone report the lock and the hook's fixtures"; fi

echo
if [ "$fails" -gt 0 ]; then echo "$fails of $total failed"; exit 1; fi
echo "all $total passed"
