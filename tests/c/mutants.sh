#!/usr/bin/env bash
# The tests that a mutant of the package's own C has to get through: see mutants.c.
# Mull names the mutant in the environment, as <mutator>:<file>:<place>=1. Its file says
# which tests can notice it, the fastest first. Without a mutant all of them run, for
# they have to pass before a failure means anything.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
build=$here/build/mutants
file=$(env | sed -n 's/^[a-z_]*:.*\/\(zuray[a-z_]*\)\.c:[0-9:]*=.*/\1/p' | head -n 1)
TMPDIR=$(mktemp -d)
export TMPDIR R_LIBS=$build/library${R_LIBS:+:$R_LIBS} NOT_CRAN=false
# The R processes that a test starts outlive it when it is stopped for its time, and one in
# an endless loop would take a core from all later mutants, whose tests then have no time
# either. They are found by the directory that only this run has.
finish() {
  # Too slow is no proof that a test noticed: build/mutants/late.txt has these.
  if [ $? = 124 ]; then env | sed -n 's/^\([a-z_]*:.*\.c:[0-9:]*\)=.*/\1/p' >> "$build/late.txt"; fi
  if [ -d /proc/self ]; then
    pids=$(grep -lzF "TMPDIR=$TMPDIR" /proc/[0-9]*/environ 2> /dev/null | cut -d / -f 3)
  else
    pids=$(ps eww -axo pid=,command= | awk -v dir="TMPDIR=$TMPDIR" 'index($0, dir) { print $1 }')
  fi
  kill -9 $pids 2> /dev/null || true
  rm -rf "$TMPDIR"
}
trap finish EXIT
# NOT_CRAN: the tests that are skipped on CRAN need a machine that is not busy, and
# Mull's code looks at the environment at each place where it can change something.

# A loop that a mutant makes endless ends here.
c_tests() { for t in "$@"; do timeout 120 "$here/run-tests.sh" "$build/$t"; done; }
replay() { timeout 120 "$build/replay_store" "$here"/seeds/*; }
r_tests() { for t in "$@"; do timeout 180 Rscript "$here/mutants.R" "$t"; done; }

case $file in
  zuray_convert) c_tests test_convert; r_tests '^(values|types)$' '^(zutempo|refuse|store)$' ;;
  zuray_host) c_tests test_host; r_tests '^(eval|runtime|refuse|fork)$' ;;
  zuray_net) c_tests test_host; r_tests '^(runtime|refuse)$' ;;
  # In test_store one call in five fails, and the last, not each.
  zuray_store | zuray_store_write) replay; r_tests '^store-damage$' '^store$'; ZT_STEP=5 c_tests test_store ;;
  zuray) r_tests '^(eval|runtime|values|types|query|refuse|fork)$' '^(handles|store|memory|zutempo)$' '^interrupt$' ;;
  *) c_tests test_convert test_host; replay; ZT_STEP=5 c_tests test_store; r_tests . ;;
esac
