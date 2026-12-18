#!/bin/zsh
# Makes build/LegacyGXSlicer-<version>.dmg for other Voxel owners.
#
#   ./scripts/package.sh                 ad-hoc signed: works, but other Macs show a security
#                                        warning (Privacy & Security › Open Anyway)
#   SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
#   NOTARY_PROFILE=legacygx ./scripts/package.sh
#                                        signed with your Developer ID, notarized by Apple and
#                                        stapled: opens on any Mac with no warning
#
# One-time setup for notarizing (needs a paid Apple Developer account):
#   xcrun notarytool store-credentials legacygx --apple-id YOU --team-id TEAMID
set -euo pipefail
cd "${0:A:h}/.."

identity=${SIGN_IDENTITY:-}
profile=${NOTARY_PROFILE:-}
[[ -n $profile && -z $identity ]] && { echo "NOTARY_PROFILE needs SIGN_IDENTITY (a Developer ID Application certificate)"; exit 1; }
[[ -n $identity && $identity != "Developer ID Application"* ]] && { echo "SIGN_IDENTITY must be a 'Developer ID Application' certificate (found: $identity)"; exit 1; }

./scripts/build_app.sh
app="build/Legacy GX Slicer.app"
version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" $app/Contents/Info.plist)
dmg=build/LegacyGXSlicer-$version.dmg

# --- Sign. CuraEngine and its libraries keep UltiMaker's own Developer ID signature (they are
# unmodified); only Legacy GX Slicer itself is signed here, with the hardened runtime Apple requires.
echo "Checking CuraEngine's signature…"
for f in $app/Contents/Helpers/*; do
    codesign --verify --strict "$f" || { echo "Bad signature: $f"; exit 1; }
done
if [[ -n $identity ]]; then
    codesign --force --options runtime --timestamp --sign "$identity" $app
else
    codesign --force --options runtime --sign - $app
fi
codesign --verify --deep --strict $app
echo "Signed: $(codesign -dv $app 2>&1 | grep -E '^(Authority|Signature)=' | head -1)"

# --- Disk image: the app, a shortcut to Applications, licences and a short read-me.
stage=build/dmg-stage
rm -rf $stage $dmg
mkdir -p $stage/Licences
cp -R $app $stage/
ln -s /Applications $stage/Applications
cp licenses/*.txt $stage/Licences/
cp LICENSE "$stage/Licences/Legacy GX Slicer (MIT).txt"
cat > "$stage/Read Me.txt" <<TXT
Legacy GX Slicer $version – slicing and printing for the Monoprice Voxel

Install: drag Legacy GX Slicer onto the Applications folder.
Needs a Mac with Apple silicon (M1 or later) and macOS 15 or later.

Legacy GX Slicer slices with CuraEngine 5.14.1 by UltiMaker (AGPL-3.0). Its source code:
https://github.com/Ultimaker/CuraEngine/tree/5.14.1
See the Licences folder for all third-party licences.

Legacy GX Slicer is not made by or affiliated with Monoprice, Flashforge or UltiMaker.
TXT
if [[ -z $identity ]]; then
    cat >> "$stage/Read Me.txt" <<TXT

First launch: this copy is not notarized by Apple, so macOS will refuse to open it at first.
Open System Settings › Privacy & Security, scroll down and click "Open Anyway" next to Legacy GX Slicer.
TXT
fi
hdiutil create -quiet -volname "Legacy GX Slicer $version" -srcfolder $stage -fs HFS+ -format UDZO -ov $dmg
rm -rf $stage
[[ -n $identity ]] && codesign --force --timestamp --sign "$identity" $dmg

# --- Notarize and staple, so Gatekeeper can check it even offline.
if [[ -n $profile ]]; then
    echo "Sending to Apple for notarization (usually a few minutes)…"
    xcrun notarytool submit $dmg --keychain-profile "$profile" --wait
    xcrun stapler staple $dmg
    spctl --assess --type open --context context:primary-signature -v $dmg
fi

shasum -a 256 $dmg | tee $dmg.sha256
echo "Made $dmg ($(du -h $dmg | cut -f1))"
