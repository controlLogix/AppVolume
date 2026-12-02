#!/bin/zsh
# Builds AppVolume.app (release) and ad-hoc signs it. Pass --install to copy it to ~/Applications.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
APP=build/AppVolume.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$(swift build -c release --show-bin-path)/AppVolume" "$APP/Contents/MacOS/"
cp Info.plist "$APP/Contents/"
codesign --force --sign - "$APP"
echo "Built $APP"

if [[ "${1:-}" == "--install" ]]; then
  mkdir -p ~/Applications
  rm -rf ~/Applications/AppVolume.app
  cp -R "$APP" ~/Applications/
  echo "Installed ~/Applications/AppVolume.app"
fi
