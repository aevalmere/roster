#!/bin/bash
# Installs Roster in ~/Applications. Read it first if you like: it is short.
set -euo pipefail
main() {
  local url="${ROSTER_URL:-https://github.com/aevalmere/roster/releases/latest/download}"
  local dest="$HOME/Applications" tmp
  [ "$(uname)" = Darwin ] || { echo "Roster only runs on macOS."; exit 1; }
  [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ] || { echo "Roster needs macOS 14 or later."; exit 1; }
  if ! xcode-select -p >/dev/null 2>&1; then
    echo "Roster needs Apple's Command Line Tools. Accept the prompt, then run this again."
    xcode-select --install || true; exit 1
  fi
  if pgrep -f 'Roster.app/Contents/MacOS/Roster' >/dev/null; then echo "Quit Roster first, then run this again."; exit 1; fi
  tmp="$(mktemp -d)"; trap "rm -rf '$tmp'" EXIT
  echo "Downloading Roster..."
  curl -fsSL "$url/Roster.zip" -o "$tmp/Roster.zip"
  curl -fsSL "$url/Roster.zip.sha256" -o "$tmp/Roster.zip.sha256"
  (cd "$tmp" && shasum -a 256 -c Roster.zip.sha256 >/dev/null) || { echo "The download is damaged. Try again."; exit 1; }
  ditto -x -k "$tmp/Roster.zip" "$tmp/app"
  codesign --verify "$tmp/app/Roster.app"
  mkdir -p "$dest"; rm -rf "$dest/Roster.app"; mv "$tmp/app/Roster.app" "$dest/"
  echo "Installed in $dest."
  [ -n "${ROSTER_NO_OPEN:-}" ] || open "$dest/Roster.app"
}
main "$@"
