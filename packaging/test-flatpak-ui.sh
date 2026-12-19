#!/usr/bin/env bash
# Exhaustive real-UI & sandbox verification for an installed HikLens Flatpak
# (works for BOTH the direct Flatpak bundle AND the FlatPark unpacked AppImage
# running inside org.freedesktop.Platform//26.08).
set -euo pipefail

APP_ID="${1:-io.github.rwnicholas.HikLens}"
SCREENSHOT_DIR="${2:-dist/flatpak-ui-screenshots}"
SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"

mkdir -p "$SCREENSHOT_DIR" "$HOME/Pictures/HikLens" "$HOME/Videos/HikLens" "$HOME/Downloads" "$HOME/.config"

# Ensure XDG user-dirs.dirs exists so Flatpak's --filesystem=xdg-pictures and
# --filesystem=xdg-videos bind-mount $HOME/Pictures and $HOME/Videos on headless
# CI runners and minimal WSL setups (just like on a standard Linux desktop).
if [ ! -f "$HOME/.config/user-dirs.dirs" ]; then
    cat > "$HOME/.config/user-dirs.dirs" <<'EOF'
XDG_DOWNLOAD_DIR="$HOME/Downloads"
XDG_PICTURES_DIR="$HOME/Pictures"
XDG_VIDEOS_DIR="$HOME/Videos"
EOF
fi

TMP_DIR="$(mktemp -d /tmp/hiklens-flatpak-ui.XXXXXX)"
STATS_FILE="$TMP_DIR/mock_dvr_stats.json"
APP_LOG="$TMP_DIR/flatpak_app.log"
DVR_PID=""

cleanup() {
    if [ -n "$DVR_PID" ] && kill -0 "$DVR_PID" 2>/dev/null; then
        kill -TERM "$DVR_PID" 2>/dev/null || true
        wait "$DVR_PID" 2>/dev/null || true
    fi
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT INT TERM

echo "=== 1. Starting local mock Hikvision DVR (HTTP Digest + AlertStream + ISAPI + H.264 RTSP) ==="
python3 "$SCRIPT_DIR/mock_dvr.py" --stats-file "$STATS_FILE" &
DVR_PID=$!

for _ in $(seq 1 80); do
    if [ -s "$STATS_FILE" ]; then
        break
    fi
    sleep 0.1
done
DVR_HTTP_PORT="$(python3 -c "import json; print(json.load(open('$STATS_FILE'))['port'])")"
DVR_RTSP_PORT="$(python3 -c "import json; print(json.load(open('$STATS_FILE'))['rtsp_port'])")"
echo "Mock DVR ready: HTTP=127.0.0.1:$DVR_HTTP_PORT  RTSP=127.0.0.1:$DVR_RTSP_PORT"

# Clear previous saved SharedPreferences inside the Flatpak sandbox so Scenario 01
# verifies the real first-run onboarding flow before Settings configures the DVR.
rm -rf "$HOME/.var/app/$APP_ID/data/io.github.rwnicholas.HikLens" \
       "$HOME/.var/app/$APP_ID/data/hiklens" || true

echo "=== 2. Running exhaustive 14-scenario Flatpak UI suite inside Xvfb ==="
xvfb-run -a -s "-screen 0 1280x800x24" \
    python3 "$SCRIPT_DIR/flatpak_ui_suite.py" \
        --app-id "$APP_ID" \
        --dvr-http-port "$DVR_HTTP_PORT" \
        --dvr-rtsp-port "$DVR_RTSP_PORT" \
        --screenshot-dir "$SCREENSHOT_DIR" \
        --log-file "$APP_LOG"

echo "=== 3. Validating Flatpak runtime logs & final DVR telemetry ==="
cat "$APP_LOG" || true

# Ignore harmless headless software-GL hardware-decoder probe fallbacks (e.g., libvdpau_nvidia.so)
if grep -Ev "Failed to open VDPAU backend|libvdpau|libva" "$APP_LOG" | \
   grep -E "GLib-GIO-ERROR|No GSettings schemas|error while loading shared libraries|cannot open shared object file|Unhandled Exception|Fatal error"; then
    echo "FAIL: Fatal runtime error detected in Flatpak logs!"
    exit 1
fi

echo "Final mock DVR telemetry: $(cat "$STATS_FILE")"
echo "PASS: ALL 14 Flatpak / FlatPark UI scenarios, RTSP decoding, MP4 recording (ffprobe), ISAPI playback, responsive layout, and persistence verified!"
