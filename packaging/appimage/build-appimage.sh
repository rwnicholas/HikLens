#!/bin/sh
set -eu

PROJECT_ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)"
TOOLS_DIR="$PROJECT_ROOT/.appimage-tools"
BUILD_DIR="${APPIMAGE_BUILD_DIR:-$(mktemp -d "${TMPDIR:-/tmp}/hiklens-appimage.XXXXXX")}"
OUTPUT_DIR="$PROJECT_ROOT/dist"
APPDIR="$BUILD_DIR/AppDir"
OUTPUT="$OUTPUT_DIR/HikLens-x86_64.AppImage"
BUNDLE_DIR="${FLUTTER_LINUX_BUNDLE:-$PROJECT_ROOT/build/linux/x64/release/bundle}"

cleanup() {
    if [ -z "${APPIMAGE_BUILD_DIR:-}" ]; then
        rm -rf "$BUILD_DIR"
    fi
}
trap cleanup EXIT INT TERM

command -v curl >/dev/null 2>&1 || {
    echo "curl is required to download AppImage build tools." >&2
    exit 1
}
command -v sha256sum >/dev/null 2>&1 || {
    echo "sha256sum is required to verify AppImage build tools." >&2
    exit 1
}

if [ ! -x "$BUNDLE_DIR/hiklens" ]; then
    echo "Flutter Linux release bundle not found at $BUNDLE_DIR." >&2
    echo "Run 'flutter build linux --release' first." >&2
    exit 1
fi

mkdir -p "$TOOLS_DIR" "$BUILD_DIR" "$OUTPUT_DIR"

download_tool() {
    url="$1"
    checksum="$2"
    path="$3"
    if [ ! -f "$path" ]; then
        curl --fail --location --silent --show-error "$url" --output "$path"
    fi
    printf '%s  %s\n' "$checksum" "$path" | sha256sum --check --status || {
        echo "Checksum verification failed for $path." >&2
        exit 1
    }
    chmod +x "$path"
}

download_tool \
    "https://github.com/linuxdeploy/linuxdeploy/releases/download/1-alpha-20251107-1/linuxdeploy-x86_64.AppImage" \
    "c20cd71e3a4e3b80c3483cef793cda3f4e990aca14014d23c544ca3ce1270b4d" \
    "$TOOLS_DIR/linuxdeploy-x86_64.AppImage"
download_tool \
    "https://github.com/AppImage/appimagetool/releases/download/1.9.1/appimagetool-x86_64.AppImage" \
    "ed4ce84f0d9caff66f50bcca6ff6f35aae54ce8135408b3fa33abfc3cb384eb0" \
    "$TOOLS_DIR/appimagetool-x86_64.AppImage"

rm -rf "$APPDIR"
rm -f "$OUTPUT"

install -d "$APPDIR/usr/lib/hiklens"
cp -a "$BUNDLE_DIR/." "$APPDIR/usr/lib/hiklens/"
mv "$APPDIR/usr/lib/hiklens/hiklens" "$APPDIR/usr/lib/hiklens/HikLens"

# Include hikvision-sdk helper source (portable-helper binary is built AFTER
# linuxdeploy so linuxdeploy does not fail trying to bundle proprietary
# libhcnetsdk.so / libPlayCtrl.so).
install -d "$APPDIR/usr/lib/hiklens/hikvision-sdk"
cp -a "$PROJECT_ROOT/hikvision-sdk/Makefile" "$PROJECT_ROOT/hikvision-sdk/sdk_stream_test.cpp" \
    "$APPDIR/usr/lib/hiklens/hikvision-sdk/"

# Normalize desktop file and AppRun to LF in case repo was checked out with CRLF on Windows.
DESKTOP_FILE="$BUILD_DIR/io.github.rwnicholas.HikLens.desktop"
APPRUN_FILE="$BUILD_DIR/AppRun"
tr -d '\r' < "$PROJECT_ROOT/packaging/appimage/io.github.rwnicholas.HikLens.desktop" > "$DESKTOP_FILE"
tr -d '\r' < "$PROJECT_ROOT/packaging/appimage/AppRun" > "$APPRUN_FILE"
chmod +x "$APPRUN_FILE"

