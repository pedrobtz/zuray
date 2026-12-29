# Sourced by tools/vendor.sh and tools/verify-vendor, so that both derive the
# vendored tree the same way. Bash 3.2 (macOS) or later.

UPSTREAM_URL=https://github.com/RayforceDB/rayforce

sha256() { if command -v sha256sum > /dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

# fetch_upstream <version> <dir>: check out tag v<version> into <dir>/upstream
# and print the commit the tag names.
fetch_upstream() {
  git init -q "$2/upstream"
  # Bytes as upstream committed them, whatever this machine's Git settings.
  git -C "$2/upstream" config core.autocrlf false
  git -C "$2/upstream" fetch -q --depth 1 "$UPSTREAM_URL" "refs/tags/v$1"
  git -C "$2/upstream" checkout -q --detach FETCH_HEAD
  git -C "$2/upstream" rev-parse HEAD
}

# import_tree <upstream dir> <tree dir>: copy the files the package vendors.
import_tree() {
  local f
  grep -vE '^(#|[[:space:]]*$)' tools/rayforce-exclude.txt | LC_ALL=C sort > "$2.exclude"
  (cd "$1" && find include src -type f -name '*.[ch]') | LC_ALL=C sort > "$2.all"
  # A name here that upstream no longer has is a stale list, not a no-op.
  if [ -n "$(LC_ALL=C comm -23 "$2.exclude" "$2.all")" ]; then
    echo "tools/rayforce-exclude.txt names files upstream does not have:" >&2
    LC_ALL=C comm -23 "$2.exclude" "$2.all" >&2
    return 1
  fi
  mkdir -p "$2"
  { echo LICENSE; LC_ALL=C comm -13 "$2.exclude" "$2.all"; } | while read -r f; do
    mkdir -p "$2/$(dirname "$f")"
    cp "$1/$f" "$2/$f"
  done
}

# tree_digest <tree dir>: one SHA-256 over the sorted list of file digests.
tree_digest() {
  (cd "$1" && find . -type f | LC_ALL=C sort | while read -r f; do sha256 "$f"; done) |
    sha256 | cut -d' ' -f1
}

# apply_patches <tree dir> <list of patch names>: in order, with no fuzz.
apply_patches() {
  local p root
  root=$(pwd)
  while read -r p; do
    # Outside any repository `git apply` patches plain files and accepts only
    # an exact match, on every platform.
    (cd "$1" && GIT_CEILING_DIRECTORIES=$(dirname "$1") git apply -p1 --whitespace=nowarn "$root/tools/patches/$p") || {
      echo "tools/patches/$p does not apply" >&2
      return 1
    }
  done < "$2"
}
