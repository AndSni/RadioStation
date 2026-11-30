#!/usr/bin/env bash
# Build RadioStation-<version>-x86_64.AppImage with linuxdeploy.
#
# Usage: packaging/appimage/build-appimage.sh
#
# Environment (all optional):
#   BUILD_DIR  build folder (default: build-appimage, relative to $PWD).
#              Its name must start with "build". It must be at least 3 levels
#              below / and must not be $HOME, the source folder or a parent.
#   APPDIR     AppDir folder (default: $BUILD_DIR/AppDir). It must be inside
#              BUILD_DIR or have the name "AppDir".
#   QMAKE      qmake of the Qt to bundle (default: qmake6, then qmake)
#   TOOLS_DIR  cache for the pinned linuxdeploy tools
#              (default: ${XDG_CACHE_HOME:-$HOME/.cache}/radiostation-appimage-tools)
#   OUT_DIR    folder for the AppImage (default: $PWD)
#
# The AppImage needs the glibc version of the build host or newer. Build the
# published AppImage on an old distribution (CI uses ubuntu-24.04).
set -euo pipefail

die() {
    echo "build-appimage: ERROR: $*" >&2
    exit 1
}
warn() {
    echo "build-appimage: WARNING: $*" >&2
}
info() {
    echo "build-appimage: $*"
}

[[ "$(uname -m)" == "x86_64" ]] || die "only x86_64 is supported"

SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BUILD_DIR="$(realpath -m "${BUILD_DIR:-build-appimage}")"
APPDIR="$(realpath -m "${APPDIR:-$BUILD_DIR/AppDir}")"
TOOLS_DIR="$(realpath -m "${TOOLS_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/radiostation-appimage-tools}")"
OUT_DIR="$(realpath -m "${OUT_DIR:-$PWD}")"

if [[ -z "${QMAKE:-}" ]]; then
    QMAKE="$(command -v qmake6 || command -v qmake || true)"
fi
[[ -n "$QMAKE" && -x "$QMAKE" ]] || die "qmake not found; set QMAKE"
export QMAKE

