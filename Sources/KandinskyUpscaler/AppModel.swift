import AppKit
import Foundation
import SwiftUI

/// One image in the list.
struct ImageItem: Identifiable {
    enum State: Equatable {
        case waiting
        case running
        case done(URL, TimeInterval)
        case failed(String)
    }

    let id = UUID()
    let url: URL
    let info: ImageInfo
    let thumbnail: NSImage?
    var state: State = .waiting

    var isPending: Bool {
        switch state {
        case .waiting, .failed: return true
        default: return false
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case notice(String)
        case cancelled
        case downloading(String, Double)
        case verifying(String, Double)
        case working(String, Double?)
        /// A run ended: how many images were upscaled and failed, how long it took, the last file saved.
        case finished(done: Int, failed: Int, took: TimeInterval, last: URL?)
        case failed(String)
    }

    @Published private(set) var items: [ImageItem] = []
    @Published private(set) var runningItemID: UUID?
    /// ×4 is what Kandinsky ImageSR is mostly used for; every launch starts there.
    @Published var scale: Scale = .x4
    @Published var creativity: Int = Creativity.standard
    @Published var format: OutputFormat = .png
    /// Every launch starts at full size; the choice is not remembered.
    @Published var resizeMode: ResizeMode = .full
    @Published var customLongSide: Int = 2560
    @Published private(set) var modelsFolder: URL?
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var missingModels: [ModelFile] = []
    /// Model files of versions 1.x in the models folder (see KandinskyModels.legacy).
    @Published private(set) var legacyFiles: [URL] = []
    /// Shows the alert that offers to delete the old model and download the int8 one.
    @Published var showSwitchAlert = false
    /// Whether files are being dragged over the images card. Kept here rather than in a SwiftUI
    /// @State, which newer SDKs implement as a macro whose plugin only full Xcode ships.
    @Published var dropTargeted = false
    /// When the running image started (after any model downloads), for the elapsed time.
    @Published private(set) var itemStartedAt: Date?
    let engineReady = EngineLocation.bundled.isReady

    private let defaults = UserDefaults.standard
    private let engine = ComfyEngine(location: .bundled)
    private var jobTask: Task<Void, Never>?
    /// The running job. Updates from any other (finished) job are ignored, so a late update can
    /// never overwrite the final state.
    private var jobID: UUID?
    private var idleStopTask: Task<Void, Never>?

    /// The engine stays loaded this long after a job, so the next one starts quickly.
    private static let engineIdleSeconds: UInt64 = 300

    private enum Keys {
        static let modelsFolder = "modelsFolder"
    }

    init() {
        modelsFolder = defaults.string(forKey: Keys.modelsFolder).map { URL(fileURLWithPath: $0, isDirectory: true) }

        // Clear what an earlier run may have left after a crash or a force quit.
        ComfyEngine.killOrphans(location: .bundled)
        AppPaths.cleanWorkFolders()
        refreshMissingModels()
        // A folder set up by version 1.x still holds the old model: offer the switch right away.
        showSwitchAlert = needsSwitch

        // Runs on the main thread before the app exits, so the engine is not left running.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                               object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.shutDown() }
        }
    }

    // MARK: - Derived state

    var isBusy: Bool {
        switch phase {
        case .downloading, .verifying, .working: return true
        default: return false
        }
    }

    var pendingCount: Int { items.filter(\.isPending).count }
    var doneCount: Int { items.filter { if case .done = $0.state { return true } else { return false } }.count }

    /// The models folder holds the old model, which version 2.0 replaces with the int8 one.
    var needsSwitch: Bool { !legacyFiles.isEmpty }

    /// The old files' total size, for the alert.
    var legacySizeGB: Double {
        legacyFiles.reduce(0.0) { total, url in
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int64 ?? 0
            return total + Double(size) / 1_000_000_000
        }
    }

    var canUpscale: Bool {
        !items.isEmpty && modelsFolder != nil && engineReady && !isBusy && customLongSideIsValid
    }

    /// How many images the Upscale button will run: the pending ones, or, when every image is
    /// done, all of them again from their originals (with the settings as they are now).
    var upscaleCount: Int { pendingCount > 0 ? pendingCount : items.count }

    var customLongSideIsValid: Bool {
        resizeMode != .custom || ResizeMode.customRange.contains(customLongSide)
    }

    /// The long side the results are scaled down to, or nil for full size.
    var targetLongSide: Int? {
        switch resizeMode {
        case .full: return nil
        case .preset: return ResizeMode.presetLongSide
        case .custom: return customLongSide
        }
    }

    /// Progress (0…1) of the image being upscaled now, once known.
    var currentFraction: Double? {
        if case .working(_, let fraction) = phase { return fraction }
        return nil
    }

    // MARK: - Images

    func chooseImages() {
        let panel = NSOpenPanel()
        panel.title = "Choose images to upscale"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = ImageInfo.contentTypes
        if panel.runModal() == .OK {
            addImages(panel.urls)
        }
    }

