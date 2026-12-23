#!/bin/bash
# Builds the Mac app that other people download: build/release/BoomBoom.dmg. Installs and starts nothing.
#
#   Mac/package.sh
#
# It has the neutral identifier of Config/Base.xcconfig and none of Config/Local.xcconfig, cannot renew an iPhone app and
# never mentions it, and is for Apple silicon and macOS 26 or newer. It is signed ad hoc, without an Apple developer
# account: macOS asks each person once whether to open it. (Mac/install.sh makes your own copy, for this Mac.)
set -euo pipefail

say() { printf '%s\n' "$*"; }
stop() { printf '\033[1m%s\033[0m\n' "$*" >&2; exit 1; }

[ $# -eq 0 ] || { sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }

root="$(cd "$(dirname "$0")/.." && pwd)"
derived="$root/build/dd-package.noindex"
built="$derived/Build/Products/Release/BoomBoom.app"
image="$root/build/release/BoomBoom.dmg"
log="$derived.log"
identifier="$(awk -F' = ' '$1 == "BOOM_BUNDLE_ID" { print $2 }' "$root/Config/Base.xcconfig")"
[ -n "$identifier" ] || stop "Config/Base.xcconfig names no BOOM_BUNDLE_ID."

say "Building the Mac app for other people (Release)..."
mkdir -p "$derived"
# Settings given here win over Config/Local.xcconfig.
xcodebuild -project "$root/BoomBoom.xcodeproj" -scheme BoomBoomMac -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$derived" ARCHS=arm64 DEPLOYMENT_POSTPROCESSING=YES \
  BOOM_BUNDLE_ID="$identifier" BOOM_OWNER_DEFAULTS=NO BOOM_REPOSITORY= DEVELOPMENT_TEAM= build >"$log" 2>&1 || {
  grep -E "error:" "$log" | sort -u | head -20 >&2 || true
  stop "The build failed. The whole log is in $log."
}

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
app="$work/image/BoomBoom.app"
mkdir "$work/image"
ditto --noextattr --noqtn "$built" "$app"
info="$app/Contents/Info.plist"
# What only the copy that renews an iPhone app needs.
plutil -remove BoomBoomRepository "$info"
plutil -remove NSLocalNetworkUsageDescription "$info"
chmod -R u+rwX,go+rX,go-w "$app"
codesign --force --sign - "$app" 2>/dev/null

value() { plutil -extract "$1" raw -o - "$info"; }
codesign --verify --deep --strict "$app" || stop "The signature is not valid."
[ "$(value CFBundleIdentifier)" = "$identifier.mac" ] || stop "Wrong identifier: $(value CFBundleIdentifier)"
[ "$(value BoomOwnerDefaults)" = NO ] || stop "The app has the owner's defaults."
[ "$(value LSMinimumSystemVersion)" = 26.0 ] || stop "Wrong macOS version: $(value LSMinimumSystemVersion)"
[ "$(lipo -archs "$app/Contents/MacOS/BoomBoom")" = arm64 ] || stop "The app is not for Apple silicon alone."

# Nothing of this Mac may be in it: a home folder, the user's names, the signing team.
printf '%s\n' "$(id -un)" "$(id -F)" > "$work/names"
awk -F' *= *' '$1 == "DEVELOPMENT_TEAM" && $2 != "" { print $2 }' "$root"/Config/*.xcconfig >> "$work/names"
while IFS= read -r file; do
  strings -a - "$file" > "$work/strings"
  if LC_ALL=C grep -aF -m 3 /Users/ "$work/strings" || LC_ALL=C grep -aiwF -m 3 -f "$work/names" "$work/strings"; then
    stop "${file#"$app/"} says something about this Mac (above)."
  fi
done < <(find "$app" -type f)

ln -s /Applications "$work/image/Applications"
mkdir -p "$(dirname "$image")"
hdiutil create -quiet -ov -volname BoomBoom -srcfolder "$work/image" -fs HFS+ -format ULMO "$image"
hdiutil verify -quiet "$image" || stop "The disk image is damaged."

say "version  $(value CFBundleShortVersionString)"
say "build    $(value CFBundleVersion)"
say "size     $(stat -f %z "$image")"
say "sha256   $(shasum -a 256 "$image" | cut -d ' ' -f 1)"
say "file     $image"