# Refuse folders that "rm -rf" must never touch.
HOME_REAL="$(realpath -m "$HOME")"
check_safe_dir() {
    local name="$1" dir="$2" parts
    IFS='/' read -r -a parts <<<"${dir#/}"
    if [[ "$dir" == "/" || ${#parts[@]} -le 2 ]]; then
        die "unsafe $name (too near to /): $dir"
    fi
    if [[ "$dir" == "$HOME_REAL" || "$HOME_REAL" == "$dir"/* ]]; then
        die "unsafe $name (\$HOME or a parent of \$HOME): $dir"
    fi
    if [[ "$dir" == "$SRC_DIR" || "$SRC_DIR" == "$dir"/* ]]; then
        die "unsafe $name (the source folder or a parent of it): $dir"
    fi
}
check_safe_dir BUILD_DIR "$BUILD_DIR"
check_safe_dir APPDIR "$APPDIR"
# Allow-list: the script deletes folders inside BUILD_DIR and the AppDir.
# BUILD_DIR must have a name that starts with "build", and the AppDir must be
# inside BUILD_DIR or have the name "AppDir".
[[ "$(basename "$BUILD_DIR")" == build* ]] \
    || die "BUILD_DIR must have a name that starts with 'build': $BUILD_DIR"
[[ "$APPDIR" == "$BUILD_DIR"/* || "$(basename "$APPDIR")" == "AppDir" ]] \
    || die "APPDIR must be inside BUILD_DIR or have the name 'AppDir': $APPDIR"

# No FUSE in CI containers: the tool AppImages extract themselves and run.
export APPIMAGE_EXTRACT_AND_RUN=1
export ARCH=x86_64

# ---------------------------------------------------------------------------
# 1. Pinned tools. Do not use "continuous" builds. To update a tool, change
#    the URL and the SHA256 together (a deliberate edit).
#
#    $TOOLS_DIR is only a download cache. Each run copies the tools into a
#    new private folder, checks the SHA256 of each copy there, and puts only
#    that folder on PATH.
# ---------------------------------------------------------------------------
LINUXDEPLOY_URL="https://github.com/linuxdeploy/linuxdeploy/releases/download/1-alpha-20251107-1/linuxdeploy-x86_64.AppImage"
LINUXDEPLOY_SHA256="c20cd71e3a4e3b80c3483cef793cda3f4e990aca14014d23c544ca3ce1270b4d"
PLUGIN_QT_URL="https://github.com/linuxdeploy/linuxdeploy-plugin-qt/releases/download/1-alpha-20250213-1/linuxdeploy-plugin-qt-x86_64.AppImage"
PLUGIN_QT_SHA256="15106be885c1c48a021198e7e1e9a48ce9d02a86dd0a1848f00bdbf3c1c92724"
PLUGIN_APPIMAGE_URL="https://github.com/linuxdeploy/linuxdeploy-plugin-appimage/releases/download/1-alpha-20250213-1/linuxdeploy-plugin-appimage-x86_64.AppImage"
PLUGIN_APPIMAGE_SHA256="992d502a248e14ab185448ddf6f6e7d25558cb84d4623c354c3af350c25fccb3"
# linuxdeploy-plugin-gstreamer has no releases: pin a commit.
PLUGIN_GST_URL="https://raw.githubusercontent.com/linuxdeploy/linuxdeploy-plugin-gstreamer/432af639725bc8b99df12351e86bb2e8a6b3585f/linuxdeploy-plugin-gstreamer.sh"
PLUGIN_GST_SHA256="d1cf90701047aa9583c274bb66dd82db352255374fbfb8f3c4c89a05fe23bce0"
# patchelf: the patchelf 0.15 inside linuxdeploy damages libraries with RELR
# relocations (".relr.dyn", used by Fedora and other new distributions); the
# libraries then crash in their init code. Use a pinned static patchelf for
# linuxdeploy ($PATCHELF) and for the gstreamer plugin ($PATH).
PATCHELF_VERSION="0.19.3"
PATCHELF_SHA256="38861b171079e440b25ac86483284f690d0ee7921dba98b0c8fe04a9b0a11667"
PATCHELF_TARBALL="patchelf-$PATCHELF_VERSION-x86_64.tar.gz"
PATCHELF_URL="https://github.com/NixOS/patchelf/releases/download/$PATCHELF_VERSION/$PATCHELF_TARBALL"

RUN_TOOLS="$(mktemp -d "${TMPDIR:-/tmp}/rs-appimage-tools.XXXXXX")"
cleanup() {
    rm -rf -- "$RUN_TOOLS"
}
trap cleanup EXIT

sha_ok() {
    printf '%s  %s\n' "$1" "$2" | sha256sum -c --status
}

# Download into the cache if the cached file is missing or wrong, then copy
# it into $RUN_TOOLS and check the copy.
install_tool() {
    local name="$1" url="$2" sha="$3"
    local cached="$TOOLS_DIR/$name" dest="$RUN_TOOLS/$name"
    if ! { [[ -f "$cached" ]] && sha_ok "$sha" "$cached"; }; then
        rm -f -- "$cached" "$cached.part"
        info "downloading $url"
        curl -fsSL --retry 3 --proto '=https' --proto-redir '=https' --tlsv1.2 \
            -o "$cached.part" "$url"
        sha_ok "$sha" "$cached.part" || {
            rm -f -- "$cached.part"
            die "SHA256 mismatch for $name (download); stop"
        }
        mv -- "$cached.part" "$cached"
    fi
    cp -- "$cached" "$dest"
    sha_ok "$sha" "$dest" || die "SHA256 mismatch for $name (copy); stop"
    chmod 0755 "$dest"
}

mkdir -p "$TOOLS_DIR"
install_tool linuxdeploy-x86_64.AppImage "$LINUXDEPLOY_URL" "$LINUXDEPLOY_SHA256"
install_tool linuxdeploy-plugin-qt-x86_64.AppImage "$PLUGIN_QT_URL" "$PLUGIN_QT_SHA256"
install_tool linuxdeploy-plugin-appimage-x86_64.AppImage "$PLUGIN_APPIMAGE_URL" "$PLUGIN_APPIMAGE_SHA256"
install_tool linuxdeploy-plugin-gstreamer.sh "$PLUGIN_GST_URL" "$PLUGIN_GST_SHA256"
install_tool "$PATCHELF_TARBALL" "$PATCHELF_URL" "$PATCHELF_SHA256"

# Extract patchelf from the checked tarball copy, every run.
mkdir -p "$RUN_TOOLS/patchelf-extract"
tar -xzf "$RUN_TOOLS/$PATCHELF_TARBALL" -C "$RUN_TOOLS/patchelf-extract" ./bin/patchelf
mv -- "$RUN_TOOLS/patchelf-extract/bin/patchelf" "$RUN_TOOLS/patchelf"
rm -rf -- "$RUN_TOOLS/patchelf-extract" "${RUN_TOOLS:?}/$PATCHELF_TARBALL"
chmod 0755 "$RUN_TOOLS/patchelf"

LINUXDEPLOY="$RUN_TOOLS/linuxdeploy-x86_64.AppImage"
PLUGIN_APPIMAGE="$RUN_TOOLS/linuxdeploy-plugin-appimage-x86_64.AppImage"
export PATCHELF="$RUN_TOOLS/patchelf"
# linuxdeploy finds its plugins through PATH; the gstreamer plugin needs
# patchelf in PATH. Only $RUN_TOOLS goes on PATH, never $TOOLS_DIR.
export PATH="$RUN_TOOLS:$PATH"
[[ "$(command -v patchelf)" == "$RUN_TOOLS/patchelf" ]] || die "wrong patchelf in PATH"
[[ "$(patchelf --version)" == "patchelf $PATCHELF_VERSION" ]] || die "wrong patchelf version"

# The tool AppImages extract themselves into $TMPDIR. Keep that in $RUN_TOOLS,
# so that the cleanup removes it.
mkdir -p "$RUN_TOOLS/tmp"
export TMPDIR="$RUN_TOOLS/tmp"

# ---------------------------------------------------------------------------
# 2. Build and install into the AppDir.
# ---------------------------------------------------------------------------
CMAKE_BUILD="$BUILD_DIR/cmake"
info "configuring in $CMAKE_BUILD"
cmake -S "$SRC_DIR" -B "$CMAKE_BUILD" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX=/usr
cmake --build "$CMAKE_BUILD" --target rs_app

VERSION="$(sed -n 's/^CMAKE_PROJECT_VERSION:STATIC=//p' "$CMAKE_BUILD/CMakeCache.txt")"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || die "cannot read the project version"
info "version $VERSION"

rm -rf -- "$APPDIR"
DESTDIR="$APPDIR" cmake --install "$CMAKE_BUILD"
[[ -x "$APPDIR/usr/bin/rs_app" ]] || die "install did not make usr/bin/rs_app"
# The strip in linuxdeploy is too old for new ELF sections (".relr.dyn") and
# then stops the deploy. Distribution libraries are already stripped, so
# turn the linuxdeploy strip off and strip only our own binary.
export NO_STRIP=1
if command -v strip >/dev/null 2>&1; then
    strip --strip-unneeded "$APPDIR/usr/bin/rs_app"
fi

# ---------------------------------------------------------------------------
# 3. GStreamer: plugin and helper folders, and a staging copy of the plugin
#    folder without the plugins that the app does not use.
# ---------------------------------------------------------------------------
GST_PLUGINS_SRC="$(pkg-config --variable=pluginsdir gstreamer-1.0 2>/dev/null || true)"
for d in "$GST_PLUGINS_SRC" /usr/lib/x86_64-linux-gnu/gstreamer-1.0 /usr/lib64/gstreamer-1.0; do
    if [[ -n "$d" && -f "$d/libgstcoreelements.so" ]]; then
        GST_PLUGINS_SRC="$d"
        break
    fi
done
[[ -f "$GST_PLUGINS_SRC/libgstcoreelements.so" ]] || die "GStreamer plugin folder not found"

GST_HELPERS_SRC="$(pkg-config --variable=pluginscannerdir gstreamer-1.0 2>/dev/null || true)"
for d in "$GST_HELPERS_SRC" /usr/lib/x86_64-linux-gnu/gstreamer1.0/gstreamer-1.0 /usr/libexec/gstreamer-1.0; do
    if [[ -n "$d" && -x "$d/gst-plugin-scanner" ]]; then
        GST_HELPERS_SRC="$d"
        break
    fi
done
[[ -x "$GST_HELPERS_SRC/gst-plugin-scanner" ]] || die "gst-plugin-scanner not found"
info "GStreamer plugins: $GST_PLUGINS_SRC"
info "GStreamer helpers: $GST_HELPERS_SRC"

# Plugin names (libgst<name>.so) that the app does not use: audio sinks of the
# host, video output, capture and hardware video plugins.
GST_DENY=(
    pulseaudio alsa jack pipewire oss4 ossaudio openal
    video4linux2 v4l2codecs libcamera uvch264 uvcgadget dc1394 1394 decklink
    ximagesink xvimagesink ximagesrc waylandsink kms fbdevsink
    gtk gtkwayland qml6 qmlgl qt6
    va vaapi nvcodec msdk qsv hip vulkan opengl gl
    opencv onnx
)
is_denied() {
    local base="$1" n
    for n in "${GST_DENY[@]}"; do
        [[ "$base" == "libgst$n.so" ]] && return 0
    done
    return 1
}

GST_STAGE="$BUILD_DIR/gst-plugins-stage"
GST_HELPERS_STAGE="$BUILD_DIR/gst-helpers-stage"
rm -rf -- "$GST_STAGE" "$GST_HELPERS_STAGE"
mkdir -p "$GST_STAGE" "$GST_HELPERS_STAGE"
for f in "$GST_PLUGINS_SRC"/libgst*.so; do
    base="$(basename "$f")"
    if is_denied "$base"; then
        info "skipping GStreamer plugin $base"
        continue
    fi
    ln -s "$f" "$GST_STAGE/$base"
done
for h in gst-plugin-scanner gst-ptp-helper; do
    [[ -x "$GST_HELPERS_SRC/$h" ]] && ln -s "$GST_HELPERS_SRC/$h" "$GST_HELPERS_STAGE/$h"
done
export GSTREAMER_PLUGINS_DIR="$GST_STAGE"
export GSTREAMER_HELPERS_DIR="$GST_HELPERS_STAGE"

# ---------------------------------------------------------------------------
# 4. Qt: SQLite driver only, platform plugins (offscreen, Wayland), SVG.
# ---------------------------------------------------------------------------
QT_PLUGINS_SRC="$("$QMAKE" -query QT_INSTALL_PLUGINS)"
QT_LIBS_SRC="$("$QMAKE" -query QT_INSTALL_LIBS)"
[[ -f "$QT_PLUGINS_SRC/platforms/libqxcb.so" ]] || die "libqxcb.so not found in $QT_PLUGINS_SRC"
[[ -f "$QT_PLUGINS_SRC/sqldrivers/libqsqlite.so" ]] || die "libqsqlite.so not found in $QT_PLUGINS_SRC"

# plugin-qt deploys every SQL driver, and linuxdeploy stops when a driver
# needs a client library that is not installed (PostgreSQL, ODBC, Mimer...).
# Give plugin-qt a shadow plugin folder with only the SQLite driver, through
# a qmake wrapper that changes QT_INSTALL_PLUGINS.
QT_SHADOW="$BUILD_DIR/qt-shadow"
rm -rf -- "$QT_SHADOW"
mkdir -p "$QT_SHADOW/plugins/sqldrivers" "$QT_SHADOW/bin"
ln -s "$QT_LIBS_SRC" "$QT_SHADOW/lib"
for d in "$QT_PLUGINS_SRC"/*; do
    [[ "$(basename "$d")" == "sqldrivers" ]] && continue
    ln -s "$d" "$QT_SHADOW/plugins/$(basename "$d")"
done
ln -s "$QT_PLUGINS_SRC/sqldrivers/libqsqlite.so" "$QT_SHADOW/plugins/sqldrivers/libqsqlite.so"
{
    echo '#!/usr/bin/env bash'
    echo '# Generated by build-appimage.sh. Do not edit.'
    printf 'real_qmake=%q\n' "$QMAKE"
    printf 'shadow_plugins=%q\n' "$QT_SHADOW/plugins"
    cat <<'EOF'
if [[ $# -eq 1 && "$1" == "-query" ]]; then
    "$real_qmake" -query | awk -v p="$shadow_plugins" \
        '/^QT_INSTALL_PLUGINS:/ { print "QT_INSTALL_PLUGINS:" p; next } { print }'
    exit "${PIPESTATUS[0]}"
fi
exec "$real_qmake" "$@"
EOF
} >"$QT_SHADOW/bin/qmake"
chmod +x "$QT_SHADOW/bin/qmake"
export QMAKE="$QT_SHADOW/bin/qmake"
export EXTRA_QT_MODULES="svg"
# plugin-qt always deploys xcb. The offscreen plugin is for headless starts
# (smoke test: QT_QPA_PLATFORM=offscreen).
[[ -f "$QT_PLUGINS_SRC/platforms/libqoffscreen.so" ]] || die "libqoffscreen.so not found in $QT_PLUGINS_SRC"
extra_platforms=(libqoffscreen.so)
wayland_platforms=()
for p in libqwayland.so libqwayland-generic.so libqwayland-egl.so; do
    [[ -f "$QT_PLUGINS_SRC/platforms/$p" ]] && wayland_platforms+=("$p")
done
DEPLOY_DEPS_ONLY=()
if ((${#wayland_platforms[@]} > 0)); then
    export EXTRA_QT_MODULES="waylandclient;svg"
    extra_platforms+=("${wayland_platforms[@]}")
    # This plugin-qt version does not deploy the Wayland client plugins.
    # Copy them here; linuxdeploy then deploys their dependencies.
    mkdir -p "$APPDIR/usr/plugins/wayland-shell-integration"
    if [[ -f "$QT_PLUGINS_SRC/wayland-shell-integration/libxdg-shell.so" ]]; then
        cp "$QT_PLUGINS_SRC/wayland-shell-integration/libxdg-shell.so" \
            "$APPDIR/usr/plugins/wayland-shell-integration/"
    else
        warn "libxdg-shell.so not found; Wayland windows can fail"
    fi
    DEPLOY_DEPS_ONLY+=(--deploy-deps-only "$APPDIR/usr/plugins/wayland-shell-integration")
    for sub in wayland-decoration-client wayland-graphics-integration-client; do
        if [[ -d "$QT_PLUGINS_SRC/$sub" ]]; then
            mkdir -p "$APPDIR/usr/plugins/$sub"
            cp "$QT_PLUGINS_SRC/$sub"/*.so "$APPDIR/usr/plugins/$sub/"
            DEPLOY_DEPS_ONLY+=(--deploy-deps-only "$APPDIR/usr/plugins/$sub")
        fi
    done
    info "Qt Wayland platform plugins: ${wayland_platforms[*]}"
else
    warn "no Qt Wayland platform plugin in $QT_PLUGINS_SRC; the AppImage uses xcb (XWayland)"
fi
EXTRA_PLATFORM_PLUGINS="$(
    IFS=';'
    echo "${extra_platforms[*]}"
)"
export EXTRA_PLATFORM_PLUGINS

# ---------------------------------------------------------------------------
# AppRun hook. linuxdeploy writes the hook names into AppRun, so the hook
# must be in the AppDir before linuxdeploy runs.
# ---------------------------------------------------------------------------
mkdir -p "$APPDIR/apprun-hooks"
sed "s/@RS_VERSION@/$VERSION/g" "$SRC_DIR/packaging/appimage/apprun-hooks/radiostation-env.sh" \
    >"$APPDIR/apprun-hooks/radiostation-env.sh"

# ---------------------------------------------------------------------------
# 5. linuxdeploy (no output yet).
# ---------------------------------------------------------------------------
AUDIO_LIBS=(libpulse libasound libjack libpipewire libsndfile)
EXCLUDES=()
for l in "${AUDIO_LIBS[@]}"; do
    EXCLUDES+=(--exclude-library "$l*")
done

"$LINUXDEPLOY" --appdir "$APPDIR" \
    --executable "$APPDIR/usr/bin/rs_app" \
    --desktop-file "$APPDIR/usr/share/applications/radiostation.desktop" \
    --icon-file "$APPDIR/usr/share/icons/hicolor/scalable/apps/radiostation.svg" \
    "${DEPLOY_DEPS_ONLY[@]}" \
    "${EXCLUDES[@]}" \
    --plugin qt --plugin gstreamer

# ---------------------------------------------------------------------------
# 6. Prune.
# ---------------------------------------------------------------------------
SQL_DIR="$APPDIR/usr/plugins/sqldrivers"
if [[ -d "$SQL_DIR" ]]; then
    find "$SQL_DIR" -maxdepth 1 -type f ! -name libqsqlite.so -print -delete
fi

GST_DIR="$APPDIR/usr/lib/gstreamer-1.0"
for f in "$GST_DIR"/libgst*.so; do
    [[ -e "$f" ]] || continue
    if is_denied "$(basename "$f")"; then
        info "removing GStreamer plugin $(basename "$f")"
        rm -f -- "$f"
    fi
done

# The gstreamer plugin runs linuxdeploy a second time without the
# --exclude-library options, so remove the host audio libraries here.
for l in "${AUDIO_LIBS[@]}"; do
    find "$APPDIR/usr/lib" -name "$l*" -print -delete
done
# On Debian and Ubuntu, linuxdeploy also copies the copyright files of each
# library to usr/share/doc/<package>. Remove those of the removed libraries.
if [[ -d "$APPDIR/usr/share/doc" ]]; then
    find "$APPDIR/usr/share/doc" -mindepth 1 -maxdepth 1 -type d \
        \( -name 'libpulse*' -o -name 'libasound*' -o -name 'libjack*' \
        -o -name 'libpipewire*' -o -name 'libsndfile*' \) -print -exec rm -rf -- {} +
fi
leftover="$(find "$APPDIR" -path "$APPDIR/usr/share/doc" -prune -o \
    \( -name 'libpulse*' -o -name 'libasound*' -o -name 'libjack*' \
    -o -name 'libpipewire*' -o -name 'libsndfile*' \) -print)"
[[ -z "$leftover" ]] || die "host audio libraries in the AppDir: $leftover"

# ---------------------------------------------------------------------------
# 7. Required items.
# ---------------------------------------------------------------------------
GST_REQUIRED=(
    coreelements playback audioconvert audioresample app replaygain lame
    vorbis opus ogg shout2 libav typefindfunctions id3demux audioparsers
    flac mpg123 pbtypes
)
missing=()
for p in "${GST_REQUIRED[@]}"; do
    [[ -f "$GST_DIR/libgst$p.so" ]] || missing+=("GStreamer $p")
done
[[ -f "$SQL_DIR/libqsqlite.so" ]] || missing+=("Qt libqsqlite.so")
[[ -f "$APPDIR/usr/plugins/platforms/libqxcb.so" ]] || missing+=("Qt libqxcb.so")
[[ -f "$APPDIR/usr/plugins/platforms/libqoffscreen.so" ]] || missing+=("Qt libqoffscreen.so")
((${#missing[@]} == 0)) || die "missing in the AppDir: ${missing[*]}"
grep -q "radiostation-env.sh" "$APPDIR/AppRun" || die "AppRun does not source radiostation-env.sh"

# ---------------------------------------------------------------------------
# 8. AppImage.
# ---------------------------------------------------------------------------
OUTPUT_FILE="$OUT_DIR/RadioStation-$VERSION-x86_64.AppImage"
mkdir -p "$OUT_DIR"
rm -f -- "$OUTPUT_FILE"
(
    cd "$OUT_DIR"
    OUTPUT="$OUTPUT_FILE" LINUXDEPLOY_OUTPUT_VERSION="$VERSION" \
        "$PLUGIN_APPIMAGE" --appdir "$APPDIR"
)
[[ -f "$OUTPUT_FILE" ]] || die "the AppImage was not made"

max_glibc="$(find "$APPDIR" -type f \( -name '*.so*' -o -perm -u+x \) -print0 |
    xargs -0 objdump -T 2>/dev/null | grep -o 'GLIBC_[0-9][0-9.]*' | sort -Vu | tail -n 1 || true)"

echo
info "AppImage: $OUTPUT_FILE"
info "size:     $(du -h "$OUTPUT_FILE" | cut -f1) ($(stat -c %s "$OUTPUT_FILE") bytes)"
info "sha256:   $(sha256sum "$OUTPUT_FILE" | cut -d' ' -f1)"
info "highest glibc symbol version: ${max_glibc:-unknown}"
