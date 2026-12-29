#!/usr/bin/env bash
# platform.sh <ubuntu|macos|windows>: the package's checks that need no R
# package, run by platforms.yaml. R_ACTIONS_PROFILE=full adds the slow ones.
set -euo pipefail
os=$1
CC=cc
if [ "$os" = windows ]; then CC=$(R CMD config CC); fi
export CC
ctest() { make -j4 -C src -f ../tests/c/Makefile CC="$CC" "$@"; }

echo "::group::C tests"
ctest check
echo "::endgroup::"

echo "::group::Symbols R does not allow"
# All of the package's C but src/zuray.c, which needs R. The two shims are
# engine files (table/domain.c and lang/eval.c) under another name.
find tests/c/build/plain/vendor tests/c/build/plain/{zuray_*,*_shim}.o -name '*.o' -print0 |
  xargs -0 tools/ci/check-symbols.sh
echo "::endgroup::"

[ "${R_ACTIONS_PROFILE:-quick}" = full ] || exit 0

if [ "$os" != windows ]; then # no sanitizer runtime in Rtools
  echo "::group::C tests under ASan and UBSan"
  export ASAN_OPTIONS=detect_stack_use_after_return=1 UBSAN_OPTIONS=print_stacktrace=1
  ctest FLAVOUR=sanitize check
  echo "::endgroup::"
fi

if [ "$os" = ubuntu ]; then
  echo "::group::C tests under valgrind"
  sudo apt-get update -qq
  sudo apt-get install -y -qq valgrind > /dev/null
  for program in test_convert test_host; do
    tests/c/run-tests.sh tests/c/build/plain/$program \
      valgrind -q --error-exitcode=9 --leak-check=full \
      --show-leak-kinds=definite,indirect --errors-for-leak-kinds=definite,indirect
  done
  echo "::endgroup::"
else # upstream-suite.yaml has Linux
  echo "::group::Upstream's tests"
  tools/ci/upstream-suite.sh "$os"
  echo "::endgroup::"
fi
