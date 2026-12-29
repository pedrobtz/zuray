#!/usr/bin/env bash
# run-tests.sh <test_host> [wrapper ...]: every case of test_host in a process
# of its own, under the wrapper (valgrind, say) if there is one.
set -u
bin=$1; shift
cases=$("$bin" --list | tr -d '\r') || exit 2
failed=0 n=0
for c in $cases; do
  n=$((n + 1))
  "$@" "$bin" "$c" || { echo "FAILED: $c (exit $?)"; failed=$((failed + 1)); }
done
[ "$n" -gt 0 ] || { echo "no cases listed"; exit 2; }
echo "==> $((n - failed)) of $n C test cases passed"
[ "$failed" -eq 0 ]
