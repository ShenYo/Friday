# shellcheck shell=bash
# Sourced by a suite that runs its independent parts at the same time (#173).
#
# run_parts <suite script> <directory> runs the script once per part, as
# `SUITE_PART=<k> bash <script> <directory>`, for k from 1 to the highest number
# among the script's own `if [ "$SUITE_PART" = <k> ]; then` lines. Write a new
# section's line in exactly that form, unindented: any other is not counted, and
# the section would not run. It prints each part's output whole, in part
# order, and returns 1 unless every part exited 0 and left its completion
# record. INT, TERM or HUP stops the parts.
#
# part_done <directory> [text] writes that record, <directory>/part-<k>.done.
# It is a part's last step, so a part that ends early has none.
run_parts() {
  local script=$1 dir=$2 count k status failed=0 pid
  count=$(sed -n 's/^if \[ "$SUITE_PART" = \([0-9][0-9]*\) \]; then.*/\1/p' "$script" | sort -n | tail -n 1)
  [ -n "$count" ] || { echo "FAIL: no part found in $script" >&2; return 1; }
  part_pids=()
  trap 'stop_parts; exit 129' HUP
  trap 'stop_parts; exit 130' INT
  trap 'stop_parts; exit 143' TERM
  # A process group for each part, so that stop_parts reaches what it started.
  set -m
  for ((k = 1; k <= count; k++)); do
    SUITE_PART=$k "$BASH" "$script" "$dir" > "$dir/part-$k.log" 2>&1 < /dev/null &
    part_pids+=("$!")
  done
  set +m
  k=0
  for pid in "${part_pids[@]}"; do
    k=$((k + 1))
    status=0
    wait "$pid" || status=$?
    cat "$dir/part-$k.log"
    if [ ! -f "$dir/part-$k.done" ]; then
      echo "FAIL: part $k of $count stopped before its end (exit $status): $dir/part-$k.log" >&2
      failed=1
    elif [ "$status" -ne 0 ]; then
      echo "FAIL: part $k of $count failed (exit $status): $dir/part-$k.log" >&2
      failed=1
    fi
  done
  trap - HUP INT TERM
  return "$failed"
}
stop_parts() {
  local pid
  # A part that has finished has no group left: under `set -e` that failure
  # would end the trap before the parts after it are stopped.
  for pid in "${part_pids[@]}"; do kill -TERM -- "-$pid" 2>/dev/null || :; done
  wait
}
part_done() { printf '%s\n' "${2:-}" > "$1/part-$SUITE_PART.done"; }
