#!/bin/sh
# Renders docs/app-store/screenshots.html to 2880x1800 PNGs in docs/app-store/out.
set -e
cd "$(dirname "$0")"
mkdir -p out
CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
for n in 1 2 3 4 5 6 7; do
  "$CHROME" --headless=new --disable-gpu --hide-scrollbars --force-device-scale-factor=2 \
    --window-size=1440,900 --allow-file-access-from-files \
    --screenshot="$PWD/out/perch-$n.png" "file://$PWD/screenshots.html#$n" 2>/dev/null
done
sips -g pixelWidth -g pixelHeight out/*.png | grep -v '^/' | paste - - | sort | uniq -c
