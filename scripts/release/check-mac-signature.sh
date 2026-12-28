#!/usr/bin/env bash
# Checks that macOS will start an app signed with Developer ID that carries a
# provisioning profile. macOS does not start one whose profile is another
# app's, another certificate's or out of date, and codesign finds nothing
# wrong with it.
#
#   scripts/release/check-mac-signature.sh dist/AgentTerm.app
#   scripts/release/check-mac-signature.sh --report <file>   # only judge what syspolicy_check wrote
#
# The profile is compared with the app here, and then Apple's syspolicy_check
# is asked. On GitHub's runners its XProtect part fails with an error of its
# own ("Internal Xprotect Error"), which says nothing about the app: that one
# is told and let through. Apple looks for malware when it notarizes the app.
set -euo pipefail

fail() { echo "check-mac-signature.sh: $*" >&2; exit 1; }

# How many lines of the report $1 match $2.
count() { grep -cE "$2" "$1" || true; }

# Stops on an error that keeps the app from being given to others. That it is
# not notarized yet, a "Notary Error", is none.
judge() {
    local report=$1 errors internal
    errors=$(count "$report" '^[[:space:]]*Type: Distribution Error[[:space:]]*$')
    internal=$(count "$report" '^Internal Xprotect Error[[:space:]]*$')
    if [ "$errors" -gt "$internal" ]; then
        cat "$report" >&2
        fail "macOS would not start the app: see the report above"
    fi
    [ "$internal" -eq 0 ] || echo "warning: syspolicy_check could not ask XProtect on this Mac (Internal Xprotect Error); the rest of its report has nothing against the app"
}

if [ "${1:-}" = "--report" ]; then
    [ -f "${2:-}" ] || fail "usage: check-mac-signature.sh --report <file>"
    judge "$2"
    exit 0
fi

APP=${1:-}
[ -d "$APP" ] || fail "usage: check-mac-signature.sh <app>"
APP=$(cd "$APP" && pwd)
EMBEDDED=$APP/Contents/embedded.provisionprofile
[ -f "$EMBEDDED" ] || fail "$APP has no provisioning profile"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
PROFILE=$WORK/profile.plist
ENTITLEMENTS=$WORK/entitlements.plist
security cms -D -i "$EMBEDDED" -o "$PROFILE" || fail "$EMBEDDED cannot be read"
codesign -d --entitlements "$ENTITLEMENTS" --xml "$APP" 2>/dev/null || fail "$APP is not signed"
[ -s "$ENTITLEMENTS" ] || fail "$APP is signed with no entitlements"

value() { plutil -extract "$2" raw -o - "$1" 2>/dev/null || true; }

# The identifier and the team: the profile's are the app's.
BUNDLE_ID=$(value "$APP/Contents/Info.plist" CFBundleIdentifier)
TEAM=$(value "$PROFILE" 'TeamIdentifier.0')
[ -n "$BUNDLE_ID" ] && [ -n "$TEAM" ] || fail "the app's identifier or the profile's team cannot be read"
for file in "$PROFILE:Entitlements." "$ENTITLEMENTS:"; do
    plist=${file%%:*} prefix=${file#*:}
    whose=$([ "$plist" = "$PROFILE" ] && echo "the profile" || echo "the signature")
    found=$(value "$plist" "${prefix}com\.apple\.application-identifier")
    [ "$found" = "$TEAM.$BUNDLE_ID" ] || fail "$whose is of ${found:-no app}, not of $TEAM.$BUNDLE_ID"
    found=$(value "$plist" "${prefix}com\.apple\.developer\.team-identifier")
    [ "$found" = "$TEAM" ] || fail "$whose is of the team ${found:-none}, not of $TEAM"
done

# Both are written as 2044-12-22T09:15:02Z, which sorts as text.
EXPIRES=$(value "$PROFILE" ExpirationDate)
[[ "$EXPIRES" > "$(date -u +%Y-%m-%dT%H:%M:%SZ)" ]] || fail "the profile expired on ${EXPIRES:-an unknown date}"

# The certificate the app is signed with is one the profile names.
codesign -d --extract-certificates="$WORK/certificate" "$APP" 2>/dev/null || true
[ -s "$WORK/certificate0" ] || fail "$APP is signed with no certificate"
SIGNED_WITH=$(base64 -i "$WORK/certificate0" | tr -d '\n')
CERTIFICATES=$(value "$PROFILE" DeveloperCertificates)
known=0
for ((index = 0; index < ${CERTIFICATES:-0}; index++)); do
    [ "$(value "$PROFILE" "DeveloperCertificates.$index" | tr -d '[:space:]')" != "$SIGNED_WITH" ] || known=1
done
[ "$known" -eq 1 ] || fail "the profile is not for the certificate the app is signed with"

# It exits with an error for an app not notarized yet, so what it wrote is
# what counts; having written nothing to go by is no pass.
status=0
syspolicy_check notary-submission "$APP" >"$WORK/report" 2>&1 || status=$?
if [ "$status" -ne 0 ] && [ "$(count "$WORK/report" '^[[:space:]]*Type: ')" -eq 0 ]; then
    cat "$WORK/report" >&2
    fail "syspolicy_check failed with $status and named no error"
fi
judge "$WORK/report"
echo "The profile fits $BUNDLE_ID and its certificate, until $EXPIRES"
