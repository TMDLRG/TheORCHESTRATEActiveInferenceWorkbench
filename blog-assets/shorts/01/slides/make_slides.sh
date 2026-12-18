#!/usr/bin/env bash
# Render each slide .html to a 1080x1920 PNG via Chrome headless.
# Works from any checkout: paths come from this script's own folder (#77), and
# CHROME may point at any Chrome/Chromium (default: first one on PATH, then the
# usual Windows install).
set -e
DIR="$(cd "$(dirname "$0")" && pwd)"
CHROME="${CHROME:-$(command -v google-chrome chrome chromium chromium-browser 2>/dev/null | head -1)}"
WIN_CHROME="/c/Program Files/Google/Chrome/Application/chrome.exe"
[[ -z "$CHROME" && -x "$WIN_CHROME" ]] && CHROME="$WIN_CHROME"
[[ -x "$CHROME" ]] || { echo "set CHROME to a Chrome/Chromium binary"; exit 1; }
# Chrome on Windows wants C:/... paths; elsewhere the POSIX path is used as is.
DIR_NATIVE="$DIR"
if command -v cygpath >/dev/null 2>&1; then DIR_NATIVE="$(cygpath -m "$DIR")"; fi
for html in "$DIR"/slide-*.html; do
  name=$(basename "$html" .html)
  "$CHROME" --headless=new --disable-gpu --hide-scrollbars \
    --window-size=1080,1920 \
    --screenshot="$DIR_NATIVE/$name.png" \
    "file:///${DIR_NATIVE#/}/$name.html" 2>&1 | tail -1
done
ls "$DIR"/*.png
