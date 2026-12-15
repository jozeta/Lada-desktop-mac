#!/usr/bin/env bash
# Signs a built Lada.app for physical USB passthrough (macOS 27, AccessoryAccess): embeds a
# Developer ID provisioning profile that grants com.apple.developer.accessory-access.usb and signs
# with Lada.entitlements plus that entitlement and the profile's application and team identifiers.
#
#   Scripts/sign-usb.sh path/to/Lada.app path/to/profile.provisionprofile ["Developer ID Application: …"]
#
# Scripts/package-app.sh calls it when LADA_USB_PROFILE is set (and notarizes afterwards; a
# standalone run doesn't notarize). The profile is checked first, because
# an app whose restricted entitlements don't match its embedded profile won't launch at all:
# its application identifier must be TEAM.<the app's CFBundleIdentifier>, it must grant the USB
# entitlement, it must not have expired, and it must list the signing certificate.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(dirname "${SCRIPT_DIR}")"
USB_ENTITLEMENT="com.apple.developer.accessory-access.usb"

APP_BUNDLE="${1:?usage: sign-usb.sh <Lada.app> <profile.provisionprofile> [identity]}"
PROFILE="${2:?usage: sign-usb.sh <Lada.app> <profile.provisionprofile> [identity]}"
IDENTITY="${3:-${CODESIGN_IDENTITY:-}}"

fail() { echo "Error: $*" >&2; exit 1; }

[[ -d "${APP_BUNDLE}/Contents" ]] || fail "No app bundle at ${APP_BUNDLE}."
[[ -f "${PROFILE}" ]] || fail "No provisioning profile at ${PROFILE}."

if [[ -z "${IDENTITY}" ]]; then
  IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | grep -m1 'Developer ID Application:' | sed -E 's/.*"([^"]+)".*/\1/' || true)"
fi
[[ -n "${IDENTITY}" ]] || fail "No Developer ID Application identity in the keychain."

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "${WORK_DIR}"' EXIT
DECODED="${WORK_DIR}/profile.plist"
ENTITLEMENTS="${WORK_DIR}/Lada-usb.entitlements"

security cms -D -i "${PROFILE}" > "${DECODED}" 2>/dev/null || fail "${PROFILE} is not a signed provisioning profile."

plist() { /usr/libexec/PlistBuddy -c "Print :$1" "${DECODED}" 2>/dev/null || true; }

TEAM_ID="$(plist 'TeamIdentifier:0')"
APP_IDENTIFIER="$(plist 'Entitlements:com.apple.application-identifier')"
GRANTS_USB="$(plist "Entitlements:${USB_ENTITLEMENT}")"
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "${APP_BUNDLE}/Contents/Info.plist")"

[[ "${TEAM_ID}" =~ ^[A-Z0-9]{10}$ ]] || fail "The profile has no valid team identifier."
[[ "${APP_IDENTIFIER}" == "${TEAM_ID}.${BUNDLE_ID}" ]] \
  || fail "The profile is for ${APP_IDENTIFIER:-no App ID}, but the app is ${TEAM_ID}.${BUNDLE_ID}. Make a profile for the App ID ${BUNDLE_ID}."
[[ "${GRANTS_USB}" == "true" ]] \
  || fail "The profile doesn't grant ${USB_ENTITLEMENT}. Enable Claim USB Accessory on the App ID and make the profile again."

# The identity may be a full or partial certificate name, or a SHA-1 hash, as codesign takes it.
# It is resolved to the one matching certificate the profile lists (two certificates of the same
# name, as during a renewal, are told apart that way), and signing uses that certificate's hash.
CANDIDATES="$(security find-identity -v -p codesigning 2>/dev/null \
  | awk -v want="${IDENTITY}" 'match($0, /"[^"]+"/) {
      name = substr($0, RSTART + 1, RLENGTH - 2)
      if (toupper($2) == toupper(want) || index(name, want) > 0) print $2
    }' || true)"
[[ -n "${CANDIDATES}" ]] || fail "The identity \"${IDENTITY}\" isn't in the keychain."
# Expiry and certificate are checked with plistlib: PlistBuddy can't hand over the raw certificate data.
IDENTITY_SHA1="$(python3 -I - "${DECODED}" "${CANDIDATES}" <<'PY'
import datetime, hashlib, plistlib, sys
with open(sys.argv[1], "rb") as handle:
    profile = plistlib.load(handle)
expiry = profile.get("ExpirationDate")
if expiry is None or expiry <= datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None):
    sys.exit("Error: the provisioning profile has expired.")
listed = {hashlib.sha1(cert).hexdigest().upper() for cert in profile.get("DeveloperCertificates", [])}
matches = sorted({c.upper() for c in sys.argv[2].split()} & listed)
if not matches:
    sys.exit("Error: the profile doesn't list the signing certificate. Make it again with this Developer ID certificate.")
if len(matches) > 1:
    sys.exit("Error: several certificates in the keychain match and the profile lists them all. Name one by its SHA-1 hash.")
print(matches[0])
PY
)" || exit 1

# Lada.entitlements plus the USB entitlement and the identifiers the profile vouches for.
cp "${PROJECT_ROOT}/Lada/Resources/Lada.entitlements" "${ENTITLEMENTS}"
/usr/libexec/PlistBuddy \
  -c "Add :${USB_ENTITLEMENT} bool true" \
  -c "Add :com.apple.application-identifier string ${APP_IDENTIFIER}" \
  -c "Add :com.apple.developer.team-identifier string ${TEAM_ID}" \
  "${ENTITLEMENTS}" >/dev/null

echo "==> Embedding the provisioning profile and signing ${APP_BUNDLE} for USB passthrough..."
cp "${PROFILE}" "${APP_BUNDLE}/Contents/embedded.provisionprofile"
codesign --force --options runtime --timestamp \
  --entitlements "${ENTITLEMENTS}" \
  --sign "${IDENTITY_SHA1}" \
  "${APP_BUNDLE}"

codesign --verify --strict --verbose=2 "${APP_BUNDLE}"
# Read in full first: grep -q quitting early could make codesign fail on a closed pipe.
SIGNED_ENTITLEMENTS="$(codesign --display --entitlements - --xml "${APP_BUNDLE}" 2>/dev/null || true)"
[[ "${SIGNED_ENTITLEMENTS}" == *"${USB_ENTITLEMENT}"* ]] || fail "The signed app doesn't carry ${USB_ENTITLEMENT}."
echo "==> Signed ${APP_BUNDLE} with ${USB_ENTITLEMENT} (${APP_IDENTIFIER})."
echo "    A new signature drops an earlier notarization: notarize and staple again before handing the app on."
