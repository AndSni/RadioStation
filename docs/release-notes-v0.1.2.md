**RadioStation 0.1.2** is a packaging-only release. The behaviour of the app
is the same as in 0.1.1.

### New: AppImage

This release has a ready-to-run AppImage for x86_64 Linux:

```sh
chmod +x RadioStation-0.1.2-x86_64.AppImage
./RadioStation-0.1.2-x86_64.AppImage
```

- Requirements: glibc 2.39 or newer (for example Ubuntu 24.04+, Debian 13+,
  Fedora 40+).
- Qt 6.11, GStreamer and the GStreamer plugins are inside the AppImage.
- Audio goes through the PulseAudio, PipeWire or ALSA of your system.
- The AppImage needs `libfuse2`. Without FUSE, start it with
  `--appimage-extract-and-run`.

### Integrity

The AppImage has no signature. Download `SHA256SUMS` from this release and
check the file:

```sh
sha256sum -c SHA256SUMS
```

### Other changes

- The release workflow builds, tests and smoke-tests the AppImage on
  ubuntu-24.04 and attaches it to the release.

See [CHANGELOG.md](https://github.com/AndSni/RadioStation/blob/v0.1.2/CHANGELOG.md)
for the full history.
