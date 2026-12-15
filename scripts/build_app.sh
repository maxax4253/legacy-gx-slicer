#!/bin/zsh
# Builds "build/Legacy GX Slicer.app" (release). Ad-hoc signed for running on this Mac; scripts/package.sh
# signs it properly and makes the .dmg for other people.
set -euo pipefail
cd "${0:A:h}/.."
source scripts/env.sh
# A failed build must stop here, not package the previous binary.
if ! swift build -c release --product LegacyGXSlicer > build.log 2>&1; then
    grep -E "error" build.log | grep -v "search path" | sort -u | head -20
    echo "Build failed (full log: build.log)"; exit 1
fi
bin=$(swift build -c release --show-bin-path)/LegacyGXSlicer
app="build/Legacy GX Slicer.app"
rm -rf $app
mkdir -p $app/Contents/MacOS $app/Contents/Resources
cp $bin $app/Contents/MacOS/LegacyGXSlicer
cp Resources/Info.plist $app/Contents/Info.plist
cp Resources/AppIcon.icns $app/Contents/Resources/

# CuraEngine (AGPL-3.0) runs as a separate helper program. Its libraries sit next to it
# (it finds them through @loader_path); its setting definitions go in Resources.
v=vendor/curaengine
[[ -x $v/CuraEngine ]] || { echo "vendor/curaengine/CuraEngine is missing; see vendor/curaengine/README.md"; exit 1; }
mkdir -p $app/Contents/Helpers $app/Contents/Resources/curaengine/definitions
cp $v/CuraEngine $v/*.dylib $app/Contents/Helpers/
cp $v/definitions/*.def.json $app/Contents/Resources/curaengine/definitions/
cp $v/README.md $app/Contents/Resources/curaengine/ 2>/dev/null || true

# Licence texts and notices that must travel with CuraEngine (Help › Third-Party Licences).
mkdir -p $app/Contents/Resources/Licenses
cp licenses/*.txt $app/Contents/Resources/Licenses/

codesign --force --sign - $app >/dev/null
echo "Built $app"
