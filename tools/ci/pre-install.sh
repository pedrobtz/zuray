#!/usr/bin/env bash
# What R-CMD-check.yaml and native-checks.yaml run before they install the
# dependencies (`pre-install`): binaries for R-devel, and ccache.
#
# A check compiles the 122 C files twice: `R CMD build` installs the package for its
# vignette, and `R CMD check` installs the tarball. With ccache in front of the
# compilers the second is a copy of the first, warnings included. Nothing is kept
# between jobs. Both install from a directory of their own, which debug information
# names, so ccache is told not to count it. Nor does it count the flags that pkgbuild,
# which rcmdcheck builds with, adds to the first alone. They change no code, and the
# warnings that they give come with the copy. Without ccache a job is only slower.
set -euo pipefail
Rscript tools/ci-binaries.R

command -v apt-get > /dev/null || exit 0 # macOS, Windows, Fedora
as_root() { if [ "$(id -u)" = 0 ]; then "$@"; else sudo "$@"; fi; }
if as_root apt-get update -qq && as_root apt-get install -y -qq ccache > /dev/null; then
  as_root /usr/sbin/update-ccache-symlinks
  ls /usr/lib/ccache
  echo /usr/lib/ccache >> "$GITHUB_PATH"
  {
    echo CCACHE_NOHASHDIR=1
    echo "CCACHE_IGNOREOPTIONS=-Wall -pedantic -fdiagnostics-color*"
  } >> "$GITHUB_ENV"
else
  echo "::warning::ccache could not be installed: the package is compiled twice"
fi
