#!/usr/bin/env bash
# Regenerates preview.png for PlugBrug from preview/template.html.
#
#   ./preview/generate-preview.sh                 # re-render using existing captures
#   ./preview/generate-preview.sh --capture       # re-capture both live screenshots (Wayland session required)
#   ./preview/generate-preview.sh --settings-only # re-capture just the settings panel
#   ./preview/generate-preview.sh --wizard-only   # re-capture just the browser-prompt wizard
#
# The version pill in the banner is filled from manifest.json ({{VERSION}}).
#
# Both captures are change-isolated like OmApple's (see crop_diff.py): one
# screenshot with the overlay closed, one with it open, then the bounding box
# of what changed is cropped. Background windows are shunted to the special
# workspace around the frames (this Hyprland parses dispatch as Lua, hence the
# hl.dsp syntax).
#
# Sharpness pipeline: the two capture assets are each roughly 2x their 1x
# display width inside the banner, so rendering the banner at 2x device scale
# (3840x2160) displays them near 1:1 native resolution after a light unsharp
# mask, and Lanczos-downscaling the full 2x render to 1920x1080 keeps both the
# captures and the banner typography crisp. ImageMagick is required for this;
# without it the script falls back to a plain 1x render of the raw captures.
#
# The generated HTML and prepared captures are assembled in preview/_render/
# (removed again on exit) so template.html can reference sibling PNGs directly.
#
# Captured assets must not be named install*, setup* or uninstall*: the
# marketplace security baseline reads complete binaries with those basenames as
# setup programs and refuses to scan them, which blocks submission approval.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
OUTPUT_FILE="$PROJECT_DIR/preview.png"
MANIFEST_FILE="$PROJECT_DIR/manifest.json"
SETTINGS_CAPTURE="$SCRIPT_DIR/settings_panel.png"
WIZARD_CAPTURE="$SCRIPT_DIR/wizard_confirm.png"

if [[ ! -f "$MANIFEST_FILE" ]]; then
  echo "Error: manifest.json not found at $MANIFEST_FILE" >&2
  exit 1
fi

PLUGIN_ID=$(python3 -c "import json; print(json.load(open('$MANIFEST_FILE'))['id'])" 2>/dev/null \
  || sed -n 's/.*"id"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$MANIFEST_FILE" | head -n1)
VERSION=$(python3 -c "import json; print(json.load(open('$MANIFEST_FILE'))['version'])" 2>/dev/null \
  || sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$MANIFEST_FILE" | head -n1)
if [[ -z "$PLUGIN_ID" || -z "$VERSION" ]]; then
  echo "Error: could not read id/version from $MANIFEST_FILE" >&2
  exit 1
fi
echo "==> PlugBrug v$VERSION preview banner"

MODE="render"
case "${1:-}" in
  --capture)       MODE="capture" ;;
  --settings-only) MODE="settings" ;;
  --wizard-only)   MODE="wizard" ;;
  "")              ;;
  *) echo "usage: $0 [--capture | --settings-only | --wizard-only]" >&2; exit 1 ;;
esac

FRAMES=""
WORK_DIR=""
cleanup() {
  [[ -n "$WORK_DIR" ]] && rm -rf "$WORK_DIR"
  if [[ -n "$FRAMES" && "${KEEP_FRAMES:-0}" != "1" ]]; then
    rm -rf "$FRAMES"
  fi
}
trap cleanup EXIT

if [[ "$MODE" != "render" ]]; then
  command -v grim >/dev/null || { echo "grim is required to capture" >&2; exit 1; }
  command -v hyprctl >/dev/null || { echo "hyprctl is required to clear the desktop" >&2; exit 1; }
  python3 -c "import PIL" >/dev/null 2>&1 || { echo "python3 Pillow is required to crop" >&2; exit 1; }

  # The running quickshell instance serving the omarchy shell config.
  QSID=$(quickshell list --all | awk '/^Instance/ {gsub(":","",$2); print $2}' | head -1)
  [[ -n "$QSID" ]] || { echo "no running quickshell instance found" >&2; exit 1; }

  FRAMES="$(mktemp -d /tmp/plugbrug-preview-frames.XXXXXX)"

  close_surfaces() {
    quickshell ipc --id "$QSID" call shell hide "$PLUGIN_ID" >/dev/null 2>&1 || true
    quickshell ipc --id "$QSID" call "${PLUGIN_ID}.bar" closeSettings >/dev/null 2>&1 || true
    quickshell ipc --id "$QSID" call "$PLUGIN_ID" close >/dev/null 2>&1 || true
  }

  # Shunt background windows away, capture one closed/open frame pair and
  # crop the overlay card out of it. Args: OUT NAME SETTLE_SEC THRESHOLD OPEN_CMD...
  capture_stage() {
    local out="$1" name="$2" settle="$3" threshold="$4"; shift 4
    close_surfaces
    sleep 0.6
    hyprctl dispatch "hl.dsp.workspace.toggle_special()" >/dev/null
    sleep 1.0
    grim "$FRAMES/${name}_before.png"
    "$@" >/dev/null
    sleep "$settle"
    grim "$FRAMES/${name}_after.png"
    close_surfaces
    hyprctl dispatch "hl.dsp.workspace.toggle_special()" >/dev/null
    sleep 0.5
    python3 "$SCRIPT_DIR/crop_diff.py" "$FRAMES/${name}_before.png" \
      "$FRAMES/${name}_after.png" "$out" --threshold "$threshold" \
      --dilate 15 --floor-pad 120
  }
