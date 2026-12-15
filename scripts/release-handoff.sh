#!/usr/bin/env bash
# Pack and unpack the release handoff: what CI's release-build job passes to release-sign
# (and, on a dry run, to release-dry-run-check). Run from anywhere.
# Usage: scripts/release-handoff.sh pack VERSION FILE
#        scripts/release-handoff.sh unpack VERSION FILE SHA256
#   pack     writes FILE, a gzipped tar of build/release/FSearch.xcarchive, build/release/prepared
#            (the stamp scripts/release.sh --sign checks) and build/sbom/fsearch-daemon-vVERSION.cdx.json,
#            and prints its SHA-256 (only that, on stdout).
#   unpack   checks FILE's SHA-256 against SHA256, extracts it into a new folder under build/,
#            checks it holds exactly those three paths, that the stamp names VERSION and this
#            commit, and that it has no unsafe entries, then moves them to build/release and
#            build/sbom, which must not exist yet.
# Why tar and not ditto: macOS tar (bsdtar) keeps symlinks (a framework's Versions/Current)
# and file modes, and on extraction refuses '..' paths and writing through a symlink, and
# strips a leading '/'. ditto -x -k keeps the same metadata but rewrites such paths without
# failing. Pack leaves out extended attributes (see below). actions/upload-artifact keeps neither symlinks nor
# modes, so the handoff travels as this one file.
# Calls only system tools; it builds and fetches nothing.
# Exit codes: 0 packed or unpacked; 1 any failed check (the message says which).
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C   # LC_ALL: the folder checks compare sorted ls output
fail() { echo "release-handoff.sh: $*" >&2; exit 1; }
usage="usage: scripts/release-handoff.sh pack VERSION FILE | unpack VERSION FILE SHA256"

CMD=${1:-}
case "$CMD" in
  pack) [ $# -eq 3 ] || fail "$usage" ;;
  unpack) [ $# -eq 4 ] || fail "$usage" ;;
  *) fail "$usage" ;;
esac
VERSION=$2
FILE=$3
# The same version rule as scripts/release.sh.
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([-.][0-9A-Za-z.-]+)?$ ]] || fail "not a valid version: '$VERSION'"
case "$FILE" in /*) ;; *) FILE="$PWD/$FILE" ;; esac
cd "$(dirname "$0")/.."

ARCHIVE=build/release/FSearch.xcarchive
STAMP=build/release/prepared
SBOM=build/sbom/fsearch-daemon-v$VERSION.cdx.json
APP="$ARCHIVE/Products/Applications/FSearch.app"
digest() { local d _; read -r d _ < <(/usr/bin/shasum -a 256 < "$1"); echo "$d"; }

if [ "$CMD" = pack ]; then
  [ -d "$APP" ] || fail "no app at $APP (run scripts/release.sh --prepare $VERSION first)"
  [ -f "$STAMP" ] || fail "no $STAMP"
  [ -f "$SBOM" ] || fail "no $SBOM"
  [ ! -e "$FILE" ] || fail "$FILE already exists"
  # --no-mac-metadata: no extended attributes or AppleDouble entries. A stray FinderInfo or
  # resource fork would fail codesign --strict, and the signatures live in the files.
  /usr/bin/tar --no-mac-metadata -czf "$FILE" "$ARCHIVE" "$STAMP" "$SBOM"
  digest "$FILE"
  exit 0
fi

EXPECTED=$4
[[ "$EXPECTED" =~ ^[0-9a-f]{64}$ ]] || fail "not a SHA-256: '$EXPECTED'"
[ -f "$FILE" ] || fail "no handoff file at $FILE"
ACTUAL=$(digest "$FILE")
[ "$ACTUAL" = "$EXPECTED" ] || fail "$FILE has SHA-256 $ACTUAL, expected $EXPECTED"
echo "SHA-256 matches: $ACTUAL"

[ "$(git rev-parse --is-shallow-repository)" = false ] \
  || fail "shallow clone: the stamp check needs full history (actions/checkout fetch-depth: 0)"
WANT_STAMP="$VERSION $(git rev-list --count HEAD) $(git rev-parse HEAD)"
for p in build build/release build/sbom; do
  if [ "$p" = build ]; then
    [ ! -L "$p" ] || fail "$p is a symlink"
  else
    [ ! -e "$p" ] && [ ! -L "$p" ] || fail "$p already exists"
  fi
done
mkdir -p build
STAGE=$(mktemp -d build/handoff.XXXXXX)
trap 'rm -rf "$STAGE"' EXIT
umask 022
# No -P: tar keeps its defaults that refuse '..' and writing through symlinks.
/usr/bin/tar -xzf "$FILE" -C "$STAGE"

# Exactly the three packed paths, each of the expected type and none a symlink.
only() {  # only DIR NAME...: DIR holds exactly NAME... (sorted)
  local dir=$1; shift
  [ -d "$dir" ] && [ ! -L "$dir" ] || fail "${dir#"$STAGE"/} is missing or not a folder"
  [ "$(ls -A "$dir")" = "$(printf '%s\n' "$@")" ] \
    || fail "${dir#"$STAGE"/} holds $(ls -A "$dir" | paste -sd ' ' -); expected only $*"
}
only "$STAGE" build
only "$STAGE/build" release sbom
only "$STAGE/build/release" FSearch.xcarchive prepared
only "$STAGE/build/sbom" "fsearch-daemon-v$VERSION.cdx.json"
[ -d "$STAGE/$ARCHIVE" ] && [ ! -L "$STAGE/$ARCHIVE" ] || fail "$ARCHIVE is not a folder"
[ -d "$STAGE/$APP" ] && [ ! -L "$STAGE/$APP" ] || fail "the handoff has no app at $APP"
for f in "$STAMP" "$SBOM"; do
  [ -f "$STAGE/$f" ] && [ ! -L "$STAGE/$f" ] || fail "$f is not a regular file"
done
GOT_STAMP=$(cat "$STAGE/$STAMP")
[ "$GOT_STAMP" = "$WANT_STAMP" ] || fail "$STAMP reads '$GOT_STAMP', expected '$WANT_STAMP' for this commit"

# Only files, folders and symlinks; no hard links or set-id bits; every symlink relative
# and without a '..' component, so none points outside the folder it sits in.
BAD=$(find "$STAGE" \( ! -type f ! -type d ! -type l \) -o \( -type f -links +1 \) -o \( -perm -4000 -o -perm -2000 \))
[ -z "$BAD" ] || fail "unexpected entries (special files, hard links or set-id bits): $(sed -n 1,5p <<<"$BAD")"
while IFS= read -r -d '' l; do
  t=$(readlink "$l")
  case "$t" in
    "" | /* | .. | ../* | */.. | */../*) fail "symlink ${l#"$STAGE"/} -> '$t' leaves its folder" ;;
  esac
done < <(find "$STAGE" -type l -print0)

mv "$STAGE/build/release" build/release
mv "$STAGE/build/sbom" build/sbom
echo "Unpacked $ARCHIVE, $STAMP ($GOT_STAMP) and $SBOM"
