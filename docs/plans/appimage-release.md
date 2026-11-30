# Plan: AppImage packaging and GitHub release (v0.1.2)

## Facts

- `rs_app` has no `--version` flag. The smoke test is a timed offscreen start with temporary XDG folders.
- The host is Fedora 45 (glibc 2.44). An AppImage from this host runs only on glibc 2.44 or newer. Use the local build only for smoke tests.
- The published AppImage comes from GitHub Actions on `ubuntu-24.04` (glibc 2.39 floor: Ubuntu 24.04+, Debian 13, Fedora 40+).
- Qt `sqldrivers/` has drivers that need libraries that are not installed. The script keeps only `libqsqlite.so`.
- miniaudio must use the audio libraries of the host. The AppImage must not contain `libpulse*`, `libasound*`, `libjack*` or `libpipewire*`.
- GStreamer must use its own registry file, so that the bundled plugins and the host plugins do not mix.

## Decision: new release v0.1.2 (packaging only)

- The tag must point to the source that builds the binary. Tag `v0.1.1` has no script and no workflow.
- The version in the app, the file name and the tag are then the same.
- Do not change release `v0.1.1`.

## Files

| Action | Path |
|---|---|
| create | `packaging/appimage/build-appimage.sh` (executable) |
| create | `packaging/appimage/smoke-test.sh` (executable) |
| create | `packaging/appimage/apprun-hooks/radiostation-env.sh` |
| create | `.github/workflows/release.yml` |
| create | `docs/release-notes-v0.1.2.md` |
| create | `docs/plans/appimage-release.md` (this file) |
| modify | `CMakeLists.txt`: `project(RadioStation VERSION 0.1.2 ...)` |
| modify | `.gitignore`: `build-appimage/`, `AppDir/`, `squashfs-root/`, `*.AppImage`, `*.AppImage.zsync`, `SHA256SUMS` |
| modify | `README.md`: new section "Download (AppImage)" above "Building" |
| modify | `CHANGELOG.md`: entry `[0.1.2]`, section "Added" |

## Step 1: `build-appimage.sh`

1. Use `set -euo pipefail`. Read the inputs from the environment, with defaults: `BUILD_DIR=build-appimage`, `APPDIR=$BUILD_DIR/AppDir`, `QMAKE` (`qmake6`, then `qmake`), `TOOLS_DIR=${XDG_CACHE_HOME:-$HOME/.cache}/radiostation-appimage-tools`, `OUT_DIR=$PWD`.
2. Download the tools with pinned versions and SHA256 values: linuxdeploy, linuxdeploy-plugin-qt and linuxdeploy-plugin-appimage (fixed release tags), and linuxdeploy-plugin-gstreamer (fixed commit). Do not use `continuous` URLs. Find the real tags and SHA256 values with `gh` and write them into the script. Download to `.part`, check with `sha256sum -c`, then move. Stop on a mismatch. Export `APPIMAGE_EXTRACT_AND_RUN=1` (no FUSE in CI).
3. Build with CMake: Release, Ninja, `CMAKE_INSTALL_PREFIX=/usr`. Install with `DESTDIR=$APPDIR`.
4. Find the GStreamer plugin folder and helper folder with `pkg-config`. Use the Fedora and Ubuntu paths as fallbacks.
5. Qt: add the Wayland platform plugin if it exists (else give a warning). Set `EXTRA_QT_MODULES="waylandclient;svg"`.
6. Run linuxdeploy with `--plugin qt --plugin gstreamer`, the desktop file and the icon. Exclude `libpulse*`, `libasound*`, `libjack*`, `libpipewire*` and `libsndfile*`.
7. Prune: remove all SQL drivers except `libqsqlite.so`. Remove the GStreamer sink and video plugins that the app does not use (pulseaudio, alsa, jack, pipewire, oss, v4l2, libcamera, ximagesink, xvimagesink, gtk, qml6, va, nv, vulkan, opengl, gl). Stop if a host audio library stays in the AppDir.
8. Make sure that these items exist, else stop: GStreamer `coreelements`, `playback`, `audioconvert`, `audioresample`, `app`, `replaygain`, `lame`, `vorbis`, `opus`, `ogg`, `shout2`, `libav`, `typefindfunctions`, `id3demux`, `audioparsers`, `flac`, `mpg123`, `pbtypes`; Qt `libqsqlite.so` and `libqxcb.so`.
9. Copy the AppRun hook. The hook sets `GST_REGISTRY_1_0` to a file in `~/.cache/radiostation/` whose name includes the version. It also clears `GST_PLUGIN_PATH` and `GST_PLUGIN_PATH_1_0`.
10. Make `RadioStation-<version>-x86_64.AppImage`. Show its size, its SHA256 and the highest `GLIBC_` symbol version.

## Step 2: `smoke-test.sh <AppImage>`

1. Put `HOME` and the XDG folders in a temporary folder. Set `QT_QPA_PLATFORM=offscreen`, `QT_DEBUG_PLUGINS=1` and `GST_DEBUG=2`.
2. Run `timeout 15` on the AppImage. The exit code must be 124 (the app was still running).
3. `live.log` must contain "RadioStation starting". It must not contain "Failed to open the library database".
4. `libqsqlite.so` must load from inside the AppImage. The log must not contain "Could not load the Qt platform plugin".
5. Extract the AppImage. Run `ldd` on the bundled plugins: there must be no "not found".
6. Size: give a warning if the file is larger than 250 MB. Stop if it is smaller than 40 MB.

## Step 3: `.github/workflows/release.yml`

- Triggers: a pushed tag `v*`, and `workflow_dispatch` with a `tag` input. Permission: `contents: write`. Runner: `ubuntu-24.04`.
- Steps: checkout the tag; install Qt 6.11 as in `ci.yml`; install the apt packages from `ci.yml` and `gstreamer1.0-plugins-base`, `libxcb-cursor0`, `file`; build and run `ctest`; run `build-appimage.sh` and `smoke-test.sh`; write `SHA256SUMS`; make the release if it does not exist and upload the AppImage and `SHA256SUMS`.
- Cache the tools folder with `actions/cache`.
- Do not sign the AppImage. `SHA256SUMS` gives the integrity check. No keys and no secrets go into the repository.

## Step 4: Docs

- README: how to download, `chmod +x` and start the AppImage. It needs glibc 2.39 or newer. Audio goes through the PulseAudio, PipeWire or ALSA of the host. How to check `SHA256SUMS`. `libfuse2` is necessary, or use `--appimage-extract-and-run`.
- `docs/release-notes-v0.1.2.md`: a packaging-only release. The app behaviour does not change.
- CHANGELOG: add the `[0.1.2]` entry.

## Step 5: Verify, commit and release

1. Build and smoke-test the AppImage on this computer.
2. Build the project and run all `ctest` tests. All tests must pass.
3. Make sure that git does not include an AppImage, a build folder, a tool binary or a secret.
4. Commit 1: "packaging: AppImage build script, smoke test and release workflow". Commit 2: "release: bump version to 0.1.2".
5. Push `main`. Wait until CI passes.
6. Make the annotated tag `v0.1.2` and push it. Wait until the Release workflow passes.
7. Make sure that release `v0.1.2` has the AppImage and `SHA256SUMS`. Download the AppImage and run `smoke-test.sh` on it.

## Risks

- A pinned tool changes: the checksum check stops the script. A version bump is a deliberate edit.
- plugin-qt fails on the missing libraries of other SQL drivers: install `libpq5` and `libodbc2` in CI, or exclude those libraries.
- The Wayland plugin is missing in Qt from aqt: the script gives only a warning. The xcb plugin also works on Wayland through XWayland.
