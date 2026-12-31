#!/bin/zsh
# Builds build/Muesca.app. Needs only the Command Line Tools.
#   ./build-app.sh           build
#   ./build-app.sh install   build and copy to /Applications
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release --product Muesca
app=build/Muesca.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/Muesca" "$app/Contents/MacOS/"
cp Resources/Info.plist "$app/Contents/"
cp -R Resources/metal.jpg Resources/metal-dark.jpg Resources/Fonts "$app/Contents/Resources/"
# Ad hoc signature: enough to run on this Mac.
codesign --force --sign - "$app"
echo "Built $app"

if [[ "${1:-}" == install ]]; then
    rm -rf /Applications/Muesca.app
    cp -R "$app" /Applications/
    echo "Installed /Applications/Muesca.app"
fi
