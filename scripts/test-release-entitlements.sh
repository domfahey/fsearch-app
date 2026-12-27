#!/usr/bin/env bash
# Checks that release.sh's entitlement check refuses every entitlement that weakens the
# hardened runtime, and a binary whose entitlements can't be read. Runs the check's own
# lines from release.sh on a fake app, signed only ad hoc. Usage: scripts/test-release-entitlements.sh
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT
PASS=0; FAILN=0
ok() { PASS=$((PASS+1)); echo "ok   $1"; }
bad() { FAILN=$((FAILN+1)); echo "FAIL $1" >&2; cat "$T/out" >&2; }

CHECK=$(sed -n '/^BAD_ENT=/,/^done < <(find/p' "$ROOT/scripts/release.sh")
case "$CHECK" in
  BAD_ENT=*"done < <(find"*) ;;
  *) echo "could not find the entitlement check in scripts/release.sh" >&2; exit 1 ;;
esac
export CHECK

APP="$T/FSearch.app"; BIN="$APP/Contents/MacOS/FSearch"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
echo "not code" > "$APP/Contents/Resources/notes.txt"
sign_with() {  # sign_with [ENTITLEMENT]: a fresh Mach-O, ad-hoc signed
  cp /usr/bin/true "$BIN"
  if [ $# -eq 0 ]; then /usr/bin/codesign -s - --force "$BIN" 2>"$T/out" && return
  else
    printf '<plist version="1.0"><dict><key>%s</key><true/></dict></plist>' "$1" > "$T/ent.plist"
    /usr/bin/codesign -s - --force --entitlements "$T/ent.plist" "$BIN" 2>"$T/out" && return
  fi
  echo "could not ad-hoc sign the fake app" >&2; cat "$T/out" >&2; exit 1
}
check() {
  # shellcheck disable=SC2016  # expanded by the inner shell
  APP="$APP" /bin/bash -c 'set -euo pipefail; fail() { echo "release.sh: $*" >&2; exit 1; }; eval "$CHECK"' >"$T/out" 2>&1
}
expect_refused() {  # name message
  if check; then bad "$1 (accepted)"
  elif grep -qF "$2" "$T/out"; then ok "$1"
  else bad "$1 (wrong error)"; fi
}

sign_with
if check; then ok "app without entitlements accepted"; else bad "app without entitlements refused"; fi
sign_with com.apple.security.automation.apple-events
if check; then ok "harmless entitlement accepted"; else bad "harmless entitlement refused"; fi
for e in get-task-allow cs.allow-jit cs.allow-unsigned-executable-memory cs.disable-executable-page-protection \
  cs.disable-library-validation cs.allow-dyld-environment-variables; do
  sign_with "com.apple.security.$e"
  expect_refused "$e refused" "forbidden entitlement in $BIN"
done
sign_with
/usr/bin/codesign --remove-signature "$BIN" 2>"$T/out" || { echo "could not unsign the fake app" >&2; exit 1; }
expect_refused "unreadable entitlements refused" "could not read the entitlements of $BIN"

echo "$PASS passed, $FAILN failed"
[ "$FAILN" -eq 0 ]
