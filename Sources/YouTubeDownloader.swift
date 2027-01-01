import SwiftUI
import AppKit
import Darwin
import CryptoKit

final class DownloadModel: ObservableObject {
    @Published var url = ""
    @Published var folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSHomeDirectory())
    @Published var format = 0
    @Published var downloadQuality = 0
    @Published var audioQuality = 1
    @Published var selectedTab = 0
    @Published var converterSource: URL?
    @Published var converterPreset = 0
    @Published var converterQuality = 0
    @Published var status = "Paste a YouTube link to get started."
    @Published var progress: Double = 0
    @Published var isDownloading = false
    @Published var log = ""
    @Published var phase = "Ready"

    private var process: Process?
    private var partialLine = ""
    private var downloadedFile: URL?
    @Published var latestOutput: URL?
    private var duration: Double = 0
    private var cancelled = false
    private var filesBeforeDownload: Set<String>?

    private func diagnostic(_ message: String) {
        let logs = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Logs", isDirectory: true)
        guard let directory = logs else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("YouTube Downloader Intel.log")
        let stamp = ISO8601DateFormatter().string(from: Date())
        let data = "[\(stamp)] \(message)\n".data(using: .utf8) ?? Data()
        if !FileManager.default.fileExists(atPath: file.path) { FileManager.default.createFile(atPath: file.path, contents: nil) }
        guard let handle = try? FileHandle(forWritingTo: file) else { return }
        handle.seekToEndOfFile()
        handle.write(data)
        handle.closeFile()
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        if panel.runModal() == .OK, let selection = panel.url { folder = selection }
    }

    func openFolder() {
        if let latestOutput { NSWorkspace.shared.activateFileViewerSelecting([latestOutput]) }
        else if selectedTab == 1, let converterSource { NSWorkspace.shared.open(converterSource.deletingLastPathComponent()) }
        else { NSWorkspace.shared.open(folder) }
    }

    func chooseVideo() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.message = "Choose a video to convert for QuickTime."
        guard panel.runModal() == .OK, let file = panel.url else { return }
        converterSource = file
        status = "Ready to convert \(file.lastPathComponent)."
        phase = "Ready"
        progress = 0
        latestOutput = nil
    }

    func startConversion() {
        guard !isDownloading else { return }
        guard let file = converterSource else {
            status = "Choose a video first."
            return
        }
        guard executable("ffmpeg") != nil, executable("ffprobe") != nil else {
            installTools()
            return
        }
        log = ""
        latestOutput = nil
        cancelled = false
        isDownloading = true
        convert(file, preset: converterPreset, quality: converterQuality)
    }

    func start() {
        guard !isDownloading else { return }
        diagnostic("Download button pressed")
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let link = URL(string: trimmed),
              ["http", "https"].contains(link.scheme?.lowercased() ?? ""),
              let host = link.host?.lowercased(),
              host == "youtube.com" || host.hasSuffix(".youtube.com") || host == "youtu.be" || host == "www.youtu.be" else {
            status = "Enter a valid YouTube link."
            return
        }
        guard let downloader = executable("yt-dlp") else {
            installTools()
            return
        }
        guard let ffmpeg = executable("ffmpeg"), executable("ffprobe") != nil else {
            installTools()
            return
        }

        if format == 0, let id = videoID(from: link), let savedSource = existingSource(for: id) {
            log = "Reusing downloaded video: \(savedSource.lastPathComponent)\n"
            latestOutput = nil
            cancelled = false
            isDownloading = true
            convert(savedSource, preset: 0, quality: downloadQuality)
            return
        }

        let task = Process()
        diagnostic("Bundled tools found; preparing yt-dlp")
        task.executableURL = downloader
        var args = ["--ignore-config", "--newline", "--progress", "--no-playlist", "--no-overwrites", "--paths", folder.path,
                    "--output", format == 0 ? "%(title).170B [%(id)s].%(ext)s" :
                        "%(title).170B [%(id)s] - MP3 \(audioBitrate)k.%(ext)s",
                    "--print", "after_move:CODEX_FILE:%(filepath)s",
                    "--ffmpeg-location", ffmpeg.deletingLastPathComponent().path]
        if format == 0 {
            args += ["-f", "bv*[vcodec^=avc1]+ba[acodec^=mp4a]/b[vcodec^=avc1][acodec^=mp4a]/bv*+ba/b", "--merge-output-format", "mp4", "--remux-video", "mp4"]
        } else {
            args += ["-x", "--audio-format", "mp3", "--audio-quality", "\(audioBitrate)K"]
        }
        args.append(trimmed)
        task.arguments = args
        task.environment = processEnvironment()

        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe
        partialLine = ""
        log = ""
        progress = 0
        phase = "Downloading"
        downloadedFile = nil
        filesBeforeDownload = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))
            .map { Set($0.map(\.standardizedFileURL.path)) }
        latestOutput = nil
        cancelled = false
        status = "Starting download…"
        isDownloading = true
        process = task

        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
            DispatchQueue.main.async { [weak self] in self?.receive(chunk) }
        }
        task.terminationHandler = { [weak self] finished in
            pipe.fileHandleForReading.readabilityHandler = nil
            let remainder = pipe.fileHandleForReading.readDataToEndOfFile()
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                if let tail = String(data: remainder, encoding: .utf8) { self.receive(tail + "\n") }
                self.isDownloading = false
                self.process = nil
                if self.cancelled {
                    self.phase = "Cancelled"
                    self.status = "Download cancelled."
                } else if finished.terminationStatus == 0 {
                    self.finishDownload()
                } else {
                    self.phase = "Error"
                    self.status = "Download failed. See details below."
                }
            }
        }
        do {
            diagnostic("Launching yt-dlp")
            try task.run()
            diagnostic("yt-dlp launched with process ID \(task.processIdentifier)")
        }
        catch {
            diagnostic("yt-dlp launch failed: \(error.localizedDescription)")
            isDownloading = false
            process = nil
            phase = "Error"
            pipe.fileHandleForReading.readabilityHandler = nil
            status = "Could not start yt-dlp: \(error.localizedDescription)"
        }
    }

    func cancel() {
        cancelled = true
        guard let process, process.isRunning else { status = "Cancelling…"; return }
        process.terminate()
        status = "Cancelling…"
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self = self, self.process === process, process.isRunning else { return }
            Darwin.kill(process.processIdentifier, SIGKILL)
        }
    }

    private func receive(_ chunk: String) {
        partialLine += chunk.replacingOccurrences(of: "\r", with: "\n")
        let lines = partialLine.components(separatedBy: "\n")
        partialLine = lines.last ?? ""
        for line in lines.dropLast() where !line.isEmpty {
            if line.hasPrefix("CODEX_FILE:") {
                downloadedFile = URL(fileURLWithPath: String(line.dropFirst("CODEX_FILE:".count)))
                continue
            }
            log += line + "\n"
            if log.count > 18000 { log = String(log.suffix(14000)) }
            if line.hasPrefix("[download]") {
                if let range = line.range(of: #"\d+(?:\.\d+)?%"#, options: .regularExpression),
                   let value = Double(line[range].dropLast()) {
                    progress = min(1, max(0, value / 100))
                    status = "Downloading… \(Int(value))%"
                } else {
                    status = "Downloading…"
                }
            } else if line.hasPrefix("[ExtractAudio]") || line.hasPrefix("[Merger]") || line.hasPrefix("[VideoRemuxer]") {
                status = line
            } else if line.hasPrefix("out_time_ms=") || line.hasPrefix("out_time_us=") {
                if let micros = Double(line.split(separator: "=").last ?? ""), duration > 0 {
                    progress = min(0.99, micros / 1_000_000 / duration)
                    status = "Converting for QuickTime… \(Int(progress * 100))%"
                }
            }
        }
    }

    private func finishDownload() {
        guard format == 0 else {
            let cachedFile = URL(string: url.trimmingCharacters(in: .whitespacesAndNewlines))
                .flatMap(videoID(from:)).flatMap { existingAudio(for: $0, bitrate: audioBitrate) }
            guard let file = [downloadedFile, cachedFile].compactMap({ $0 })
                .first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
                phase = "Error"
                status = "Download finished, but its MP3 could not be found."
                return
            }
            progress = 1
            phase = "Complete"
            latestOutput = file
            status = "MP3 ready: \(file.lastPathComponent)"
            return
        }
        let cachedFile = URL(string: url.trimmingCharacters(in: .whitespacesAndNewlines))
            .flatMap(videoID(from:)).flatMap(existingSource(for:))
        guard let file = [downloadedFile, cachedFile].compactMap({ $0 }).first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            phase = "Error"
            status = "Download finished, but its file could not be found."
            return
        }
        let sourceWasCreatedByThisDownload = downloadedFile?.standardizedFileURL == file.standardizedFileURL &&
            filesBeforeDownload?.contains(file.standardizedFileURL.path) == false
        convert(file, preset: 0, quality: downloadQuality,
                removeSourceOnSuccess: sourceWasCreatedByThisDownload)
    }

    private func videoID(from link: URL) -> String? {
        let host = link.host?.lowercased() ?? ""
        if host == "youtu.be" || host == "www.youtu.be" {
            return link.pathComponents.dropFirst().first
        }
        if let id = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "v" })?.value {
            return id
        }
        let parts = link.pathComponents
        if parts.count > 2 && ["shorts", "live", "embed"].contains(parts[1]) { return parts[2] }
        return nil
    }

    private func existingSource(for id: String) -> URL? {
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return nil }
        return files.first { $0.lastPathComponent.hasSuffix("[\(id)].mp4") && !$0.lastPathComponent.contains(" QuickTime") }
    }

    private var audioBitrate: Int { [128, 192, 320][min(max(audioQuality, 0), 2)] }

    private func existingAudio(for id: String, bitrate: Int) -> URL? {
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return nil }
        return files.first { $0.lastPathComponent.hasSuffix("[\(id)] - MP3 \(bitrate)k.mp3") }
    }

    private func convert(_ source: URL, preset: Int, quality: Int, removeSourceOnSuccess: Bool = false) {
        guard let ffmpeg = executable("ffmpeg"), let ffprobe = executable("ffprobe") else {
            isDownloading = false
            phase = "Error"
            installTools()
            return
        }
        isDownloading = true
        phase = "Analyzing"
        status = "Checking the video…"
        progress = 0
        startProbe(source, using: ffprobe, ffmpeg: ffmpeg, preset: preset, quality: quality, removeSourceOnSuccess: removeSourceOnSuccess)
    }

    private func startProbe(_ source: URL, using ffprobe: URL, ffmpeg: URL, preset: Int, quality: Int, removeSourceOnSuccess: Bool) {
        let task = Process()
        task.executableURL = ffprobe
        task.arguments = ["-v", "error", "-show_entries", "stream=codec_type,codec_name,width,height:format=duration", "-of", "json", source.path]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch {
            isDownloading = false
            phase = "Error"
            status = "Could not analyze video: \(error.localizedDescription)"
            return
        }
        process = task
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let info = Self.readProbeOutput(from: task, pipe: pipe)
            DispatchQueue.main.async { [weak self] in
                self?.completeProbe(info, source: source, ffmpeg: ffmpeg, preset: preset, quality: quality, removeSourceOnSuccess: removeSourceOnSuccess, probeProcess: task)
            }
        }
    }

    private func completeProbe(_ info: (video: String?, audio: String?, duration: Double, width: Int, height: Int), source: URL, ffmpeg: URL, preset: Int, quality: Int, removeSourceOnSuccess: Bool, probeProcess: Process) {
        if process === probeProcess { process = nil }
        if cancelled {
            isDownloading = false
            phase = "Cancelled"
            status = "Conversion cancelled."
        } else if info.video == nil {
            isDownloading = false
            phase = "Error"
            status = "This file has no readable video track."
        } else {
            launchConversion(source, info: info, ffmpeg: ffmpeg, preset: preset, quality: quality, removeSourceOnSuccess: removeSourceOnSuccess)
        }
    }

    private func launchConversion(_ source: URL, info videoInfo: (video: String?, audio: String?, duration: Double, width: Int, height: Int), ffmpeg: URL, preset: Int, quality: Int, forceSoftware: Bool = false, removeSourceOnSuccess: Bool = false) {
        duration = videoInfo.duration
        let name = source.deletingPathExtension().lastPathComponent
        let presetName = ["H264", "HEVC", "ProRes"][min(max(preset, 0), 2)]
        let modeName = quality == 0 ? "Fast" : quality == 1 ? "Balanced" : "High Quality"
        let suffix = " - \(presetName) \(modeName)"
        let fileExtension = preset == 2 ? "mov" : "mp4"
        var output = source.deletingLastPathComponent().appendingPathComponent(name + suffix + "." + fileExtension)
        var number = 2
        while FileManager.default.fileExists(atPath: output.path) {
            output = source.deletingLastPathComponent().appendingPathComponent(name + suffix + " \(number)." + fileExtension)
            number += 1
        }
        let finalOutput = output
        phase = "Converting"
        status = forceSoftware ? "Hardware encoder unavailable; using fast software conversion…" : preset == 2 ? "Converting to ProRes…" : quality == 0 && preset == 0 ? "Using your Mac’s video encoder…" : "Converting for QuickTime…"
        progress = 0
        let task = Process()
        task.executableURL = ffmpeg
        var args = ["-nostdin", "-n", "-hide_banner", "-loglevel", "error", "-progress", "pipe:1", "-i", source.path,
                    "-map", "0:v:0", "-map", "0:a:0?", "-sn", "-dn"]
        if preset == 0 && quality == 0 && !forceSoftware {
            let pixels = videoInfo.width * videoInfo.height
            let bitrate = pixels <= 1280 * 720 ? "3M" : pixels <= 1920 * 1080 ? "6M" : pixels <= 2560 * 1440 ? "10M" : "20M"
            args += ["-c:v", "h264_videotoolbox", "-b:v", bitrate, "-profile:v", "high", "-pix_fmt", "yuv420p"]
        } else if preset == 0 {
            args += ["-c:v", "libx264", "-preset", quality == 0 ? "ultrafast" : quality == 1 ? "veryfast" : "medium",
                     "-crf", quality == 0 ? "25" : quality == 1 ? "23" : "18", "-pix_fmt", "yuv420p"]
        } else if preset == 1 {
            args += ["-c:v", "libx265", "-preset", quality == 0 ? "ultrafast" : quality == 1 ? "fast" : "medium",
                     "-crf", quality == 0 ? "28" : quality == 1 ? "25" : "21", "-pix_fmt", "yuv420p", "-tag:v", "hvc1"]
        } else {
            args += ["-c:v", "prores_ks", "-profile:v", quality == 0 ? "1" : quality == 1 ? "2" : "3", "-pix_fmt", "yuv422p10le"]
        }
        if preset == 2 { args += ["-c:a", "pcm_s16le"] }
        else { args += ["-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart"] }
        args.append(finalOutput.path)
        task.arguments = args
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe
        partialLine = ""
        process = task
        isDownloading = true
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
            DispatchQueue.main.async { [weak self] in self?.receive(chunk) }
        }
        task.terminationHandler = { [weak self] finished in
            pipe.fileHandleForReading.readabilityHandler = nil
            let remainder = pipe.fileHandleForReading.readDataToEndOfFile()
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                if let tail = String(data: remainder, encoding: .utf8) { self.receive(tail + "\n") }
                self.process = nil
                self.isDownloading = false
                if self.cancelled {
                    try? FileManager.default.removeItem(at: finalOutput)
                    self.phase = "Cancelled"
                    self.status = "Conversion cancelled."
                } else if finished.terminationStatus == 0 {
                    var sourceRemovalFailed = false
                    if removeSourceOnSuccess && source.standardizedFileURL != finalOutput.standardizedFileURL {
                        do { try FileManager.default.removeItem(at: source) }
                        catch {
                            sourceRemovalFailed = true
                            self.log += "Could not remove the temporary download: \(error.localizedDescription)\n"
                        }
                    }
                    self.progress = 1
                    self.phase = "Complete"
                    self.latestOutput = finalOutput
                    self.status = sourceRemovalFailed ?
                        "Video saved, but the original download could not be removed. See details." :
                        "QuickTime-ready video saved: \(finalOutput.lastPathComponent)"
                } else if preset == 0 && quality == 0 && !forceSoftware {
                    try? FileManager.default.removeItem(at: finalOutput)
                    self.log += "Hardware encoder unavailable. Retrying with libx264.\n"
                    self.launchConversion(source, info: videoInfo, ffmpeg: ffmpeg, preset: preset, quality: quality, forceSoftware: true, removeSourceOnSuccess: removeSourceOnSuccess)
                } else {
                    try? FileManager.default.removeItem(at: finalOutput)
                    self.phase = "Error"
                    self.status = "Conversion failed. See details below."
                }
            }
        }
        do { try task.run() } catch { process = nil; isDownloading = false; phase = "Error"; status = error.localizedDescription }
    }

    private static func readProbeOutput(from task: Process, pipe: Pipe) -> (video: String?, audio: String?, duration: Double, width: Int, height: Int) {
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { return (nil, nil, 0, 0, 0) }
        guard let info = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return (nil, nil, 0, 0, 0) }
        let streams = info["streams"] as? [[String: Any]] ?? []
        let videoStream = streams.first { $0["codec_type"] as? String == "video" }
        let video = videoStream?["codec_name"] as? String
        let audio = streams.first { $0["codec_type"] as? String == "audio" }?["codec_name"] as? String
        let duration = Double((info["format"] as? [String: Any])?["duration"] as? String ?? "") ?? 0
        return (video, audio, duration, videoStream?["width"] as? Int ?? 0, videoStream?["height"] as? Int ?? 0)
    }

    private static var toolsDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("YouTube Downloader Intel/Tools", isDirectory: true)
    }

    private func executable(_ name: String) -> URL? {
        let candidate = Self.toolsDirectory.appendingPathComponent(name)
        return FileManager.default.isExecutableFile(atPath: candidate.path) ? candidate : nil
    }

    private var isInstallingTools = false

    func offerToolSetup() {
        guard ["yt-dlp", "ffmpeg", "ffprobe"].contains(where: { executable($0) == nil }) else { return }
        installTools()
    }

    private func installTools() {
        guard !isInstallingTools else { return }
        let alert = NSAlert()
        alert.messageText = "Install required tools?"
        alert.informativeText = "The app downloads Intel-compatible tools for YouTube downloads and QuickTime conversion. An internet connection is required."
        alert.addButton(withTitle: "Install Tools")
        alert.addButton(withTitle: "Later")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        isInstallingTools = true
        phase = "Setup"
        status = "Downloading tools…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try Self.installVerifiedTools() }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isInstallingTools = false
                switch result {
                case .success:
                    self.phase = "Ready"
                    self.status = "Tools are ready. Start your download or conversion."
                case .failure(let error):
                    self.phase = "Error"
                    self.status = "Tool setup failed. Try again."
                    self.log = error.localizedDescription
                }
            }
        }
    }

    private static func installVerifiedTools() throws {
        let fm = FileManager.default
        let target = toolsDirectory
        let parent = target.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        let binaries = staging.appendingPathComponent("Tools", isDirectory: true)
        try fm.createDirectory(at: binaries, withIntermediateDirectories: false)

        func run(_ command: String, _ arguments: [String], tool: String) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: command)
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw NSError(domain: "IntelToolSetup", code: Int(process.terminationStatus),
                              userInfo: [NSLocalizedDescriptionKey: "Could not prepare \(tool) (exit \(process.terminationStatus))."])
            }
        }

        let assets = [
            ("yt-dlp", "https://github.com/yt-dlp/yt-dlp/releases/download/2026.08.19/yt-dlp_macos", "0f192b7ec147ab6288885d6351d9ab67367640029b4377576ef46dd79cf7b202"),
            ("ffmpeg", "https://evermeet.cx/ffmpeg/ffmpeg-9.0.2.zip", "4acc0be580f9b2788029eb7bd4d645ff87968911b0a62aeeb3940d42d54558d5"),
            ("ffprobe", "https://evermeet.cx/ffmpeg/ffprobe-9.0.2.zip", "24a9c968cd4da72d99c7245e914b921815835eb6dff01d99868031aebaf1d439")
        ]
        for (name, url, expected) in assets {
            let archive = staging.appendingPathComponent(name + ".download")
            try run("/usr/bin/curl", ["-fLsS", "--connect-timeout", "20", "--max-time", "300", "-o", archive.path, url], tool: name)
            let data = try Data(contentsOf: archive, options: .mappedIfSafe)
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard digest == expected else {
                throw NSError(domain: "IntelToolSetup", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "The checksum for \(name) did not match."])
            }
            let output = binaries.appendingPathComponent(name)
            if name == "yt-dlp" {
                try fm.moveItem(at: archive, to: output)
            } else {
                try run("/usr/bin/ditto", ["-x", "-k", archive.path, binaries.path], tool: name)
            }
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: output.path)
            try run(output.path, [name == "yt-dlp" ? "--version" : "-version"], tool: name)
        }

        if fm.fileExists(atPath: target.path) {
            _ = try fm.replaceItemAt(target, withItemAt: binaries)
        } else {
            try fm.moveItem(at: binaries, to: target)
        }
    }

    private func processEnvironment() -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        let bundledTools: String? = Self.toolsDirectory.path
        let preferredPaths = [bundledTools, "/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", "/usr/bin", "/bin"]
            .compactMap { $0 }
        environment["PATH"] = (preferredPaths + [environment["PATH"] ?? ""]).joined(separator: ":")
        return environment
    }
}