fi

if [[ "$MODE" == "capture" || "$MODE" == "settings" ]]; then
  echo "==> Capturing PlugBrug settings panel"
  capture_stage "$SETTINGS_CAPTURE" settings 2.0 18 \
    quickshell ipc --id "$QSID" call "${PLUGIN_ID}.bar" openSettings
fi

if [[ "$MODE" == "capture" || "$MODE" == "wizard" ]]; then
  echo "==> Capturing PlugBrug browser-prompt confirmation wizard"
  WIZARD_PAYLOAD="{\"source\":\"bar\",\"mode\":\"browser-prompt\",\"id\":\"$PLUGIN_ID\",\"reason\":\"none\",\"seenFamilies\":[]}"
  capture_stage "$WIZARD_CAPTURE" wizard 1.2 18 \
    quickshell ipc --id "$QSID" call shell summon "$PLUGIN_ID" "$WIZARD_PAYLOAD"
fi

for asset in settings_panel.png wizard_confirm.png; do
  if [[ ! -f "$SCRIPT_DIR/$asset" ]]; then
    echo "Error: required asset $asset missing in $SCRIPT_DIR (run with --capture)" >&2
    exit 1
  fi
done

CHROMIUM_BIN="$(command -v chromium || command -v google-chrome || command -v brave || true)"
if [[ -z "$CHROMIUM_BIN" ]]; then
  echo "Error: chromium, google-chrome, or brave not found on PATH" >&2
  exit 1
fi

MAGICK_BIN="$(command -v magick || command -v convert || true)"

WORK_DIR="$SCRIPT_DIR/_render"
rm -rf "$WORK_DIR"
mkdir -p "$WORK_DIR"

sed "s/{{VERSION}}/$VERSION/g" "$SCRIPT_DIR/template.html" > "$WORK_DIR/template.html"

if [[ -n "$MAGICK_BIN" ]]; then
  echo "==> Preparing capture assets ($MAGICK_BIN, light unsharp)"
  for asset in settings_panel.png wizard_confirm.png; do
    "$MAGICK_BIN" "$SCRIPT_DIR/$asset" \
      -unsharp 0x0.5+0.5+0.01 \
      "$WORK_DIR/$asset"
  done
  SCALE_FACTOR=2
else
  echo "Warning: ImageMagick not found; rendering raw captures at 1x (softer edges)" >&2
  cp "$SCRIPT_DIR/settings_panel.png" "$SCRIPT_DIR/wizard_confirm.png" \
    "$WORK_DIR/"
  SCALE_FACTOR=1
fi

echo "==> Rendering $OUTPUT_FILE via $CHROMIUM_BIN at ${SCALE_FACTOR}x device scale"
if [[ "$SCALE_FACTOR" == "2" ]]; then
  SHOT_FILE="$WORK_DIR/preview_2x.png"
else
  SHOT_FILE="$OUTPUT_FILE"
fi

"$CHROMIUM_BIN" \
  --headless=new \
  --no-sandbox \
  --disable-gpu \
  --hide-scrollbars \
  --force-device-scale-factor="$SCALE_FACTOR" \
  --window-size=1920,1080 \
  --screenshot="$SHOT_FILE" \
  "file://$WORK_DIR/template.html" >/dev/null 2>&1

if [[ "$SCALE_FACTOR" == "2" ]]; then
  "$MAGICK_BIN" "$SHOT_FILE" -filter lanczos -resize 1920x1080 "$OUTPUT_FILE"
fi

if command -v identify >/dev/null 2>&1; then
  identify "$OUTPUT_FILE"
fi

echo "==> Done: $OUTPUT_FILE"