install -Dm755 "$APPRUN_FILE" "$APPDIR/AppRun"
install -Dm644 "$DESKTOP_FILE" \
    "$APPDIR/io.github.rwnicholas.HikLens.desktop"
install -Dm644 "$PROJECT_ROOT/packaging/io.github.rwnicholas.HikLens.appdata.xml" \
    "$APPDIR/usr/share/metainfo/io.github.rwnicholas.HikLens.appdata.xml"
install -Dm644 "$PROJECT_ROOT/packaging/flatpark/io.github.rwnicholas.HikLens.svg" \
    "$APPDIR/usr/share/icons/hicolor/scalable/apps/io.github.rwnicholas.HikLens.svg"
if command -v rsvg-convert >/dev/null 2>&1; then
    rsvg-convert -w 256 -h 256 \
        "$PROJECT_ROOT/packaging/flatpark/io.github.rwnicholas.HikLens.svg" \
        -o "$APPDIR/.DirIcon"
fi
install -Dm644 "$PROJECT_ROOT/LICENSE" "$APPDIR/usr/share/licenses/hiklens/LICENSE"

# Bundle compiled GLib/GTK3 GSettings schemas so the AppImage runs cleanly
# inside non-GNOME Flatpak runtimes such as FlatPark's org.freedesktop.Platform.
if [ -f /usr/share/glib-2.0/schemas/gschemas.compiled ]; then
    install -Dm644 /usr/share/glib-2.0/schemas/gschemas.compiled \
        "$APPDIR/usr/share/glib-2.0/schemas/gschemas.compiled"
elif command -v glib-compile-schemas >/dev/null 2>&1 && [ -d /usr/share/glib-2.0/schemas ]; then
    install -d "$APPDIR/usr/share/glib-2.0/schemas"
    cp -a /usr/share/glib-2.0/schemas/*.xml "$APPDIR/usr/share/glib-2.0/schemas/" 2>/dev/null || true
    glib-compile-schemas "$APPDIR/usr/share/glib-2.0/schemas"
fi

# Explicitly copy libmpv.so.2 so linuxdeploy bundles libmpv and its transitive
# dependencies (media_kit loads libmpv via dlopen rather than DT_NEEDED).
MPV_SO="$(ldconfig -p | awk '/libmpv\.so\.2/{print $NF; exit}')"
if [ -n "${MPV_SO:-}" ] && [ -f "$MPV_SO" ]; then
    cp -L "$MPV_SO" "$APPDIR/usr/lib/hiklens/lib/libmpv.so.2"
fi

# Bundle libmpv and non-core shared libraries needed by Flutter/media_kit
"$TOOLS_DIR/linuxdeploy-x86_64.AppImage" --appimage-extract-and-run \
    --appdir "$APPDIR" \
    --custom-apprun "$APPRUN_FILE" \
    --desktop-file "$DESKTOP_FILE" \
    --icon-file "$PROJECT_ROOT/packaging/flatpark/io.github.rwnicholas.HikLens.svg" \
    --exclude-library=libfontconfig.so.1 \
    --exclude-library=libfreetype.so.6 \
    --deploy-deps-only "$APPDIR/usr/lib/hiklens"

# Build the portable Hikvision SDK helper AFTER linuxdeploy finishes.
make -C "$PROJECT_ROOT/hikvision-sdk" portable-helper \
    HELPER="$APPDIR/usr/lib/hiklens/hikvision_stream_helper"

ARCH=x86_64 "$TOOLS_DIR/appimagetool-x86_64.AppImage" \
    --appimage-extract-and-run "$APPDIR" "$OUTPUT"

echo "Created $OUTPUT"
