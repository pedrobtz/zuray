#!/usr/bin/env bash
# upstream-suite.sh <linux|macos|windows>: run upstream's .rfl tests on the
# package's build of the engine and compare with tests/c/rfl-known.txt. CI
# only: the tests start servers, and run kill and rm.
#
# On Linux and macOS, upstream's own build of the same tag runs them too, and
# its ./rayforce is there for the many tests that start one. Upstream's
# sources do not compile on Windows, so there the package's build runs alone.
set -euo pipefail
platform=$1
. tools/vendor-tree.sh
CC=${CC:-cc}
OUT=$PWD/tests/c/build/suite
mkdir -p "$OUT"

VERSION=$(awk '/^  Version:/ {print $NF; exit}' src/vendor/PROVENANCE)
UP=$(mktemp -d "${RUNNER_TEMP:-/tmp}/upstream.XXXXXX")
if command -v cygpath > /dev/null; then UP=$(cygpath -m "$UP"); fi
got=$(fetch_upstream "$VERSION" "$UP")
grep -q "Commit: *$got\$" src/vendor/PROVENANCE
UP=$UP/upstream

echo "==> the package's build"
make -j4 -C src -f ../tests/c/Makefile CC="$CC" rfl
rfl=tests/c/build/plain/rfl
if [ "$platform" = windows ]; then
  rfl=$rfl.exe
  # The shell for the tests' own commands: tests/c/win_sh.c.
  ZT_SH=$(cygpath -m "${RTOOLS45_HOME:-/c/rtools45}/usr/bin/sh.exe")
  [ -f "$ZT_SH" ] || { echo "Rtools has no sh at $ZT_SH" >&2; exit 1; }
  export ZT_SH
fi

if [ "$platform" != windows ]; then
  echo "==> upstream's build"
  make -j4 -C "$UP" CC="$CC" release lib > "$OUT/upstream-build.log" 2>&1 ||
    { tail -40 "$OUT/upstream-build.log"; exit 1; }
  libs='-lm -lpthread'
  if [ "$platform" = linux ]; then libs="$libs -ldl"; fi
  # shellcheck disable=SC2086
  "$CC" -std=gnu17 -O2 -DRFL_UPSTREAM -I"$UP/include" tests/c/rfl.c \
    "$UP/librayforce.a" $libs -o "$OUT/rfl-upstream"
fi

# Where the package is installed too: stores that each side writes for the other.
if [ "$platform" != windows ] && [ -n "${ZURAY_EXCHANGE:-}" ]; then
  echo "==> stores of zuray and of upstream"
  store=$(mktemp -d "${RUNNER_TEMP:-/tmp}/exchange.XXXXXX")
  Rscript tests/c/exchange/store.R write "$store"
  for side in ours theirs; do
    sed "s|@DIR@|$store|g" "tests/c/exchange/$side.rfl" > "$store/$side.rfl"
    TMPDIR=$store "$OUT/rfl-upstream" "$store/$side.rfl"
  done
  Rscript tests/c/exchange/store.R read "$store"
fi

echo "==> running the package's build"
time tests/c/rfl-suite.sh "$rfl" "$UP" "$OUT/patched.txt"
if [ "$platform" = windows ]; then
  Rscript tests/c/rfl-compare.R "$platform" "$OUT/patched.txt"
else
  echo "==> running upstream's build"
  time tests/c/rfl-suite.sh "$OUT/rfl-upstream" "$UP" "$OUT/unpatched.txt"
  Rscript tests/c/rfl-compare.R "$platform" "$OUT/patched.txt" "$OUT/unpatched.txt"
fi
