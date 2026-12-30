#!/usr/bin/env bash
# run-tests.sh <program> [wrapper ...]: every case of a test program in a process
# of its own, under the wrapper (valgrind, say) if there is one. JOBS=<n> runs so many
# at a time.
set -u
bin=$1; shift
cases=$("$bin" --list | tr -d '\r') || exit 2
bad=$(mktemp) n=0
trap 'rm -f "$bad"' EXIT
for c in $cases; do
  n=$((n + 1))
  { "$@" "$bin" "$c" || echo "FAILED: $c (exit $?)" | tee -a "$bad"; } &
  [ $((n % ${JOBS:-1})) -ne 0 ] || wait
done
wait
[ "$n" -gt 0 ] || { echo "no cases listed"; exit 2; }
failed=$(wc -l < "$bad")
echo "==> $((n - failed)) of $n C test cases passed ($(basename "$bin" .exe))"
[ "$failed" -eq 0 ]
