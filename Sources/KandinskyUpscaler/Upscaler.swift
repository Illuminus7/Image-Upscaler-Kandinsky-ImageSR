import Foundation

/// The settings one image is upscaled with.
struct UpscaleSettings: Sendable, Equatable {
    var scale: Scale
    var creativity: Int
    var format: OutputFormat
    /// Scale the result down to this long side in pixels before saving; nil keeps the full size.
    var longSide: Int?
}

/// Runs one upscale end to end and returns the saved file's URL.
///
/// The engine reads the original where it is and writes "<name> upscaled 4x.png" (2x, .jpg) next
/// to it, or "<name> upscaled 4x 2048px.png" when it was scaled down to a long side. Nothing is
/// copied or written anywhere else.
enum Upscaler {
    static func run(input: URL,
                    info: ImageInfo,
                    settings: UpscaleSettings,
                    modelsFolder: URL,
                    engine: ComfyEngine,
                    report: @escaping @Sendable (String, Double?) -> Void) async throws -> URL {
        try checkFits(info: info, settings: settings)

        // JPEG has no transparency, so an image with an alpha channel is always saved as PNG.
        let format: OutputFormat = info.hasAlpha ? .png : settings.format
        let folder = input.deletingLastPathComponent()
        let base = input.deletingPathExtension().lastPathComponent
        let full = finalSize(width: info.width, height: info.height, scale: settings.scale, longSide: nil)
        let final = finalSize(width: info.width, height: info.height, scale: settings.scale, longSide: settings.longSide)
        let sizeTag = final != full ? " \(max(final.width, final.height))px" : ""
        let destination = uniqueDestination(in: folder, baseName: "\(base) upscaled \(settings.scale.rawValue)x\(sizeTag)",
                                            ext: format.fileExtension)

        report("Starting engine…", nil)
        try await engine.start(modelsFolder: modelsFolder)
        let clientID = UUID().uuidString
        let graph = KandinskyWorkflow.graph(source: input, destination: destination, scale: settings.scale,
                                            creativity: settings.creativity, format: format,
                                            longSide: settings.longSide ?? 0)

        let client = ComfyClient(baseURL: engine.baseURL)
        let monitor = ProgressMonitor(baseURL: engine.baseURL, clientID: clientID)
        defer { monitor.close() }
        let promptID = try await client.queue(graph, clientID: clientID)

        // The time estimate counts from the first tile, so it leaves out loading the models.
        var firstTileAt: Date?
        var firstTileFraction = 0.0
        do {
            try await waitForCompletion(client: client, engine: engine, promptID: promptID,
                                        info: info, settings: settings) {
                guard let tiles = monitor.fraction(promptID: promptID, node: KandinskyWorkflow.upscaleNode) else {
                    report("Loading Kandinsky ImageSR…", nil)
                    return
                }
                if tiles >= 1 {
                    report("Saving…", 0.97)
                    return
                }
                if firstTileAt == nil {
                    firstTileAt = Date()
                    firstTileFraction = tiles
                }
                // The last 3% is writing the file.
                report(progressText(settings.scale, tiles: tiles, from: firstTileFraction, since: firstTileAt!),
                       tiles * 0.97)
            }
        } catch {
            // The save node removes a half-written file itself, so nothing is left to clean up here.
            if error is CancellationError || Task.isCancelled {
                await client.interrupt()
                throw CancellationError()
            }
            throw error
        }

        guard FileManager.default.fileExists(atPath: destination.path) else {
            throw AppError("The engine finished, but the upscaled image was not saved.")
        }
        report("Done", 1)
        return destination
    }

    // MARK: - Limits

    /// The output must fit in memory: the engine with the int8 model (about 10 GB) plus about 40 bytes
    /// per output pixel while the image is assembled and saved. Measured on an M5 Max: 768×768 at ×4
    /// (9.4 MP) peaked at 10 GB, 2048×2048 at ×4 (67 MP) at 12 GB.
    private static func checkFits(info: ImageInfo, settings: UpscaleSettings) throws {
        let factor = settings.scale.rawValue
        let outW = info.width * factor, outH = info.height * factor
        // The JPEG limit applies to the saved size; memory to the full upscale, which is always made first.
        let saved = finalSize(width: info.width, height: info.height, scale: settings.scale, longSide: settings.longSide)
        if settings.format == .jpeg && !info.hasAlpha && max(saved.width, saved.height) > 65_500 {
            throw AppError("A \(saved.width)×\(saved.height) result is too large for JPEG (65,500 pixels per side at most). "
                           + "Choose PNG, or a smaller final size.")
        }
        let needed = 10_000_000_000.0 + 40.0 * Double(outW) * Double(outH)
        let available = Double(ProcessInfo.processInfo.physicalMemory) * 0.9
        if needed > available {
            let lower = factor == 4 ? " Try ×2, or a smaller image." : " Try a smaller image."
            throw AppError(String(format: "A %d×%d result (%.0f megapixels) needs about %.0f GB of memory; this Mac has %.0f GB.",
                                  outW, outH, Double(outW * outH) / 1e6, needed / 1e9,
                                  Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824) + lower)
        }
    }

