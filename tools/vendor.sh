#!/usr/bin/env bash
# Vendor a Rayforce release: tools/vendor.sh [version]
#
# Fetches the tag from upstream, copies the engine's sources to
# src/vendor/rayforce/ (all but tools/rayforce-exclude.txt), applies
# tools/patches/*.patch in order and writes src/vendor/PROVENANCE. Without an
# argument it rebuilds the version already recorded there, which is what a
# changed patch needs. Run from the package root, then run tools/verify-vendor.
set -euo pipefail
. tools/vendor-tree.sh

PROV=src/vendor/PROVENANCE
OLD=$(awk '/^  Version:/ {print $2}' "$PROV" 2> /dev/null || true)
VERSION=${1:-$OLD}
[ -n "$VERSION" ] || { echo "usage: tools/vendor.sh <version>, for example 3.6.0" >&2; exit 2; }

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
COMMIT=$(fetch_upstream "$VERSION" "$WORK")
echo "==> v$VERSION is commit $COMMIT"

# A tag can be moved. For a version already recorded, the commit must not.
KNOWN=$(awk '/^  Commit:/ {print $2}' "$PROV" 2> /dev/null || true)
if [ "$VERSION" = "$OLD" ] && [ "$COMMIT" != "$KNOWN" ]; then
  echo "tag v$VERSION was commit $KNOWN when it was vendored" >&2
  exit 1
fi

import_tree "$WORK/upstream" "$WORK/tree"
DIGEST=$(tree_digest "$WORK/tree")
ls tools/patches | grep '\.patch$' > "$WORK/patches" || true
apply_patches "$WORK/tree" "$WORK/patches"

rm -rf src/vendor/rayforce
mkdir -p src/vendor
cp -R "$WORK/tree" src/vendor/rayforce

IMPORTED=$(awk '/^  Imported:/ {print $2}' "$PROV" 2> /dev/null || true)
[ "$VERSION" = "$OLD" ] || IMPORTED=$(date -u +%Y-%m-%d)
cat > "$PROV" <<PEOF
Vendored dependency: Rayforce, a columnar analytics engine

  Upstream:      $UPSTREAM_URL
  Version:       $VERSION
  Commit:        $COMMIT
  SHA-256:       $DIGEST
  Imported:      $IMPORTED
  License:       MIT (see src/vendor/rayforce/LICENSE)
  Local patches: applied in this order, from tools/patches/
$(sed 's/^/                 /' "$WORK/patches")

src/vendor/rayforce/ is every .c and .h file under src/ and include/ of the
commit above, less the files named in tools/rayforce-exclude.txt, plus
upstream's LICENSE, with exactly these patches applied. Each patch says at its
top why it exists.

The SHA-256 is taken over the sorted list of the files' own SHA-256 digests,
before patching. tools/vendor.sh writes this file and the tree;
tools/verify-vendor derives both again from upstream and fails on any
difference.
PEOF
echo "==> done; now run tools/verify-vendor"
