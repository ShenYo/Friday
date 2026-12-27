#!/usr/bin/env bash
# Behaviour tests for tests/lib/parts.sh, which decides whether a suite that
# runs in parts passed. Each case runs a small suite of three parts, under
# `set -e` as install-smoke is.
#
# LIB_UNDER_TEST=<path> runs another copy of the helper, so a mutated copy can
# be shown to fail this test.
set -uo pipefail
[ "$#" -le 1 ] || { echo "usage: $0 [retained-output-directory]" >&2; exit 2; }

source_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
export LIB="${LIB_UNDER_TEST:-$source_root/tests/lib/parts.sh}"
. "$source_root/tests/lib/sandbox.sh"
make_sandbox "${1:-${TMPDIR:-/tmp}}" parts-test
root=$sandbox
echo "sandboxes: $root"

fails=0
total=0
check() {
  local name=$1
  shift
  total=$((total + 1))
  if "$@"; then echo "ok   $name"; else echo "FAIL $name"; cat "$dir/out"; fails=$((fails + 1)); fi
}

suite() { # <name> <part 2's command> <part 3's command>
  dir="$root/$1"
  mkdir "$dir"
  cat > "$dir/suite.sh" <<EOF
set -euo pipefail
. "\$LIB"
if [ -z "\${SUITE_PART:-}" ]; then run_parts "\$0" "\$1" || exit 1; echo PASS; exit 0; fi
if [ "\$SUITE_PART" = 1 ]; then # quick
  echo one
fi
if [ "\$SUITE_PART" = 2 ]; then
  $2
  echo two
fi
if [ "\$SUITE_PART" = 3 ]; then
  $3
  echo three
fi
part_done "\$1"
EOF
}
run() { bash "$dir/suite.sh" "$dir" > "$dir/out" 2>&1; rc=$?; }
says() { grep -qF -- "$1" "$dir/out"; }
refused() { [ "$rc" -eq 1 ] && says "$1" && says one && says three && ! says PASS; }

suite pass 'sleep 1' :; run
check "every part passes: exit 0, each part's output in order" \
  test "$rc $(tr '\n' ' ' < "$dir/out")" = "0 one two three PASS "
suite broken false :; run
check "a part that fails under set -e fails the suite" refused "part 2 of 3 stopped before its end (exit 1)"
suite early 'exit 0' :; run
check "a part that exits 0 early fails the suite" refused "part 2 of 3 stopped before its end (exit 0)"
suite killed 'kill -9 $$' :; run
check "a part that is killed fails the suite" refused "part 2 of 3 stopped before its end (exit 137)"
suite late 'part_done "$1"; exit 3' :; run
check "a part that exits non-zero after its record fails the suite" refused "part 2 of 3 failed (exit 3)"
suite none : :
sed 's/^if \[ "\$SUITE_PART" = .*/if false; then/' "$dir/suite.sh" > "$dir/none.sh" && mv "$dir/none.sh" "$dir/suite.sh"; run
no_parts() { [ "$rc" -eq 1 ] && says "no part found" && ! says PASS; }
check "a suite whose sections are not found fails" no_parts

# Interrupted once part 1 has finished: the later parts stop all the same, and
# at once, not when their work is done.
up='echo $$ > "$1/up-$SUITE_PART"; sleep 60'
stopped() { $up_in_time && [ "$rc" -eq "$1" ] && [ "$took" -lt 30 ] && ! kill -0 "$(cat "$dir/up-2")" 2>/dev/null && ! kill -0 "$(cat "$dir/up-3")" 2>/dev/null; }
for s in HUP:129 INT:130 TERM:143; do
  suite "stop-${s%:*}" "$up" "$up"
  # Job control, or the suite would start with INT ignored.
  set -m
  bash "$dir/suite.sh" "$dir" > "$dir/out" 2>&1 &
  pid=$!
  set +m
  up_in_time=false
  for ((i = 0; i < 300; i++)); do
    [ -s "$dir/up-2" ] && [ -s "$dir/up-3" ] && [ -f "$dir/part-1.done" ] && { up_in_time=true; break; }
    sleep 0.1
  done
  sleep 1
  start=$SECONDS
  kill "-${s%:*}" "$pid"
  wait "$pid"; rc=$?
  took=$((SECONDS - start))
  check "${s%:*} after a part has finished stops the others: exit ${s#*:}" stopped "${s#*:}"
done

echo ""
if [ "$fails" -ne 0 ]; then echo "$fails of $total FAILED"; exit 1; fi
echo "all $total passed"
