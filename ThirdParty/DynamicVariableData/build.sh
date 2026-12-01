#!/bin/bash
# Rebuilds Relay/Resources/DynamicVariables/relay-dynamic-data-en.json and
# relay-dynamic-data-licenses.txt from the pinned packages in package-lock.json,
# and refreshes the built-files table in VENDOR.md. See VENDOR.md.
#
#   ./build.sh            npm ci, then extract
#   ./build.sh --no-ci    reuse the existing node_modules
set -euo pipefail
cd "$(dirname "$0")"

if [ "${1:-}" != "--no-ci" ]; then
  command npm ci --ignore-scripts --no-audit --no-fund
fi

node build.mjs