struct ContentView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var model: DownloadModel

    private var accent: Color { Color(NSColor.controlAccentColor) }
    private var primaryText: Color { colorScheme == .dark ? Color.white : Color(red: 0.09, green: 0.18, blue: 0.29) }
    private var pageBackground: Color { colorScheme == .dark ? Color(red: 0.10, green: 0.11, blue: 0.14) : Color(red: 0.94, green: 0.96, blue: 0.98) }
    private var cardBackground: Color { colorScheme == .dark ? Color(red: 0.16, green: 0.17, blue: 0.20) : Color.white }
    private var fieldBackground: Color { colorScheme == .dark ? Color(red: 0.12, green: 0.13, blue: 0.16) : Color(red: 0.97, green: 0.98, blue: 0.99) }
    private var border: Color { colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.07) }

    var body: some View {
        ZStack {
            pageBackground.edgesIgnoringSafeArea(.all)
            VStack(spacing: 0) {
                header
                tabBar
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if model.selectedTab == 0 { downloadTab } else { converterTab }
                    }
                    .padding(.horizontal, 26)
                    .padding(.bottom, 12)
                }
                VStack(spacing: 11) {
                    statusCard
                    actionRow
                    details
                }
                .padding(.horizontal, 26)
                .padding(.bottom, 18)
            }
        }
        .frame(minWidth: 500, minHeight: 620)
    }

    private var header: some View {
        HStack(spacing: 16) {
            AppMark()
            VStack(alignment: .leading, spacing: 4) {
                Text("YouTube Downloader").font(.system(size: 25, weight: .bold, design: .rounded)).foregroundColor(primaryText)
                Text("Download and convert, ready for your Mac.").font(.system(size: 13)).foregroundColor(.secondary)
            }
            Spacer()
            Text("2.7.1 Intel Beta")
                .font(.system(size: 11, weight: .bold, design: .rounded)).foregroundColor(accent)
                .padding(.horizontal, 11).padding(.vertical, 7)
                .background(Capsule().fill(cardBackground))
                .overlay(Capsule().stroke(border))
        }
        .padding(.horizontal, 26).padding(.top, 22).padding(.bottom, 13)
    }

    private var tabBar: some View {
        HStack(spacing: 6) {
            tabButton("Download", symbol: "↓", value: 0)
            tabButton("QuickTime Converter", symbol: "▶", value: 1)
        }
        .padding(5)
        .background(RoundedRectangle(cornerRadius: 14).fill(cardBackground))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(border))
        .padding(.horizontal, 26).padding(.bottom, 13)
    }

    private func tabButton(_ title: String, symbol: String, value: Int) -> some View {
        Button(action: {
            model.selectedTab = value
            if !model.isDownloading && model.phase == "Ready" {
                if value == 0 { model.status = "Paste a YouTube link to get started." }
                else if let source = model.converterSource { model.status = "Ready to convert \(source.lastPathComponent)." }
                else { model.status = "Choose a video to convert for QuickTime." }
            }
        }) {
            HStack(spacing: 7) { Text(symbol); Text(title) }
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(model.selectedTab == value ? Color.white : primaryText.opacity(0.65))
                .frame(maxWidth: .infinity).frame(height: 35)
                .background(RoundedRectangle(cornerRadius: 10).fill(model.selectedTab == value ? accent : Color.clear))
                .contentShape(Rectangle())
        }.buttonStyle(PlainButtonStyle())
    }

    private var downloadTab: some View {
        VStack(spacing: 14) {
            card {
                VStack(alignment: .leading, spacing: 13) {
                    sectionLabel("YOUTUBE LINK")
                    TextField("Paste a YouTube URL here", text: $model.url)
                        .textFieldStyle(PlainTextFieldStyle()).font(.system(size: 15))
                        .padding(13)
                        .background(RoundedRectangle(cornerRadius: 10).fill(fieldBackground))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(border))
                    sectionLabel("SAVE AS")
                    HStack(spacing: 10) {
                        choiceButton("Video", subtitle: "QuickTime MP4", symbol: "▶", selected: model.format == 0) { model.format = 0 }
                        choiceButton("Audio", subtitle: "MP3 file", symbol: "♫", selected: model.format == 1) { model.format = 1 }
                    }
                    if model.format == 0 {
                        sectionLabel("DOWNLOAD QUALITY")
                        Picker("Download quality", selection: $model.downloadQuality) {
                            Text("Fast · Hardware").tag(0); Text("Balanced").tag(1); Text("High Quality").tag(2)
                        }.pickerStyle(SegmentedPickerStyle()).labelsHidden().disabled(model.isDownloading)
                        Text(downloadQualityDescription).font(.system(size: 11)).foregroundColor(.secondary)
                    } else {
                        sectionLabel("MP3 QUALITY")
                        Picker("MP3 quality", selection: $model.audioQuality) {
                            Text("128 kbps").tag(0); Text("192 kbps").tag(1); Text("320 kbps").tag(2)
                        }.pickerStyle(SegmentedPickerStyle()).labelsHidden().disabled(model.isDownloading)
                        Text(audioQualityDescription).font(.system(size: 11)).foregroundColor(.secondary)
                    }
                }
            }
            card {
                HStack(spacing: 12) {
                    Text("▣").font(.system(size: 20)).foregroundColor(accent).frame(width: 30)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Save location").font(.system(size: 13, weight: .semibold)).foregroundColor(primaryText)
                        Text(model.folder.path).font(.system(size: 11)).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    Button("Change") { model.chooseFolder() }.disabled(model.isDownloading)
                }
            }
        }
    }

    private var converterTab: some View {
        VStack(spacing: 14) {
            card {
                VStack(alignment: .leading, spacing: 10) {
                    sectionLabel("SOURCE VIDEO")
                    HStack(spacing: 12) {
                        Text("▤").font(.system(size: 21)).foregroundColor(accent).frame(width: 30)
                        Text(model.converterSource?.lastPathComponent ?? "No video selected")
                            .font(.system(size: 13)).foregroundColor(model.converterSource == nil ? .secondary : primaryText)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Choose Video") { model.chooseVideo() }.disabled(model.isDownloading)
                    }
                }
            }
            card {
                VStack(alignment: .leading, spacing: 9) {
                    sectionLabel("QUICKTIME OUTPUT")
                    presetButton("H.264 MP4", subtitle: "Best compatibility · moderate size", value: 0)
                    presetButton("HEVC MP4", subtitle: "Potentially smaller · newer Macs", value: 1)
                    presetButton("ProRes MOV", subtitle: "Editing quality · very large files", value: 2)
                    sectionLabel("QUALITY")
                    Picker("Quality", selection: $model.converterQuality) {
                        Text("Fast").tag(0); Text("Balanced").tag(1); Text("High Quality").tag(2)
                    }.pickerStyle(SegmentedPickerStyle()).labelsHidden().disabled(model.isDownloading)
                    Text(converterDescription).font(.system(size: 11)).foregroundColor(.secondary)
                }
            }
        }
    }

    private var statusCard: some View {
        card {
            VStack(alignment: .leading, spacing: 11) {
                HStack {
                    Text(model.phase.uppercased()).font(.system(size: 10, weight: .bold, design: .rounded)).tracking(1.2).foregroundColor(accent)
                    Spacer()
                    Text("\(Int(model.progress * 100))%").font(.system(size: 12, weight: .semibold, design: .monospaced)).foregroundColor(.secondary)
                }
                Text(model.status).font(.system(size: 16, weight: .semibold, design: .rounded)).foregroundColor(primaryText).lineLimit(2)
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(primaryText.opacity(0.10))
                        Capsule().fill(accent).frame(width: max(0, geometry.size.width * model.progress))
                    }
                }.frame(height: 8)
            }
        }
    }

    private var actionRow: some View {
        HStack(spacing: 10) {
            Button(action: {
                if model.isDownloading {
                    model.cancel()
                } else {
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    DispatchQueue.main.async {
                        if model.selectedTab == 0 { model.start() }
                        else { model.startConversion() }
                    }
                }
            }) {
                Text(model.isDownloading ? "Cancel" : model.selectedTab == 0 ? "Download" : "Convert Video")
                    .font(.system(size: 14, weight: .semibold)).foregroundColor(.white)
                    .frame(maxWidth: .infinity).frame(height: 40)
                    .background(RoundedRectangle(cornerRadius: 10).fill(model.isDownloading ? Color(red: 0.70, green: 0.32, blue: 0.35) : accent))
            }.buttonStyle(PlainButtonStyle())
            Button(model.latestOutput == nil ? "Open Folder" : "Show Result") { model.openFolder() }
                .font(.system(size: 13, weight: .semibold)).foregroundColor(primaryText)
                .frame(height: 40).padding(.horizontal, 16)
                .background(RoundedRectangle(cornerRadius: 10).fill(cardBackground))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(border))
                .buttonStyle(PlainButtonStyle())
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Details").font(.system(size: 12, weight: .semibold))
            ScrollView {
                Text(model.log.isEmpty ? "Download and conversion messages will appear here." : model.log)
                    .font(.system(size: 10, design: .monospaced)).frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 72)
        }.padding(.horizontal, 4)
    }

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content().padding(17).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 17).fill(cardBackground))
            .overlay(RoundedRectangle(cornerRadius: 17).stroke(border))
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.20 : 0.06), radius: 10, x: 0, y: 5)
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(title).font(.system(size: 11, weight: .bold)).tracking(0.7).foregroundColor(primaryText.opacity(0.62))
    }

    private func choiceButton(_ title: String, subtitle: String, symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Text(symbol).font(.system(size: 18)).frame(width: 24)
                VStack(alignment: .leading, spacing: 2) { Text(title).font(.system(size: 13, weight: .semibold)); Text(subtitle).font(.system(size: 11)) }
                Spacer(); if selected { Text("✓") }
            }
            .foregroundColor(selected ? accent : primaryText.opacity(0.70)).padding(12).frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 12).fill(selected ? accent.opacity(0.10) : fieldBackground))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(selected ? accent.opacity(0.45) : border))
        }.buttonStyle(PlainButtonStyle()).disabled(model.isDownloading)
    }

    private func presetButton(_ title: String, subtitle: String, value: Int) -> some View {
        choiceButton(title, subtitle: subtitle, symbol: value == 2 ? "▥" : "▶", selected: model.converterPreset == value) { model.converterPreset = value }
    }

    private var downloadQualityDescription: String {
        if model.downloadQuality == 0 { return "Uses Intel VideoToolbox when available. Fastest and usually quieter." }
        if model.downloadQuality == 1 { return "Uses the CPU for good quality and smaller files." }
        return "Uses the CPU to keep more detail. Slowest option."
    }
    private var audioQualityDescription: String {
        if model.audioQuality == 0 { return "Smaller files for speech. Source audio may limit quality." }
        if model.audioQuality == 1 { return "Balanced podcast audio and file size." }
        return "Largest MP3 files. Cannot improve low-quality source audio."
    }
    private var converterDescription: String {
        if model.converterPreset == 0 && model.converterQuality == 0 { return "Uses Intel VideoToolbox when available. Fastest and usually quieter." }
        if model.converterPreset == 0 { return model.converterQuality == 1 ? "Good quality with smaller files. Uses the CPU." : "Keeps more detail. Slower and uses more CPU." }
        if model.converterPreset == 1 { return model.converterQuality == 0 ? "HEVC can make smaller files." : "HEVC balances detail with a smaller output file." }
        return "ProRes is designed for editing and creates very large files."
    }
}

struct AppMark: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18).fill(LinearGradient(gradient: Gradient(colors: [Color(red: 0.25, green: 0.84, blue: 0.89), Color(red: 0.22, green: 0.46, blue: 0.91)]), startPoint: .topLeading, endPoint: .bottomTrailing))
            Text("▶").font(.system(size: 29)).foregroundColor(.white)
            Text("↓").font(.system(size: 13, weight: .heavy)).foregroundColor(Color(red: 0.11, green: 0.22, blue: 0.37))
                .frame(width: 24, height: 24).background(Circle().fill(Color.white)).offset(x: 22, y: 20)
        }.frame(width: 64, height: 64)
    }
}

@main
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?
    private let model = DownloadModel()

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenus()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 570, height: 780),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "YouTube Downloader 2.7.1 Intel Beta"
        window.minSize = NSSize(width: 500, height: 620)
        window.contentView = NSHostingView(rootView: ContentView(model: model))
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
        DispatchQueue.main.async { [weak self] in self?.model.offerToolSetup() }
    }

    private func installMenus() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About YouTube Downloader Intel", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "Quit YouTube Downloader Intel", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu

        NSApp.mainMenu = mainMenu
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
