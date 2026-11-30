#!/usr/bin/env bash
# Smoke test for a RadioStation AppImage.
#
# Usage: packaging/appimage/smoke-test.sh RadioStation-<version>-x86_64.AppImage
#
# The test starts the app offscreen with an empty HOME, lets it run for
# 15 seconds and then checks the logs. It also extracts the AppImage and
# runs ldd on the bundled plugins.
set -euo pipefail

die() {
    echo "smoke-test: FAIL: $*" >&2
    exit 1
}
info() {
    echo "smoke-test: $*"
}

[[ $# -eq 1 ]] || die "usage: $0 <AppImage>"
APPIMAGE_FILE="$(realpath -e "$1")" || die "file not found: $1"
[[ -f "$APPIMAGE_FILE" ]] || die "not a file: $APPIMAGE_FILE"
chmod +x "$APPIMAGE_FILE"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/rs-smoke.XXXXXX")"
cleanup() {
    rm -rf -- "$WORK"
}
trap cleanup EXIT

# ---------------------------------------------------------------------------
# 1. Size.
# ---------------------------------------------------------------------------
size_bytes="$(stat -c %s "$APPIMAGE_FILE")"
size_mb=$((size_bytes / 1048576))
info "size: $size_mb MB"
((size_mb >= 40)) || die "the AppImage is smaller than 40 MB; something is missing"
if ((size_mb > 250)); then
    echo "smoke-test: WARNING: the AppImage is larger than 250 MB" >&2
fi

# ---------------------------------------------------------------------------
# 2. Timed offscreen start in a clean HOME.
# ---------------------------------------------------------------------------
mkdir -p "$WORK/home" "$WORK/config" "$WORK/data" "$WORK/cache" "$WORK/state" "$WORK/runtime"
chmod 700 "$WORK/runtime"
RUN_LOG="$WORK/run.log"

set +e
env -u GST_PLUGIN_PATH -u GST_PLUGIN_PATH_1_0 \
    -u LD_LIBRARY_PATH -u LD_PRELOAD -u QT_PLUGIN_PATH -u QML2_IMPORT_PATH -u QML_IMPORT_PATH \
    HOME="$WORK/home" \
    XDG_CONFIG_HOME="$WORK/config" \
    XDG_DATA_HOME="$WORK/data" \
    XDG_CACHE_HOME="$WORK/cache" \
    XDG_STATE_HOME="$WORK/state" \
    XDG_RUNTIME_DIR="$WORK/runtime" \
    TMPDIR="$WORK" \
    QT_QPA_PLATFORM=offscreen \
    QT_DEBUG_PLUGINS=1 \
    QT_FORCE_STDERR_LOGGING=1 \
    GST_DEBUG=2 \
    APPIMAGE_EXTRACT_AND_RUN=1 \
    timeout -k 5 15 "$APPIMAGE_FILE" >"$RUN_LOG" 2>&1
rc=$?
set -e

LIVE_LOG="$WORK/data/RadioStation/RadioStation/live.log"
show_logs() {
    echo "----- run.log (last 40 lines) -----" >&2
    tail -n 40 "$RUN_LOG" >&2 || true
    echo "----- live.log -----" >&2
    cat "$LIVE_LOG" >&2 2>/dev/null || echo "(no live.log)" >&2
}

if [[ $rc -ne 124 ]]; then
    show_logs
    die "exit code $rc; expected 124 (the app must still run after 15 s)"
fi
info "the app ran for 15 s (exit code 124)"

# ---------------------------------------------------------------------------
# 3. Logs.
# ---------------------------------------------------------------------------
[[ -f "$LIVE_LOG" ]] || {
    show_logs
    die "live.log not found"
}
grep -q "RadioStation starting" "$LIVE_LOG" || {
    show_logs
    die "live.log does not contain 'RadioStation starting'"
}
if grep -q -e "Failed to open the library database" -e "Failed to open database" "$LIVE_LOG" "$RUN_LOG"; then
    show_logs
    die "the library database did not open"
fi
grep -q "Database opened at" "$LIVE_LOG" || {
    show_logs
    die "live.log does not contain 'Database opened at'"
}
info "live.log: start and database open are OK"

if grep -q "Could not load the Qt platform plugin" "$RUN_LOG"; then
    show_logs
    die "the Qt platform plugin did not load"
fi

# QT_DEBUG_PLUGINS prints '"<path>/libqsqlite.so" loaded library' for the
# driver that Qt loads. With APPIMAGE_EXTRACT_AND_RUN=1 and TMPDIR=$WORK, the
# AppImage root is $WORK/appimage_extracted_<hash>. Only one libqsqlite.so
# may load, and it must be the bundled one.
loaded_sqlite="$(grep -o '"[^"]*/libqsqlite\.so" loaded library' "$RUN_LOG" | sort -u || true)"
if [[ -z "$loaded_sqlite" ]]; then
    show_logs
    die "no 'libqsqlite.so\" loaded library' line in the log"
fi
while IFS= read -r line; do
    if [[ "$line" != "\"$WORK/appimage_extracted_"*"/usr/plugins/sqldrivers/libqsqlite.so\" loaded library" ]]; then
        show_logs
        die "libqsqlite.so loaded from outside the AppImage: $line"
    fi
done <<<"$loaded_sqlite"
info "Qt: libqsqlite.so came from the AppImage; the platform plugin loaded"

# GStreamer puts a plugin that crashes or fails to load on a blacklist and
# continues. A required plugin must load.
GST_REQUIRED=(
    coreelements playback audioconvert audioresample app replaygain lame
    vorbis opus ogg shout2 libav typefindfunctions id3demux audioparsers
    flac mpg123 pbtypes
)
failed_plugins="$(sed -n 's|.*Plugin file .*/libgst\([A-Za-z0-9_]*\)\.so failed to load.*|\1|p' "$RUN_LOG" | sort -u)"
if [[ -n "$failed_plugins" ]]; then
    echo "smoke-test: WARNING: GStreamer plugins that failed to load: $(echo "$failed_plugins" | tr '\n' ' ')" >&2
    for p in "${GST_REQUIRED[@]}"; do
        if grep -qx "$p" <<<"$failed_plugins"; then
            show_logs
            die "the required GStreamer plugin '$p' failed to load"
        fi
    done
fi
info "GStreamer: all required plugins loaded"

# ---------------------------------------------------------------------------
# 4. ldd on the bundled plugins.
# ---------------------------------------------------------------------------
(cd "$WORK" && "$APPIMAGE_FILE" --appimage-extract >/dev/null)
ROOT="$WORK/squashfs-root"
[[ -d "$ROOT/usr" ]] || die "extract failed"

not_found=()
while IFS= read -r -d '' lib; do
    missing="$(LD_LIBRARY_PATH="$ROOT/usr/lib" ldd "$lib" 2>/dev/null | grep "not found" || true)"
    if [[ -n "$missing" ]]; then
        not_found+=("${lib#"$ROOT"/}: $(echo "$missing" | tr -s ' \t\n' ' ')")
    fi
done < <(find "$ROOT/usr/plugins" "$ROOT/usr/lib/gstreamer-1.0" -type f -name '*.so' -print0)
if ((${#not_found[@]} > 0)); then
    printf '  %s\n' "${not_found[@]}" >&2
    die "${#not_found[@]} bundled plugins have a library that is 'not found'"
fi
info "ldd: all bundled plugins resolve"

for l in libpulse libasound libjack libpipewire; do
    if [[ -n "$(find "$ROOT" -name "$l*" -print -quit)" ]]; then
        die "the AppImage contains $l*"
    fi
done
info "no host audio libraries in the AppImage"

info "PASS"
