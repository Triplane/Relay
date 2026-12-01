#!/bin/bash
# Rebuilds Relay/Resources/Scripting/relay-vendor-*.js and
# relay-vendor-licenses.txt from the pinned packages in package-lock.json, and
# refreshes the built-files table in VENDOR.md. See VENDOR.md.
#
#   ./build.sh            npm ci, bundle, then verify in JavaScriptCore
#   ./build.sh --no-ci    reuse the existing node_modules
set -euo pipefail
cd "$(dirname "$0")"

if [ "${1:-}" != "--no-ci" ]; then
  # Install scripts aren't needed: esbuild's binary comes from its
  # platform-specific optional dependency.
  command npm ci --ignore-scripts --no-audit --no-fund
fi

node build.mjs
if ! output="$(./verify.sh 2>&1)"; then
  echo "$output"
  exit 1
fi
echo "Verification passed in JavaScriptCore (run ./verify.sh for the full report)."