    /// Adds every readable image that is not in the list yet. Images can be added while a run goes on.
    func addImages(_ urls: [URL]) {
        let known = Set(items.filter(\.isPending).map(\.url.standardizedFileURL))
        let fresh = urls.filter { !known.contains($0.standardizedFileURL) }
        guard !fresh.isEmpty else { return }
        Task {
            var problems: [String] = []
            for url in fresh {
                let result = await Task.detached(priority: .userInitiated) { () -> Result<(ImageInfo, NSImage?), Error> in
                    Result { try ImageInfo.load(url) }
                }.value
                switch result {
                case .success(let (info, thumbnail)):
                    items.append(ImageItem(url: url, info: info, thumbnail: thumbnail))
                case .failure(let error):
                    problems.append(error.localizedDescription)
                }
            }
            if !problems.isEmpty {
                if isBusy {
                    NSSound.beep()
                } else {
                    phase = .notice(problems.count == 1 ? problems[0]
                                    : "\(problems.count) files were skipped: they are not images this app can read.")
                }
            } else if !isBusy {
                phase = .idle
            }
        }
    }

    /// The running image can't be removed; Cancel stops it instead.
    func remove(_ id: UUID) {
        guard id != runningItemID else { return }
        items.removeAll { $0.id == id }
    }

    /// Removes the finished images, or all of them when nothing runs and nothing has finished.
    func clearList() {
        if doneCount > 0 {
            items.removeAll { if case .done = $0.state { return true } else { return false } }
        } else if !isBusy {
            items.removeAll()
        }
        if !isBusy { phase = .idle }
    }

    func chooseModelsFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose where the Kandinsky ImageSR models are stored"
        panel.message = "Pick a ComfyUI models folder (the one holding diffusion_models and vae), or an empty folder for the downloads."
        panel.prompt = "Use Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let picked = panel.url else { return }

