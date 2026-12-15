#!/usr/bin/env bash
# Checks that release-handoff.sh round-trips a release archive (symlinks, modes, ad-hoc seal)
# and refuses a tampered or malformed handoff. Uses a fake archive in a scratch git repo;
# signs nothing with a real identity. Usage: scripts/test-release-handoff.sh
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
V=1.2.3
PASS=0; FAILN=0
ok() { PASS=$((PASS+1)); echo "ok   $1"; }
bad() { FAILN=$((FAILN+1)); echo "FAIL $1"; [ -f "$T/out" ] && cat "$T/out"; }

# A scratch repo holding only the script, with a commit for the stamp.
R="$T/repo"; mkdir -p "$R/scripts"
cp "$ROOT/scripts/release-handoff.sh" "$R/scripts/"
git -C "$R" init -q
git -C "$R" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m one
git -C "$R" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m two
STAMP="$V $(git -C "$R" rev-list --count HEAD) $(git -C "$R" rev-parse HEAD)"

# A fake archive: an app with a versioned framework, its symlinks and an executable.
make_build() {  # make_build DIR
  local app="$1/build/release/FSearch.xcarchive/Products/Applications/FSearch.app"
  local fw="$app/Contents/Frameworks/X.framework"
  rm -rf "$1/build"
  mkdir -p "$fw/Versions/A/Resources" "$app/Contents/MacOS" "$1/build/sbom"
  # A Mach-O executable: a script's ad-hoc signature would live in extended attributes,
  # which pack leaves out; the app's binaries carry theirs inside the file.
  cp /usr/bin/true "$app/Contents/MacOS/FSearch"; chmod 755 "$app/Contents/MacOS/FSearch"
  cp /usr/bin/true "$fw/Versions/A/X"
  /usr/libexec/PlistBuddy -c "Add CFBundleIdentifier string test.x" -c "Add CFBundleExecutable string X" \
    -c "Add CFBundlePackageType string FMWK" "$fw/Versions/A/Resources/Info.plist" >/dev/null
  ln -s A "$fw/Versions/Current"
  ln -s Versions/Current/X "$fw/X"
  ln -s Versions/Current/Resources "$fw/Resources"
  printf '%s\n' "$STAMP" > "$1/build/release/prepared"
  printf '{"bomFormat":"CycloneDX"}' > "$1/build/sbom/fsearch-daemon-v$V.cdx.json"
  # Ad-hoc, inside-out, as release.sh --prepare leaves the archive.
  /usr/bin/codesign -s - --force "$fw" 2>/dev/null && /usr/bin/codesign -s - --force "$app" 2>/dev/null \
    && /usr/bin/codesign --verify --deep --strict "$app" 2>/dev/null || { echo "could not ad-hoc sign the fake app" >&2; exit 1; }
  # Detritus codesign --strict rejects; pack must leave it out.
  xattr -wx com.apple.FinderInfo 5445585474747874000000000000000000000000000000000000000000000000 "$fw/Versions/A/X"
}
pack() { (cd "$R" && rm -f "$T/h.tgz" && bash scripts/release-handoff.sh pack $V "$T/h.tgz") 2>"$T/out"; }
unpack() {  # unpack SHA -> rc
  (cd "$R" && rm -rf build && bash scripts/release-handoff.sh unpack $V "$T/h.tgz" "$1") >"$T/out" 2>&1
}
# repack DIR: tar DIR/build by hand (to craft bad handoffs), print its SHA-256.
repack() { (cd "$1" && /usr/bin/tar --no-mac-metadata -czf "$T/h.tgz" build) && shasum -a 256 < "$T/h.tgz" | cut -d' ' -f1; }
expect_refused() {  # name sha
  if unpack "$2"; then bad "$1 (accepted)"; elif [ -e "$R/build/release" ]; then bad "$1 (left build/release)"; else ok "$1"; fi
}

make_build "$R"
SHA=$(pack) || { bad "pack"; echo "$FAILN failed"; exit 1; }
[[ "$SHA" =~ ^[0-9a-f]{64}$ ]] && ok "pack prints only the SHA-256" || bad "pack output: '$SHA'"
rm -rf "$R/build"
if unpack "$SHA"; then
  APP="$R/build/release/FSearch.xcarchive/Products/Applications/FSearch.app"
  FW="$APP/Contents/Frameworks/X.framework"
  [ "$(readlink "$FW/Versions/Current")" = A ] && [ -L "$FW/X" ] && ok "symlinks survive" || bad "symlinks lost"
  [ -x "$APP/Contents/MacOS/FSearch" ] && ok "modes survive" || bad "executable bit lost"
  # macOS adds com.apple.provenance to every new file; nothing else may come across.
  [ -z "$(xattr "$FW/Versions/A/X" | grep -vx com.apple.provenance)" ] && ok "no extended attributes carried" || bad "xattrs carried"
  /usr/bin/codesign --verify --deep --strict "$APP" 2>"$T/out" && ok "ad-hoc seal verifies" || bad "codesign --verify"
  [ -f "$R/build/sbom/fsearch-daemon-v$V.cdx.json" ] && ok "SBOM unpacked" || bad "SBOM missing"
else bad "good handoff unpacks"; fi
( cd "$R" && bash scripts/release-handoff.sh unpack $V "$T/h.tgz" "$SHA" ) >"$T/out" 2>&1 \
  && bad "existing build/release accepted" || ok "existing build/release refused"

expect_refused "wrong SHA-256 refused" "$(printf '0%.0s' {1..64})"
printf 'x' >> "$T/h.tgz"; expect_refused "changed handoff refused" "$SHA"

M="$T/m"
make_build "$M"; printf 'old\n' > "$M/build/release/prepared"
expect_refused "stamp of another commit refused" "$(repack "$M")"
make_build "$M"; printf 'x' > "$M/build/release/extra"
expect_refused "extra file refused" "$(repack "$M")"
make_build "$M"; ln -s /etc "$M/build/release/FSearch.xcarchive/abs"
expect_refused "absolute symlink refused" "$(repack "$M")"
make_build "$M"; ln -s ../../.. "$M/build/release/FSearch.xcarchive/up"
expect_refused "'..' symlink refused" "$(repack "$M")"
make_build "$M"; ln "$M/build/release/prepared" "$M/build/release/FSearch.xcarchive/hard"
expect_refused "hard link refused" "$(repack "$M")"
# tar run as a user drops set-id bits on extraction; the script also refuses any left.
make_build "$M"; chmod u+s "$M/build/release/FSearch.xcarchive/Products/Applications/FSearch.app/Contents/MacOS/FSearch"
if ! unpack "$(repack "$M")"; then ok "set-id bit refused"
elif [ -z "$(find "$R/build" -perm -4000)" ]; then ok "set-id bit stripped"
else bad "set-id bit kept"; fi

echo "$PASS passed, $FAILN failed"
[ "$FAILN" -eq 0 ]
