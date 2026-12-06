#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
# A stable signing identity keeps macOS TCC grants (Downloads/Documents access)
# across rebuilds and launches. Ad-hoc signatures change on every build, so the
# system asks for folder access again each time.
# The cef build plugin cannot read the keychain from its sandbox, so bundle with
# an ad-hoc signature and re-sign the finished app with the stable identity.
# Override with OMP_SIGN_IDENTITY; set OMP_SIGN_IDENTITY=- to force ad-hoc.
SIGN_IDENTITY="${OMP_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | sed -n '1s/^[^"]*"\([^"]*\)".*/\1/p')}"
[[ -n "$SIGN_IDENTITY" ]] || SIGN_IDENTITY="-"
echo "Signing identity: $SIGN_IDENTITY"
swift package --allow-writing-to-package-directory --allow-network-connections all cef bundle \
  --product OmpDesktop --name Omp --config cefapp.json --sign - --configuration release
cp assets/Omp.icns dist/Omp.app/Contents/Resources/Omp.icns
python3 - <<'PY'
import plistlib
from pathlib import Path
path = Path('dist/Omp.app/Contents/Info.plist')
info = plistlib.loads(path.read_bytes())
info['CFBundleIconFile'] = 'Omp.icns'
path.write_bytes(plistlib.dumps(info))
PY
if [[ "$SIGN_IDENTITY" != "-" ]]; then
  /usr/bin/codesign --force --deep --sign "$SIGN_IDENTITY" \
    --preserve-metadata=entitlements,requirements,flags dist/Omp.app
fi
/usr/bin/codesign --verify --deep --strict dist/Omp.app
echo "Built: $PWD/dist/Omp.app"