        let (folder, note) = normalizedModelsFolder(picked)
        modelsFolder = folder
        defaults.set(folder.path, forKey: Keys.modelsFolder)
        refreshMissingModels()
        phase = note.map { .notice($0) } ?? .idle
        showSwitchAlert = needsSwitch
    }

    /// The files go in `diffusion_models/` and `vae/` under the chosen folder. Common mistakes are
    /// corrected here, so they don't trigger a 10 GB download.
    private func normalizedModelsFolder(_ url: URL) -> (URL, String?) {
        let fm = FileManager.default
        func hasLayout(_ folder: URL) -> Bool {
            KandinskyModels.subfolders.contains { fm.fileExists(atPath: folder.appendingPathComponent($0).path) }
        }
        let name = url.lastPathComponent
        // diffusion_models/kandinsky-sr picked: the models folder is two levels up.
        if name == "kandinsky-sr" && url.deletingLastPathComponent().lastPathComponent == "diffusion_models" {
            let models = url.deletingLastPathComponent().deletingLastPathComponent()
            return (models, "Using “\(models.lastPathComponent)”, the folder that holds diffusion_models.")
        }
        if KandinskyModels.subfolders.contains(name) {
            let parent = url.deletingLastPathComponent()
            return (parent, "Using “\(parent.lastPathComponent)”, the folder that holds \(name).")
        }
        let nested = url.appendingPathComponent("models", isDirectory: true)
        if !hasLayout(url) && hasLayout(nested) {
            return (nested, "Using the models folder inside “\(name)”.")
        }
        if KandinskyModels.all.contains(where: { fm.fileExists(atPath: url.appendingPathComponent($0.name).path) }) {
            return (url, "Model files sit directly in this folder. They belong in its diffusion_models/kandinsky-sr "
                         + "and vae subfolders; move them there to avoid downloading them again.")
        }
        return (url, nil)
    }

    func refreshMissingModels() {
        guard let folder = modelsFolder else {
            missingModels = KandinskyModels.all
            legacyFiles = []
            return
        }
        missingModels = KandinskyModels.all.filter { !$0.isPresent(in: folder) }
        legacyFiles = KandinskyModels.legacyFiles(in: folder)
    }

    func revealModelsFolder() {
        guard let folder = modelsFolder else { return }
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }

    // MARK: - Actions

    func downloadModels() {
        guard !isBusy, let folder = modelsFolder else { return }
        if needsSwitch {
            showSwitchAlert = true
            return
        }
        let id = beginJob()
        jobTask = Task { [self] in
            do {
                try await ensureModels(in: folder, job: id)
                endJob(id, .idle)
            } catch is CancellationError {
                endJob(id, .cancelled)
            } catch {
                endJob(id, .failed(error.localizedDescription))
            }
        }
    }

    /// Upscales the waiting (and previously failed) images from the top, with the settings as they
    /// are now. A failed image is marked and the run goes on. Images added during the run are
    /// upscaled too: each next image is the first pending one this run hasn't tried yet.
    /// When every image is already done, they are all queued again, so the same originals can be
    /// upscaled with other settings; each result gets a new file name, nothing is overwritten.
    func startUpscale() {
        guard canUpscale, let folder = modelsFolder else { return }
        // The old model has to go first; the alert's button deletes it and downloads the new one.
        if needsSwitch {
            showSwitchAlert = true
            return
        }
        if pendingCount == 0 {
            for index in items.indices { items[index].state = .waiting }
        }
        let settings = UpscaleSettings(scale: scale, creativity: creativity, format: format, longSide: targetLongSide)
        let id = beginJob()

        jobTask = Task { [self] in
            let started = Date()
            var tried = Set<UUID>()
            var done = 0, failed = 0
            var last: URL?
            do {
                try await ensureModels(in: folder, job: id)
                while let item = items.first(where: { $0.isPending && !tried.contains($0.id) }) {
                    try Task.checkCancellation()
                    let remaining = items.filter { $0.isPending && !tried.contains($0.id) }.count
                    let total = tried.count + remaining
                    let prefix = total > 1 ? "\(tried.count + 1) of \(total) · " : ""
                    tried.insert(item.id)
                    setState(item.id, .running)
                    runningItemID = item.id
                    let itemStart = Date()
                    itemStartedAt = itemStart
                    update(id, .working(prefix + "Starting…", nil))
                    do {
                        let output = try await Upscaler.run(input: item.url, info: item.info, settings: settings,
                                                            modelsFolder: folder, engine: engine) { [weak self] text, fraction in
                            Task { @MainActor in self?.update(id, .working(prefix + text, fraction)) }
                        }
                        setState(item.id, .done(output, Date().timeIntervalSince(itemStart)))
                        done += 1
                        last = output
                    } catch {
                        if error is CancellationError || Task.isCancelled {
                            setState(item.id, .waiting)
                            throw CancellationError()
                        }
                        setState(item.id, .failed(error.localizedDescription))
                        failed += 1
                    }
                    runningItemID = nil
                }
                endJob(id, .finished(done: done, failed: failed, took: Date().timeIntervalSince(started), last: last))
            } catch is CancellationError {
                endJob(id, .cancelled)
            } catch {
                endJob(id, .failed(error.localizedDescription))
            }
        }
    }

    /// Deletes the old model (and its partial download) from the models folder, then downloads the
    /// int8 model. The FLUX.1 VAE is the same file in both versions and is kept.
    func switchToInt8Models() {
        guard !isBusy, modelsFolder != nil else { return }
        let fm = FileManager.default
        for url in legacyFiles {
            do {
                try fm.removeItem(at: url)
            } catch {
                refreshMissingModels()
                phase = .failed("The old model could not be deleted: \(error.localizedDescription) "
                                + "Delete \(url.lastPathComponent) from the models folder yourself, then try again.")
                return
            }
        }
        refreshMissingModels()
        downloadModels()
    }

    func cancel() {
        jobTask?.cancel()
    }

    /// Cancels a running job and stops the engine when the app quits.
    func shutDown() {
        jobTask?.cancel()
        idleStopTask?.cancel()
        engine.stop()
    }

    // MARK: - Jobs

    private func setState(_ id: UUID, _ state: ImageItem.State) {
        if let index = items.firstIndex(where: { $0.id == id }) {
            items[index].state = state
        }
    }

    private func beginJob() -> UUID {
        idleStopTask?.cancel()
        let id = UUID()
        jobID = id
        return id
    }

    private func update(_ id: UUID, _ newPhase: Phase) {
        guard jobID == id else { return }
        phase = newPhase
    }

    private func endJob(_ id: UUID, _ finalPhase: Phase) {
        guard jobID == id else { return }
        jobID = nil
        itemStartedAt = nil
        if let running = runningItemID {
            setState(running, .waiting)
        }
        runningItemID = nil
        phase = finalPhase
        refreshMissingModels()
        scheduleIdleStop()
    }

    /// Stops the engine after a few idle minutes, to give its memory back.
    private func scheduleIdleStop() {
        idleStopTask?.cancel()
        guard engine.isRunning else { return }
        let engine = self.engine
        idleStopTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.engineIdleSeconds * 1_000_000_000)
            guard !Task.isCancelled, self?.jobID == nil else { return }
            await Task.detached { engine.stop() }.value
        }
    }

    private func ensureModels(in folder: URL, job id: UUID) async throws {
        for file in KandinskyModels.all where !file.isPresent(in: folder) {
            let name = file.name
            update(id, .downloading(name, 0))
            try await ModelDownloader.download(file, into: folder) { [weak self] event in
                Task { @MainActor in
                    switch event {
                    case .progress(let fraction):
                        self?.update(id, .downloading(name, fraction))
                    case .verifying(let fraction):
                        self?.update(id, .verifying(name, fraction))
                    }
                }
            }
        }
    }
}
