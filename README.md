# YouTube Downloader 2.7.1 Intel Beta

This beta targets Intel Macs running macOS Catalina 10.15 through macOS 26. The compiled minimum is 10.15. Actual first launch and the download pipeline still need testing on Intel hardware.

## First test on Catalina

1. Open the DMG and drag YouTube Downloader Intel into Applications.
2. Open the app. If Catalina blocks this ad hoc signed beta, use System Preferences → Security & Privacy → General to review the blocked app.
3. Accept Install Tools. Confirm the status becomes “Tools are ready.” Since each job looks up the installed tools when it starts, setup can continue in the same app session.
4. Paste a YouTube link with Command-V and start an MP4 download using a video you own or have permission to save.
5. Open the result in QuickTime. Try an MP3 download and a local conversion too, then quit and reopen to confirm setup stays complete.
6. Repeat on the Intel iMac running macOS 26. If either Mac fails, record the macOS version, the step and the app’s Details output. For a crash, save the macOS crash report.

The tool files are installed separately under `~/Library/Application Support/YouTube Downloader Intel/Tools`. This beta uses pinned, checksum verified downloads and checks that each tool starts before installing it. The pinned yt-dlp version can still be affected by YouTube changes.

## Rebuild

On a Mac with a current Xcode or Command Line Tools, run `zsh Scripts/package-release.sh` from this folder. The script builds the app, DMG and ZIP into `dist`.
