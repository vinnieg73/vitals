#!/bin/bash
# Builds Vitals.app. With --install, replaces /Applications/Vitals.app and opens it.
# Build output lives in ~/Library/Caches so Spotlight doesn't index a second copy of the app.
set -euo pipefail
cd "$(dirname "$0")/.."

SCRATCH="${VITALS_SCRATCH:-$HOME/Library/Caches/VitalsBuild}"   # override to build beside another build
INSTALL=0
case "${1:-}" in
  "") ;;
  --install) INSTALL=1 ;;
  *) echo "usage: scripts/build.sh [--install]" >&2; exit 2 ;;
esac

# The version lives in Support/Info.plist and nowhere else: two numbers ("1.0"), and the build number is
# major x 100 + minor (1.0 = 100, 1.1 = 101). Refuse a pair that doesn't fit before spending time on a build.
VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Support/Info.plist)"
BUILD="$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" Support/Info.plist)"
MAJOR="" MINOR=""
if [[ "$VERSION" =~ ^([0-9]+)\.([0-9]+)$ ]]; then MAJOR="${BASH_REMATCH[1]}" MINOR="${BASH_REMATCH[2]}"; fi
if [[ -z "$MAJOR" || ! "$BUILD" =~ ^[0-9]+$ ]] || (( 10#$MINOR >= 100 || 10#$MAJOR * 100 + 10#$MINOR != 10#$BUILD )); then
  echo "error: version $VERSION and build $BUILD don't fit (build = major x 100 + minor)" >&2; exit 1
fi
# The pages. Checked up front too: a build without them would install an app with blank windows.
for page in window popover help; do
  [[ -f "Resources/$page.html" ]] || { echo "error: Resources/$page.html is missing" >&2; exit 1; }
done

swift build -c release --scratch-path "$SCRATCH"
BIN="$(swift build -c release --scratch-path "$SCRATCH" --show-bin-path)"
APP="$SCRATCH/Vitals.app"

# App icon (all drawn by icon/make-icon.swift). The .icns is the light icon for older macOS; on macOS 26+
# Assets.car (compiled from icon/Vitals.icon) gives the light and Dark mode ("Graphite") versions.
# The dark and layer PNGs aren't committed: drawn here when missing (after editing the script: --force).
[[ -f icon/icon-1024-dark.png && -f icon/Vitals.icon/Assets/gauge-dark.png ]] || swift icon/make-icon.swift
# Both are redrawn only when the drawing changed (sips and actool take seconds, and the icon rarely changes).
ICONSET="$SCRATCH/AppIcon.iconset"
if [[ ! -s "$SCRATCH/AppIcon.icns" || icon/icon-1024.png -nt "$SCRATCH/AppIcon.icns" ]]; then
  rm -rf "$ICONSET"; mkdir -p "$ICONSET"
  for s in 16 32 128 256 512; do
    sips -z $s $s icon/icon-1024.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) icon/icon-1024.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$SCRATCH/AppIcon.icns"
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/web"
cp "$BIN/Vitals" "$APP/Contents/MacOS/"
cp Support/Info.plist "$APP/Contents/"
cp "$SCRATCH/AppIcon.icns" "$APP/Contents/Resources/"
# Needs Xcode 26+ (actool reads Icon Composer files); without it the app keeps the light .icns only.
ACTOOL_OUT="$SCRATCH/actool"
if [[ -s "$ACTOOL_OUT/Assets.car" && -z "$(find icon/Vitals.icon scripts/build.sh -newer "$ACTOOL_OUT/Assets.car" -print -quit)" ]]; then
  : # compiled from these very files last time
elif xcrun --find actool >/dev/null 2>&1 && rm -rf "$ACTOOL_OUT" && mkdir -p "$ACTOOL_OUT" \
   && xcrun actool icon/Vitals.icon --compile "$ACTOOL_OUT" \
     --app-icon Vitals --platform macosx --target-device mac --minimum-deployment-target 14.0 \
     --output-partial-info-plist "$ACTOOL_OUT/partial.plist" >"$ACTOOL_OUT/log.txt" 2>&1 \
   && [[ -f "$ACTOOL_OUT/Assets.car" ]]; then
  :
else
  rm -f "$ACTOOL_OUT/Assets.car"   # a half-written one must not count as compiled next time
fi
if [[ -s "$ACTOOL_OUT/Assets.car" ]]; then
  cp "$ACTOOL_OUT/Assets.car" "$APP/Contents/Resources/"
  /usr/libexec/PlistBuddy -c "Add :CFBundleIconName string Vitals" "$APP/Contents/Info.plist"
else
  echo "note: no Dark mode icon (actool couldn't compile icon/Vitals.icon; see $ACTOOL_OUT/log.txt)"
fi

# The pages. sample.js is only the fake feed a browser gets (the app never loads it), so it stays out of the app.
cp -R Resources/. "$APP/Contents/Resources/web/"
rm -f "$APP/Contents/Resources/web/sample.js"

codesign --force --sign - "$APP"
echo "Built $APP (version $VERSION)"

if [[ $INSTALL == 1 ]]; then
  DEST="/Applications/Vitals.app"
  # A full copy next to the build first: if that fails half way (disk full), nothing installed has been touched and
  # the old copy is still running. The step into /Applications is then a move (a rename when, as usual, it's the
  # same disk), so there's no moment with half an app there.
  STAGE="$SCRATCH/install"
  rm -rf "$STAGE"; mkdir -p "$STAGE"
  cp -R "$APP" "$STAGE/Vitals.app"
  # Quit the running copy the normal way (SIGTERM: it saves its charts and "today" totals) and wait for it to go.
  # If it won't, stop here: replacing the app under a running copy and starting the new one would make two.
  pkill -x Vitals || true
  for _ in $(seq 100); do pgrep -x Vitals >/dev/null || break; sleep 0.1; done
  if pgrep -x Vitals >/dev/null; then
    echo "error: Vitals didn't quit within 10 s, so nothing was installed. The old copy is still in /Applications; if it" \
         "has quit since, start it again with: open -g $DEST. Still running:" >&2
    pgrep -fl 'Vitals.app/Contents/MacOS/Vitals' >&2 || true
    exit 1
  fi
  # The old app is deleted, not moved aside: Login Items may follow a moved app, and must stay with this path.
  rm -rf "$DEST"
  if ! mv "$STAGE/Vitals.app" "$DEST"; then
    echo "error: couldn't move the new build into /Applications, and the old copy is gone. The new build is in" \
         "$STAGE/Vitals.app; put it there with: mv \"$STAGE/Vitals.app\" $DEST && open -g $DEST" >&2
    exit 1
  fi
  rm -rf "$STAGE"
  LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
  "$LSREGISTER" -f "$DEST" || true
  # -g: launch in the background, never take focus from Vinnie. `open` can fail with error -600 when it runs before
  # macOS has finished noting that the old copy quit (2026-11-10: the new build was in place, nothing was running),
  # so try up to 5 times, 2 s apart.
  opened=0
  for try in 1 2 3 4 5; do
    if open -g "$DEST"; then opened=1; break; fi
    echo "open failed (try $try of 5)" >&2
    [[ $try == 5 ]] || sleep 2
  done
  if [[ $opened != 1 ]]; then
    echo "error: the new build is in /Applications/Vitals.app but could not be started. Start it with: open -g /Applications/Vitals.app" >&2
    exit 1
  fi
  # ...and it must really be running: exactly one Vitals from /Applications (a test copy elsewhere doesn't count)
  N=0
  for _ in $(seq 50); do
    N="$(pgrep -f '^/Applications/Vitals.app/Contents/MacOS/Vitals' | wc -l | tr -d ' ' || true)"
    [[ "$N" != 0 ]] && break
    sleep 0.1
  done
  if [[ "$N" != 1 ]]; then
    echo "error: expected exactly one Vitals running from /Applications, found $N:" >&2
    pgrep -fl 'Vitals.app/Contents/MacOS/Vitals' >&2 || true
    exit 1
  fi
  echo "Installed to /Applications/Vitals.app (one copy running)"
fi
