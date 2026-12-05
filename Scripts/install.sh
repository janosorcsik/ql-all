#!/bin/bash
#
# Installs QLAll.app into /Applications and registers its Quick Look
# extensions. No Xcode needed. The app is the one beside this script (a
# `make dist` zip) unless a path is given: `install.sh [path/to/QLAll.app]`,
# which is how `make install` calls it.
#
# The app is ad-hoc signed and not notarized (personal use), so Gatekeeper
# would refuse it while the download quarantine flag is set — `xattr -cr`
# clears that. Then: unregister whatever was there, copy, register, kick
# Quick Look.
#
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="${1:-$HERE/QLAll.app}"
DEST="/Applications/QLAll.app"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

[ -d "$SRC" ] || { echo "QLAll.app not found: $SRC"; exit 1; }
[ "$(uname -m)" = "arm64" ] || { echo "QLAll is built for Apple Silicon only"; exit 1; }

echo "==> removing previous registrations"
# Every copy Launch Services knows under our bundle IDs — the old install,
# a build folder, a stale zip — not just $DEST. An entry pointing at a path
# that no longer exists makes ExtensionKit refuse to launch the new one
# ("not found in LS database"), and it silently wins over a valid entry.
# `pluginkit -m -v` ends each line with a tab and the bundle path; split on
# tabs and read line by line so a path with spaces survives. (`pluginkit -r`
# only takes paths — there is no remove-by-identifier.)
pluginkit -m -v 2>/dev/null | awk -F'\t' '/dev\.local\.qlall\./ {print $NF}' | while IFS= read -r path; do
    [ -d "$path" ] && pluginkit -r "$path" >/dev/null 2>&1 || true
done
if [ -d "$DEST" ]; then
    "$LSREGISTER" -u "$DEST" >/dev/null 2>&1 || true
    rm -rf "$DEST"
fi

echo "==> installing to $DEST"
cp -R "$SRC" "$DEST"
xattr -cr "$DEST"
"$LSREGISTER" -f "$DEST" >/dev/null 2>&1 || true

echo "==> registering extensions"
for pass in 1 2; do
    for p in "$DEST"/Contents/PlugIns/*.appex; do
        [ -d "$p" ] || continue
        pluginkit -a "$p" >/dev/null 2>&1 || true
        id="$(plutil -extract CFBundleIdentifier raw -o - "$p/Contents/Info.plist" 2>/dev/null || true)"
        [ -n "$id" ] && pluginkit -e use -i "$id" >/dev/null 2>&1 || true
    done
    [ "$pass" = 1 ] && sleep 1
done
# Transmission's preview claims .torrent too; disable it (the app stays)
# so which preview wins is not left to chance.
for id in org.m0k.transmission.QuickLookExtension; do
    pluginkit -m -i "$id" 2>/dev/null | grep -q . && pluginkit -e ignore -i "$id" >/dev/null 2>&1 || true
done

echo "==> reloading Quick Look"
qlmanage -r >/dev/null 2>&1 || true
qlmanage -r cache >/dev/null 2>&1 || true
pkill -9 -f com.apple.quicklook.ThumbnailsAgent >/dev/null 2>&1 || true
pkill -9 -f QuickLookUIService >/dev/null 2>&1 || true
pkill -9 -f "$DEST/Contents/PlugIns/" >/dev/null 2>&1 || true

echo ""
pluginkit -m 2>/dev/null | grep qlall || true
echo ""
echo "Done. If Finder still shows the generic preview for a type, log out and back in once."
