#!/bin/sh
# Ad-hoc signs a debug build with Lada.entitlements, so it may use the Virtualization framework
# (com.apple.security.virtualization). Without it, Virtual Machines refuse to start.
#
#   swift build && Scripts/sign-debug.sh            # signs .build/debug/Lada
#   Scripts/sign-debug.sh path/to/Lada              # signs another binary
set -eu

PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BINARY="${1:-${PROJECT_ROOT}/.build/debug/Lada}"
ENTITLEMENTS="${PROJECT_ROOT}/Lada/Resources/Lada.entitlements"

if [ ! -f "${BINARY}" ]; then
  echo "No binary at ${BINARY}. Run 'swift build' first." >&2
  exit 1
fi

codesign --force --sign - --entitlements "${ENTITLEMENTS}" "${BINARY}"
codesign --display --entitlements - "${BINARY}" 2>/dev/null | grep -q "com.apple.security.virtualization" \
  && echo "Signed ${BINARY} for virtualization."
