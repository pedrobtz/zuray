#!/usr/bin/env bash
# check-symbols.sh <object> ...: fail when one of the package's objects uses a
# function or stream R's checks do not allow in a package: those of
# tools:::so_symbol_names_table, as gcc and clang name them on each system.
# First it proves that it can fail, on a file that uses some of them.
set -euo pipefail

FORBIDDEN='abort|exit|_exit|_Exit|quick_exit|_?_assert(_fail|_rtn)?|_wassert|assert'
FORBIDDEN+='|(__)?(mingw_)?(printf|vprintf|sprintf|vsprintf)(_chk)?|puts|putchar'
FORBIDDEN+='|(__)?std(out|err)p?|(__imp_)?__acrt_iob_func'
FORBIDDEN+='|s?rand|s?random|rand_r|[a-z]rand48'

# The undefined symbols, one "<object> <symbol>" per line. A Mach-O name has
# an underscore in front.
imports() {
  local lead=''
  if [ "$(uname -s)" = Darwin ]; then lead=_; fi
  for o in "$@"; do
    nm -u "$o" | awk -v o="$o" -v lead="$lead" \
      'NF {s = $NF; if (lead != "") sub("^" lead, "", s); print o, s}'
  done
}
forbidden() { imports "$@" | grep -E " ($FORBIDDEN)\$" || true; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cat > "$work/canary.c" << 'C'
#include <stdio.h>
#include <stdlib.h>
void canary(int n);
void canary(int n)
{
    if (n > 1) abort();
    if (n > 0) exit(n);
    fputs("x", stderr);
    fputs("x", stdout);
    printf("%d%d\n", n, rand());
}
C
"${CC:-cc}" -O2 -c "$work/canary.c" -o "$work/canary.o"
found=$(forbidden "$work/canary.o" | wc -l | tr -d ' ')
if [ "$found" -lt 5 ]; then
  echo "the symbol check finds $found of the canary's symbols:" >&2
  imports "$work/canary.o" >&2
  exit 1
fi

[ "$#" -ge 100 ] || { echo "only $# objects given" >&2; exit 1; }
bad=$(forbidden "$@")
if [ -n "$bad" ]; then
  echo "symbols R's checks do not allow:" >&2
  echo "$bad" >&2
  exit 1
fi
echo "==> no forbidden symbol in $# objects ($found found in the canary)"
