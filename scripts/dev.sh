#!/bin/zsh
# Fast iteration loop: debug build → swap binary into the existing app bundle → relaunch.
# Use scripts/build.sh (slow, full CEF bundle + icon + deep verification) only for final checks.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c debug --product OmpDesktop

if pgrep -f "Omp.app/Contents/MacOS/Omp" >/dev/null; then
  osascript -e 'tell application "Omp" to quit' >/dev/null 2>&1 || true
  for _ in {1..30}; do
    pgrep -f "Omp.app/Contents/MacOS/Omp" >/dev/null || break
    sleep 0.2
  done
  pgrep -f "Omp.app/Contents/MacOS/Omp" >/dev/null && { echo "Omp 仍在退出保存中，稍后再试"; exit 1 }
fi

cp .build/debug/OmpDesktop dist/Omp.app/Contents/MacOS/Omp
rsync -a Sources/OmpDesktop/Resources/ dist/Omp.app/Contents/Resources/OmpDesktop_OmpDesktop.bundle/Contents/Resources/Resources/
# Keep the same stable identity as scripts/build.sh so macOS TCC folder grants
# survive the dev loop. Ad-hoc signing changes the designated requirement and
# makes the system ask for Downloads/Documents access again.
SIGN_IDENTITY="${OMP_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | sed -n '1s/^[^"]*"\([^"]*\)".*/\1/p')}"
[[ -n "$SIGN_IDENTITY" ]] || SIGN_IDENTITY="-"
if [[ "$SIGN_IDENTITY" != "-" ]]; then
  /usr/bin/codesign --force --deep --sign "$SIGN_IDENTITY" \
    --preserve-metadata=entitlements,requirements,flags dist/Omp.app >/dev/null 2>&1
else
  /usr/bin/codesign --force --sign - dist/Omp.app/Contents/MacOS/Omp >/dev/null 2>&1 || true
fi
open dist/Omp.app --args --dev-resources "$PWD/Sources/OmpDesktop/Resources"
echo "dev: $(stat -f '%Sm' dist/Omp.app/Contents/MacOS/Omp)"
