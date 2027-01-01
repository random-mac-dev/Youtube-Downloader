# Third-party tools used by YouTube Downloader 2.7.1 Intel Beta

The app downloads these tools into the current user’s Application Support folder during setup.
The Swift app launches them as child processes and does not link their libraries into the app binary.

## yt-dlp 2026.08.19

- File: `yt-dlp` (renamed from the official `yt-dlp_macos` asset)
- Project: https://github.com/yt-dlp/yt-dlp
- Release: https://github.com/yt-dlp/yt-dlp/releases/tag/2026.08.19
- Original SHA-256: `0f192b7ec147ab6288885d6351d9ab67367640029b4377576ef46dd79cf7b202`
- Official executable contains both x86_64 and arm64 slices; this edition runs the x86_64 slice.
- Upstream states that its PyInstaller executables contain GPLv3-or-later code and that the combined executable is GPLv3-or-later. See `yt-dlp-THIRD_PARTY_LICENSES.txt` and `GPL-3.0.txt` in this directory.

## FFmpeg and FFprobe 9.0.2

- Files: `ffmpeg`, `ffprobe`
- Project: https://ffmpeg.org/
- Source release: https://ffmpeg.org/releases/ffmpeg-9.0.2.tar.xz
- Binary provider: https://evermeet.cx/ffmpeg/
- FFmpeg archive SHA-256: `4acc0be580f9b2788029eb7bd4d645ff87968911b0a62aeeb3940d42d54558d5`
- FFprobe archive SHA-256: `24a9c968cd4da72d99c7245e914b921815835eb6dff01d99868031aebaf1d439`
- Architecture: x86_64
- Minimum OS encoded in both binaries: macOS 10.13
- The binaries report a GPLv3 configuration, including libx264, libx265, and libmp3lame. See `FFmpeg-COPYING.GPLv3.txt`.

