#!/bin/bash
# Smoke-tests the built Relay/Resources/Scripting/relay-vendor-*.js files in
# plain JavaScriptCore (no Node globals), through the same wrapper the app uses.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
out="$(cd "$here/../../Relay/Resources/Scripting" && pwd)"
jsc=/System/Library/Frameworks/JavaScriptCore.framework/Versions/Current/Helpers/jsc
status=0
if [ -x "$jsc" ]; then
  "$jsc" "$here/verify.js" -- "$out" || status=1
  echo
fi
osascript -l JavaScript "$here/verify.js" "$out" || status=1
exit $status
