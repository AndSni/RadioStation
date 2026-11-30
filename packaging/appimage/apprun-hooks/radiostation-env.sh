#! /usr/bin/env bash
# shellcheck shell=bash
# AppRun hook for RadioStation. The linuxdeploy AppRun sources this file.
# build-appimage.sh writes the project version into the registry file name
# below when it copies this file into the AppDir.

# Use a GStreamer registry of our own, so that the bundled plugins and the
# plugins of the host do not mix in one registry file.
_rs_cache_dir="${XDG_CACHE_HOME:-$HOME/.cache}/radiostation"
mkdir -p "$_rs_cache_dir" 2>/dev/null || true
export GST_REGISTRY_1_0="$_rs_cache_dir/gstreamer-registry-@RS_VERSION@-x86_64.bin"
unset _rs_cache_dir

# Plugins from the host must not load. The bundled GStreamer plugins come
# from GST_PLUGIN_SYSTEM_PATH_1_0 (set by the linuxdeploy-plugin-gstreamer
# hook). The bundled Qt plugins come from qt.conf next to rs_app.
unset GST_PLUGIN_PATH GST_PLUGIN_PATH_1_0
unset QT_PLUGIN_PATH
