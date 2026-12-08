#!/bin/zsh
# Records the README demo video, GIF and screenshots with made-up data.
#
#   scripts/demo/record.sh            # dark + light
#   scripts/demo/record.sh dark       # one appearance
#
# Output: build/demo/<appearance>/{linnet-demo.mp4, linnet-demo.gif, NN-*.png}
# Needs Screen Recording permission for "Linnet Demo" (macOS asks on the first run).
# Leave the Mac alone while it records (~45 s per take): the app drives itself.
set -e
cd "$(dirname "$0")/../.."
REPO=$PWD
ROOT=${LINNET_DEMO_ROOT:-$HOME/LinnetDemo}
APPEARANCES=(${@:-dark light})

scripts/build-app.sh --demo
APP="$REPO/build/Linnet Demo.app"

for A in $APPEARANCES; do
  OUT="$REPO/build/demo/$A"
  rm -rf "$OUT"; mkdir -p "$OUT"
  # The app writes into a folder under ~ (launchd can't open log files on some external volumes,
  # and it avoids a removable-volume permission prompt); results are moved into build/demo.
  TAKE="$HOME/Library/Caches/Linnet Demo/take-$A"
  rm -rf "$TAKE"; mkdir -p "$TAKE"
  # Fresh sandbox for every take (the live turn writes a new chat).
  /usr/bin/python3 scripts/demo/seed.py "$ROOT"
  rm -rf "$HOME/Library/Saved Application State/local.linnet.demo.savedState"
  echo "Recording $A take…"
  open -W -n "$APP" --stderr "$TAKE/log.txt" \
    --env LINNET_DEMO_APPEARANCE=$A --env LINNET_DEMO_ROOT="$ROOT" \
    --env LINNET_DEMO_AUTOPILOT=1 --env LINNET_DEMO_RECORD="$TAKE/linnet-demo.mp4" \
    --args -ApplePersistenceIgnoreState YES
  mv "$TAKE"/* "$OUT"/ 2>/dev/null || true
  grep "DEMO:" "$OUT/log.txt" || true
  if [ ! -s "$OUT/linnet-demo.mp4" ]; then
    echo "No video was written for $A; see $OUT/log.txt"; exit 1
  fi
  # GIF for places that can't play video (and for a README that wants an inline loop).
  ffmpeg -loglevel error -y -i "$OUT/linnet-demo.mp4" \
    -vf "fps=15,scale=880:-1:flags=lanczos,split[a][b];[a]palettegen=max_colors=192:stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle" \
    "$OUT/linnet-demo.gif"
  ls -lh "$OUT" | awk 'NR>1 {print "  " $5 "\t" $9}'
done
