#!/bin/zsh
# Builds dist/TreeRing.app (Apple silicon and Intel) and dist/TreeRing-1.0.1.dmg.
set -euo pipefail
cd "${0:A:h}/.."
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
for arch in arm64 x86_64; do
  swift build -c release --triple $arch-apple-macosx13.0 --scratch-path .build/$arch >"$work/$arch.log" 2>&1 || { grep error "$work/$arch.log"; exit 1; }
done
app="$work/stage/TreeRing.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources"
bins() { for a in arm64 x86_64; do echo "$(swift build -c release --triple $a-apple-macosx13.0 --scratch-path .build/$a --show-bin-path 2>/dev/null)/$1"; done }
lipo -create ${(f)"$(bins TreeRing)"} -output "$app/Contents/MacOS/TreeRing"
lipo -create ${(f)"$(bins treering-scan)"} -output "$app/Contents/Helpers/treering-scan"
strip -x "$app/Contents/MacOS/TreeRing" "$app/Contents/Helpers/treering-scan" 2>/dev/null
cp packaging/Info.plist "$app/Contents/Info.plist"
swift packaging/icon.swift "$work/TreeRing.iconset"
iconutil -c icns "$work/TreeRing.iconset" -o "$app/Contents/Resources/TreeRing.icns"
# Without an Apple developer certificate only an ad hoc signature is possible.
codesign --force --options runtime --sign - --identifier app.treering.scan "$app/Contents/Helpers/treering-scan"
# The app checks this before it lets the helper run as administrator.
plutil -insert TreeRingHelperSHA256 -string "$(shasum -a 256 < "$app/Contents/Helpers/treering-scan" | cut -c1-64)" "$app/Contents/Info.plist"
codesign --force --options runtime --sign - "$app"
codesign --verify --deep --strict "$app"
ln -s /Applications "$work/stage/Applications"
mkdir -p dist; rm -rf dist/TreeRing.app dist/TreeRing-1.0.1.dmg
hdiutil create -quiet -volname TreeRing -srcfolder "$work/stage" -fs HFS+ -format UDZO dist/TreeRing-1.0.1.dmg
ditto "$app" dist/TreeRing.app
echo "built dist/TreeRing-1.0.1.dmg ($(du -h dist/TreeRing-1.0.1.dmg | cut -f1))"
