#!/bin/bash
# Builds the Mac app and installs it in /Applications, replacing an older copy.
#
#   Mac/install.sh                 build and install into /Applications
#   Mac/install.sh --to <folder>   install into that folder instead (for trying the script out)
#
# A copy running from the place it installs to is asked to quit first, as ⌘Q would; open the new one yourself
# afterwards. Any other copy (another folder, a test build) is left alone. The app is signed for this Mac only and
# never expires; it keeps the app identifier set in Config/Local.xcconfig, so its settings and library carry over.
# It remembers this folder, whose scripts/renew.sh its menu bar panel runs to renew the iPhone app: run this again
# after moving the folder.
set -euo pipefail

say() { printf '%s\n' "$*"; }
stop() { printf '\033[1m%s\033[0m\n' "$*" >&2; exit 1; }

destination="/Applications"
while [ $# -gt 0 ]; do
  case "$1" in
    --to) [ $# -ge 2 ] || stop "--to needs a folder."; destination="$2"; shift 2 ;;
    -h|--help) sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) stop "Unknown option: $1 (see --help)" ;;
  esac
done

root="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$destination" || stop "Could not make $destination."
destination="$(cd "$destination" && pwd)"
target="$destination/BoomBoom.app"
derived="$root/build/dd-mac-install"
built="$derived/Build/Products/Release/BoomBoom.app"

say "Building the Mac app (Release)..."
log="$derived.log"
# Built for this Mac's processor only and without its symbol table: about 6 MB instead of 32. BOOM_REPOSITORY goes into
# the app's Info.plist (BoomBoomRepository) before the build signs it; a build without it cannot renew anything.
if ! xcodebuild -project "$root/BoomBoom.xcodeproj" -scheme BoomBoomMac -configuration Release \
    -destination 'platform=macOS' -derivedDataPath "$derived" \
    ONLY_ACTIVE_ARCH=YES DEPLOYMENT_POSTPROCESSING=YES BOOM_REPOSITORY="$root" build >"$log" 2>&1; then
  grep -E "error:" "$log" | sort -u | head -20 >&2 || true
  stop "The build failed. The whole log is in $log."
fi
[ -d "$built" ] || stop "The build finished but $built is missing."

# Quits only the copy running from the place this replaces, found by its exact executable path (a path is not a
# pattern: brackets, dots and spaces are themselves), and waits up to 20 seconds for it to finish.
pid="$(BOOM_EXECUTABLE="$target/Contents/MacOS/BoomBoom" osascript -l JavaScript -e '
  ObjC.import("AppKit");
  const wanted = $.NSProcessInfo.processInfo.environment.objectForKey("BOOM_EXECUTABLE").js;
  const app = $.NSWorkspace.sharedWorkspace.runningApplications.js
    .find(a => !a.executableURL.isNil() && a.executableURL.path.js === wanted);
  app ? String(app.processIdentifier) : "";
')"
if [ -n "$pid" ]; then
  say "Asking the running BoomBoom to quit..."
  osascript -l JavaScript -e "ObjC.import('AppKit'); \$.NSRunningApplication.runningApplicationWithProcessIdentifier($pid).terminate" >/dev/null
  for _ in $(seq 1 40); do
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.5
  done
  kill -0 "$pid" 2>/dev/null && stop "BoomBoom did not quit. Quit it yourself, then run this again."
fi

# Moved next to the old one first, then swapped in, so a failed move never leaves no app at all. Moved and not copied:
# macOS lists every app it finds, and a copy left in the build folder would show up as a second BoomBoom.
staging="$destination/.BoomBoom-installing.app"
rm -rf "$staging"
mv "$built" "$staging"
rm -rf "$target"
mv "$staging" "$target"

identifier="$(defaults read "$target/Contents/Info" CFBundleIdentifier)"
version="$(defaults read "$target/Contents/Info" CFBundleShortVersionString)"
build="$(defaults read "$target/Contents/Info" CFBundleVersion)"
say "Installed BoomBoom $version ($build), $identifier, at $target."
