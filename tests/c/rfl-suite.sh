#!/usr/bin/env bash
# rfl-suite.sh <rfl> <upstream checkout> <out>: run every one of upstream's
# .rfl files, each in a process of its own, and write one sorted line per file
# to <out>: PASS, SKIP, FAIL, CRASH or TIMEOUT, then the file.
#
# CI ONLY. These tests start servers, and run kill and rm. As in upstream's
# driver, each runs in a directory of its own with links to what the checkout
# holds: many use its ./rayforce and test/serve.sh, and some delete files that
# others make (csv_splayed.rfl removes rf_test_splayed_*.csv).
#
# RFL_TIMEOUT is the limit for one file in seconds (60). RFL_JOBS files run at
# a time (4).
set -euo pipefail
[ "${CI:-}" = true ] || { echo "rfl-suite.sh runs in CI only" >&2; exit 2; }

RFL=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
OUT=$(cd "$(dirname "$3")" && pwd)/$(basename "$3")
export RFL
export RFL_TIMEOUT=${RFL_TIMEOUT:-60}
# As upstream's Makefile runs them.
export RAYFORCE_CORES=2 RAYFORCE_NO_FSYNC=1
RFL_TMP=$(mktemp -d "${RUNNER_TEMP:-/tmp}/rfl.XXXXXX")
if command -v cygpath > /dev/null; then RFL_TMP=$(cygpath -m "$RFL_TMP"); fi
export RFL_TMP
RFL_UP=$(cd "$2" && pwd)
export RFL_UP
export MSYS=winsymlinks:nativestrict # real links on Windows, not copies

one() {
  local d out code=0
  d=$(mktemp -d "$RFL_TMP/XXXXXX")
  mkdir "$d/cwd"
  ln -s "$RFL_UP"/* "$d/cwd/"
  cd "$d/cwd"
  if command -v timeout > /dev/null; then
    out=$(TMPDIR=$d timeout -k 5 "$RFL_TIMEOUT" "$RFL" "$1" 2> "$d/err") || code=$?
  else
    out=$(TMPDIR=$d perl -e 'alarm shift; exec @ARGV' "$RFL_TIMEOUT" "$RFL" "$1" 2> "$d/err") || code=$?
  fi
  out=$(printf '%s\n' "$out" | tr -d '\r' | grep -aE '^(PASS|FAIL|SKIP) ' | tail -1) || true
  case $code in
    0 | 1) if [ -n "$out" ]; then echo "$out"; else echo "CRASH $1 no result, exit $code"; fi ;;
    124 | 137 | 142) echo "TIMEOUT $1 after $RFL_TIMEOUT s" ;;
    *) echo "CRASH $1 exit $code: $(tail -n 3 "$d/err" | tr -d '\r' | tr '\n' ' ' | cut -c1-300)" ;;
  esac
}
export -f one

cd "$RFL_UP"
find test/rfl -name '*.rfl' | LC_ALL=C sort |
  xargs -P "${RFL_JOBS:-4}" -I{} bash -c 'one "$1"' _ {} | LC_ALL=C sort -k2 > "$OUT"
cut -d' ' -f1 "$OUT" | sort | uniq -c
