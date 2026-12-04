#!/usr/bin/env bash
# Build the Windows desktop client with the review fixes applied, then
# restore pubspec.lock if the public Flutter mirror rewrote it.
#
# Usage (from anywhere):
#   bash tooling/build-review-fixes.sh [debug|release]
#
# Output exe:
#   debug   -> app/build/windows/x64/runner/Debug/dsh_app.exe
#   release -> app/build/windows/x64/runner/Release/dsh_app.exe
set -uo pipefail

ROOT=$(CDPATH= cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
APP="$ROOT/app"
FLUTTER=${FLUTTER:-/c/flutter/bin/flutter}
mode=${1:-debug}

case "$mode" in
  debug|release) ;;
  *) echo "usage: $0 [debug|release]" >&2; exit 1 ;;
esac

cd "$APP" || exit 1

echo "=== flutter analyze (only error/warning block the build) ==="
# `flutter analyze` exits non-zero for any issue, including the 1600+ info-level
# deprecated_member_use notices this SDK emits. Treat only errors/warnings as
# blocking, which is what the project's verification contract checks.
report=$("$FLUTTER" analyze 2>&1)
blocking=$(printf '%s\n' "$report" | grep -cE '^[[:space:]]*(error|warning) -' || true)
printf '%s\n' "$report" | tail -3
if (( blocking > 0 )); then
  printf '%s\n' "$report" | grep -E '^[[:space:]]*(error|warning) -' | head -20
  echo "=== ANALYZE FAILED: $blocking error/warning ==="
  exit 1
fi
echo "analyze: 0 error/warning (info notices ignored)"

echo "=== flutter build windows --$mode ==="
"$FLUTTER" build windows "--$mode" -t lib/main_desktop.dart
rc=$?

# The Flutter mirror may rewrite pubspec.lock during pub get; the reviewed
# change set does not include it.
cd "$ROOT" || exit 1
git checkout -- app/pubspec.lock 2>/dev/null

if (( rc != 0 )); then
  echo "=== BUILD FAILED (exit $rc) ==="
  exit "$rc"
fi

case "$mode" in
  debug) dir=Debug ;;
  release) dir=Release ;;
esac
exe="$APP/build/windows/x64/runner/$dir/dsh_app.exe"
echo "=== BUILD OK ==="
ls -l "$exe"