    // MARK: - Progress

    /// "Upscaling ×4 — about 2 min left". The estimate appears once a fifth of the work is done.
    private static func progressText(_ scale: Scale, tiles: Double, from start: Double, since date: Date) -> String {
        let text = "Upscaling \(scale.label)"
        let done = tiles - start
        guard tiles >= 0.2, done > 0 else { return text + "…" }
        let elapsed = Date().timeIntervalSince(date)
        return text + " — " + formatRemaining(elapsed * (1 - tiles) / done)
    }

    private static func formatRemaining(_ seconds: Double) -> String {
        if seconds < 50 { return "less than a minute left" }
        let minutes = Int((seconds / 60).rounded(.up))
        if minutes < 90 { return "about \(minutes) min left" }
        return String(format: "about %.1f h left", seconds / 3600)
    }

    /// Polls the history until the prompt finishes.
    private static func waitForCompletion(client: ComfyClient, engine: ComfyEngine, promptID: String,
                                          info: ImageInfo, settings: UpscaleSettings,
                                          tick: () -> Void) async throws {
        while true {
            try Task.checkCancellation()
            tick()
            // An engine that died mid-run was almost always stopped by macOS for using too much memory.
            guard engine.isRunning else { throw outOfMemory(info: info, settings: settings, engine: engine) }
            let entry: [String: Any]?
            do {
                entry = try await client.history(for: promptID)
            } catch {
                if !engine.isRunning { throw outOfMemory(info: info, settings: settings, engine: engine) }
                throw error
            }
            if let entry, let status = entry["status"] as? [String: Any] {
                if (status["status_str"] as? String) == "error" {
                    throw explain(describeError(entry), info: info, settings: settings)
                }
                if (status["completed"] as? Bool) == true {
                    return
                }
            }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    // MARK: - Errors

    private static func advice(_ settings: UpscaleSettings) -> String {
        settings.scale == .x4 ? "Close other apps, or try ×2 or a smaller image." : "Close other apps, or try a smaller image."
    }

    private static func outOfMemory(info: ImageInfo, settings: UpscaleSettings, engine: ComfyEngine) -> AppError {
        engine.stoppedError("The engine stopped during the upscale, most likely because a \(info.width)×\(info.height) "
                            + "image at \(settings.scale.label) needs more memory than this Mac has free. "
                            + advice(settings))
    }

    private static func explain(_ detail: String, info: ImageInfo, settings: UpscaleSettings) -> AppError {
        if detail.localizedCaseInsensitiveContains("out of memory") {
            return AppError("This Mac ran out of memory upscaling a \(info.width)×\(info.height) image at "
                            + "\(settings.scale.label). " + advice(settings))
        }
        return AppError(detail.isEmpty ? "The upscale failed inside the engine." : "The upscale failed: \(detail)")
    }

    private static func describeError(_ entry: [String: Any]) -> String {
        let status = entry["status"] as? [String: Any] ?? [:]
        let messages = status["messages"] as? [[Any]] ?? []
        for message in messages {
            if message.count > 1, let payload = message[1] as? [String: Any],
               let text = payload["exception_message"] as? String {
                let node = (payload["node_type"] as? String).map { "(\($0)) " } ?? ""
                return node + text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return ""
    }

    /// "<base>.<ext>" if free, otherwise "<base> 2.<ext>", "<base> 3.<ext>", and so on.
    private static func uniqueDestination(in folder: URL, baseName: String, ext: String) -> URL {
        let fm = FileManager.default
        var candidate = folder.appendingPathComponent("\(baseName).\(ext)")
        var counter = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(baseName) \(counter).\(ext)")
            counter += 1
        }
        return candidate
    }
}
