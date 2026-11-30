import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Colours taken from Kandinsky's palette: a midnight ground with signal yellow, vermilion and cobalt.
enum Palette {
    static let yellow = Color(red: 0.98, green: 0.78, blue: 0.27)
    static let vermilion = Color(red: 0.88, green: 0.30, blue: 0.20)
    static let cobalt = Color(red: 0.30, green: 0.50, blue: 0.95)
    static let background = LinearGradient(colors: [Color(red: 0.09, green: 0.08, blue: 0.20),
                                                    Color(red: 0.05, green: 0.045, blue: 0.12),
                                                    Color(red: 0.025, green: 0.022, blue: 0.06)],
                                           startPoint: .top, endPoint: .bottom)
}

struct ContentView: View {
    @ObservedObject var model: AppModel
    @State private var dropTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            imagesCard
            settingsCard
            modelsCard
            actionArea
        }
        .padding(24)
        .frame(width: 600)
        .fixedSize()
        .background(Palette.background.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .foregroundStyle(.white)
        .background(FixedWindow())
        .alert("Switch to the int8 model", isPresented: $model.showSwitchAlert) {
            Button("Delete and Download") { model.switchToInt8Models() }
            Button("Not Now", role: .cancel) {}
        } message: {
            Text(switchMessage)
        }
    }

    /// The alert shown when the models folder still holds the model of versions 1.x.
    private var switchMessage: String {
        String(format: "Kandinsky Upscaler 2.0 uses the int8 version of Kandinsky ImageSR 2.0. The old model in "
               + "your models folder (%.1f GB) can't be used any more.\n\nIt will be deleted, and the int8 model "
               + "(%.1f GB) downloaded in its place. The FLUX.1 VAE stays. If another app, such as ComfyUI, "
               + "uses the old model from this folder, it will no longer find it.",
               model.legacySizeGB, KandinskyModels.transformer.approxSizeGB)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 14) {
            KandinskyMark()
                .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 1) {
                Text("Kandinsky Upscaler")
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                Text("Kandinsky ImageSR 2.0 · one-step diffusion super-resolution")
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.5))
            }
        }
    }

    // MARK: - Images

    private var imagesCard: some View {
        Card(title: "Images", accessory: {
            if !model.items.isEmpty {
                HStack(spacing: 8) {
                    Text(countText)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.5))
                    Button("Add…") { model.chooseImages() }
                    Button(model.doneCount > 0 ? "Clear Finished" : "Clear") { model.clearList() }
                        .disabled(model.doneCount == 0 && model.isBusy)
                }
                .controlSize(.small)
            }
        }) {
            if model.items.isEmpty {
                dropZone
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(model.items) { item in
                            ImageRow(item: item,
                                     scale: model.scale,
                                     longSide: model.targetLongSide,
                                     running: item.id == model.runningItemID,
                                     fraction: item.id == model.runningItemID ? model.currentFraction : nil,
                                     remove: { model.remove(item.id) })
                        }
                    }
                }
                .frame(height: min(CGFloat(model.items.count) * 62, 252))
                .scrollIndicators(.automatic)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(dropTargeted ? Palette.yellow : .clear, lineWidth: 2)
        )
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: $dropTargeted, perform: handleDrop)
    }

    private var dropZone: some View {
        VStack(spacing: 8) {
            Image(systemName: "photo.badge.plus")
                .font(.system(size: 28))
                .foregroundStyle(dropTargeted ? Palette.yellow : .white.opacity(0.5))
            Text("Drop images here")
                .font(.headline)
            Text("PNG, JPEG, HEIC, TIFF, WebP or BMP")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.45))
            Button("Choose Images…") { model.chooseImages() }
                .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.2, dash: [5, 4]))
                .foregroundStyle(.white.opacity(dropTargeted ? 0.0 : 0.15))
        )
    }

    private var countText: String {
        let n = model.items.count
        return n == 1 ? "1 image" : "\(n) images"
    }

    // MARK: - Settings

    private var settingsCard: some View {
        Card(title: "Settings") {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 14) {
                GridRow {
                    label("Factor")
                    Picker("Factor", selection: $model.scale) {
                        ForEach(Scale.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 160)
                }
                GridRow(alignment: .top) {
                    label("Final size").padding(.top, 3)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 10) {
                            Picker("Final size", selection: $model.resizeMode) {
                                ForEach(ResizeMode.allCases) { Text($0.label).tag($0) }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 240)
                            if model.resizeMode == .custom {
                                TextField("Long side", value: $model.customLongSide,
                                          format: .number.grouping(.never))
                                    .textFieldStyle(.roundedBorder)
                                    .multilineTextAlignment(.trailing)
                                    .frame(width: 70)
                                Text("px")
                                    .font(.callout)
                                    .foregroundStyle(.white.opacity(0.6))
                            }
                        }
                        Text(finalSizeCaption)
                            .font(.caption)
                            .foregroundStyle(model.customLongSideIsValid ? .white.opacity(0.45) : .orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                GridRow(alignment: .top) {
                    label("Creativity").padding(.top, 2)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 10) {
                            Slider(value: creativityBinding,
                                   in: Double(Creativity.range.lowerBound)...Double(Creativity.range.upperBound),
                                   step: 1)
                                .tint(Palette.yellow)
                            Text("\(model.creativity)")
                                .font(.callout.monospacedDigit().weight(.semibold))
                                .foregroundStyle(Palette.yellow)
                                .frame(width: 16, alignment: .trailing)
                        }
                        HStack {
                            Text("Faithful")
                            Spacer()
                            Text(model.creativity == Creativity.standard ? "Model default" : " ")
                            Spacer()
                            Text("Inventive")
                        }
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.45))
                        .padding(.trailing, 26)
                    }
                }
                GridRow(alignment: .top) {
                    label("Save as").padding(.top, 3)
                    VStack(alignment: .leading, spacing: 4) {
                        Picker("Save as", selection: $model.format) {
                            ForEach(OutputFormat.allCases) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 160)
                        Text("Saved next to the original as “name upscaled \(model.scale.rawValue)x\(model.targetLongSide.map { " \($0)px" } ?? "")”. "
                             + "Images with transparency are always saved as PNG.")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.45))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .disabled(model.isBusy)
        }
    }

    private var finalSizeCaption: String {
        switch model.resizeMode {
        case .full:
            return "Saved at the full upscaled size."
        case .preset, .custom:
            guard model.customLongSideIsValid else {
                return "Enter a long side from \(ResizeMode.customRange.lowerBound) to "
                    + "\(ResizeMode.customRange.upperBound) pixels."
            }
            return "After upscaling, scaled down so the long side is \(model.targetLongSide ?? 0) px. "
                + "Results already that small are not enlarged."
        }
    }

    private var creativityBinding: Binding<Double> {
        Binding(get: { Double(model.creativity) },
                set: { model.creativity = Int($0.rounded()) })
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.white.opacity(0.75))
            .frame(width: 78, alignment: .leading)
    }

    // MARK: - Models

    private var modelsCard: some View {
        Card(title: "Model files") {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(modelsFolderText ?? "No folder chosen")
                        .font(.callout)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .foregroundStyle(model.modelsFolder == nil ? .white.opacity(0.5) : .white)
                        .help(modelsFolderText ?? "")
                    Text(modelStatus)
                        .font(.caption)
                        .foregroundStyle(model.missingModels.isEmpty && model.modelsFolder != nil
                                         ? Palette.yellow : .white.opacity(0.6))
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 6) {
                    if model.needsSwitch {
                        Button("Switch to int8") { model.showSwitchAlert = true }
                            .buttonStyle(AccentTextButtonStyle(color: Palette.yellow))
                            .disabled(model.isBusy)
                    } else if model.modelsFolder != nil && !model.missingModels.isEmpty {
                        Button("Download Models") { model.downloadModels() }
                            .buttonStyle(AccentTextButtonStyle(color: Palette.yellow))
                            .disabled(model.isBusy)
                    }
                    HStack(spacing: 6) {
                        if model.modelsFolder != nil {
                            Button { model.revealModelsFolder() } label: { Image(systemName: "folder") }
                                .help("Show the models folder in Finder")
                        }
                        Button("Choose Folder…") { model.chooseModelsFolder() }
                            .disabled(model.isBusy)
                    }
                }
                .controlSize(.small)
            }
            .frame(height: 46)
        }
    }

    /// The models folder as shown: the home folder written as ~ ("~/AI-Models/KandinskyImageSR").
    /// Only the display changes; the full path is what is stored and used.
    private var modelsFolderText: String? {
        model.modelsFolder.map { ($0.path as NSString).abbreviatingWithTildeInPath }
    }

    private var modelStatus: String {
        guard model.modelsFolder != nil else {
            return String(format: "Choose a folder. The model files (about %.1f GB) download there.",
                          KandinskyModels.all.reduce(0) { $0 + $1.approxSizeGB })
        }
        if model.needsSwitch {
            return "The old model is here. Version 2.0 needs the int8 model in its place."
        }
        if model.missingModels.isEmpty {
            return "Kandinsky ImageSR 2.0 (int8) and the FLUX.1 VAE are present."
        }
        let size = model.missingModels.reduce(0) { $0 + $1.approxSizeGB }
        return String(format: "%d file%@ to download, about %.1f GB.", model.missingModels.count,
                      model.missingModels.count == 1 ? "" : "s", size)
    }

    // MARK: - Action

    private var actionArea: some View {
        VStack(alignment: .leading, spacing: 12) {
            statusView
                .frame(minHeight: 36, alignment: .leading)
            if model.isBusy {
                Button(role: .cancel) { model.cancel() } label: {
                    Text("Cancel").frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                .keyboardShortcut(.cancelAction)
            } else {
                Button { model.startUpscale() } label: {
                    Label(upscaleTitle, systemImage: "wand.and.stars")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Palette.vermilion)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canUpscale)
            }
        }
    }

    private var upscaleTitle: String {
        let n = model.upscaleCount
        let what = n <= 1 ? "Upscale" : "Upscale \(n) Images"
        return "\(what) \(model.scale.label)"
    }

    @ViewBuilder
    private var statusView: some View {
        switch model.phase {
        case .idle:
            if !model.engineReady {
                hint("The engine is missing from this app. Rebuild it with scripts/build_app.sh.")
            } else if model.items.isEmpty {
                hint("Add the images you want to upscale.")
            } else if model.modelsFolder == nil {
                hint("Choose a folder for the model files.")
            } else if model.needsSwitch {
                hint("Switch to the int8 model to upscale: the old model has to be replaced first.")
            } else if model.pendingCount == 0 {
                hint("Every image in the list is done. Upscale again to make another version with the current settings.")
            } else {
                hint(model.missingModels.isEmpty ? "Ready." : "The model files will be downloaded first.")
            }
        case .downloading(let name, let fraction):
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Downloading \(name)…").font(.callout)
                    Spacer()
                    Text("\(Int((fraction * 100).rounded(.down)))%").font(.callout.monospacedDigit())
                }
                ProgressView(value: fraction).tint(Palette.yellow)
            }
        case .verifying(let name, let fraction):
            VStack(alignment: .leading, spacing: 6) {
                Text("Checking \(name)…").font(.callout)
                ProgressView(value: fraction).tint(Palette.cobalt)
            }
        case .working(let text, let fraction):
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    if fraction == nil { ProgressView().controlSize(.small) }
                    Text(text).font(.callout).lineLimit(1)
                    Spacer()
                    if let fraction {
                        Text("\(Int((fraction * 100).rounded(.down)))%")
                            .font(.callout.monospacedDigit().weight(.semibold))
                    }
                }
                ProgressView(value: fraction ?? 0).tint(Palette.yellow)
                if let start = model.itemStartedAt {
                    TimelineView(.periodic(from: start, by: 1)) { context in
                        Text("Elapsed \(clockText(context.date.timeIntervalSince(start)))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.55))
                    }
                }
            }
        case .notice(let text):
            Text(text)
                .font(.callout)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        case .finished(let done, let failed, let took, let last):
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Label(done == 1 ? "1 image upscaled" : "\(done) images upscaled",
                          systemImage: failed == 0 ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(failed == 0 ? .green : .orange)
                    Text(failed == 0 ? "Took \(clockText(took))"
                                     : "Took \(clockText(took)) · \(failed) failed; see the list")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.55))
                }
                Spacer()
                if let last {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([last]) }
                }
            }
        case .cancelled:
            hint(model.missingModels.isEmpty ? "Cancelled."
                 : "Cancelled. The partial download is kept and resumes next time.")
        case .failed(let message):
            VStack(alignment: .leading, spacing: 4) {
                Label("Something went wrong", systemImage: "xmark.octagon.fill")
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(6)
                    .textSelection(.enabled)
            }
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.white.opacity(0.6))
    }

    // MARK: - Drop

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }
        for provider in fileProviders {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                Task { @MainActor in model.addImages(Self.imageFiles(at: url)) }
            }
        }
        return true
    }

    /// The image itself, or the images directly inside a dropped folder.
    nonisolated private static func imageFiles(at url: URL) -> [URL] {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return [] }
        guard isDirectory.boolValue else { return [url] }
        let entries = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil,
                                                                    options: [.skipsHiddenFiles])) ?? []
        return entries
            .filter { ImageInfo.extensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}

// MARK: - Image row

private struct ImageRow: View {
    let item: ImageItem
    let scale: Scale
    let longSide: Int?
    let running: Bool
    let fraction: Double?
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            thumbnail
            VStack(alignment: .leading, spacing: 3) {
                Text(item.url.lastPathComponent)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(item.url.path)
                detail
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.horizontal, 8)
        .frame(height: 56)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(running ? Palette.yellow.opacity(0.12) : Color.white.opacity(0.045))
        )
        .contextMenu {
            Button("Show Original in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
            if case .done(let output, _) = item.state {
                Button("Show Result in Finder") { NSWorkspace.shared.activateFileViewerSelecting([output]) }
                Button("Open Result") { NSWorkspace.shared.open(output) }
            }
            Divider()
            Button("Remove from List", action: remove).disabled(running)
        }
    }

    private var thumbnail: some View {
        Group {
            if let image = item.thumbnail {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "photo").foregroundStyle(.white.opacity(0.4))
            }
        }
        .frame(width: 42, height: 42)
        .background(Color.white.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    @ViewBuilder
    private var detail: some View {
        switch item.state {
        case .failed(let message):
            Text(message)
                .font(.caption)
                .foregroundStyle(.orange)
                .lineLimit(2)
                .help(message)
        case .done(let output, let took):
            Text("\(output.lastPathComponent) · \(clockText(took))")
                .font(.caption)
                .foregroundStyle(.green.opacity(0.85))
                .lineLimit(1)
                .truncationMode(.middle)
        default:
            let size = finalSize(width: item.info.width, height: item.info.height, scale: scale, longSide: longSide)
            Text(verbatim: "\(item.info.width)×\(item.info.height)  →  \(size.width)×\(size.height)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.white.opacity(0.5))
        }
    }

    @ViewBuilder
    private var trailing: some View {
        if running {
            ZStack {
                Circle().stroke(Color.white.opacity(0.12), lineWidth: 3)
                Circle()
                    .trim(from: 0, to: fraction ?? 0.04)
                    .stroke(Palette.yellow, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.3), value: fraction)
            }
            .frame(width: 22, height: 22)
        } else if case .done(let output, _) = item.state {
            HStack(spacing: 10) {
                Button { NSWorkspace.shared.open(output) } label: { Image(systemName: "eye") }
                    .help("Open the result")
                Button { NSWorkspace.shared.activateFileViewerSelecting([output]) } label: { Image(systemName: "magnifyingglass") }
                    .help("Show the result in Finder")
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.7))
        } else {
            Button(action: remove) {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.white.opacity(0.4))
            }
            .buttonStyle(.plain)
            .help("Remove from the list")
        }
    }
}

// MARK: - Pieces

/// A small Kandinsky-style composition: concentric circles, a triangle and a line.
private struct KandinskyMark: View {
    var body: some View {
        Canvas { context, size in
            let s = min(size.width, size.height)
            let rect = CGRect(x: 0, y: 0, width: s, height: s)
            context.fill(Path(roundedRect: rect, cornerRadius: s * 0.24, style: .continuous),
                         with: .color(Color(red: 0.13, green: 0.12, blue: 0.28)))
            let center = CGPoint(x: s * 0.42, y: s * 0.56)
            for (radius, color) in [(0.30, Palette.cobalt), (0.21, Palette.yellow), (0.12, Palette.vermilion)] {
                let r = s * radius
                context.fill(Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r)),
                             with: .color(color))
            }
            var triangle = Path()
            triangle.move(to: CGPoint(x: s * 0.62, y: s * 0.16))
            triangle.addLine(to: CGPoint(x: s * 0.86, y: s * 0.16))
            triangle.addLine(to: CGPoint(x: s * 0.86, y: s * 0.40))
            triangle.closeSubpath()
            context.fill(triangle, with: .color(.white.opacity(0.9)))
            var line = Path()
            line.move(to: CGPoint(x: s * 0.14, y: s * 0.22))
            line.addLine(to: CGPoint(x: s * 0.84, y: s * 0.86))
            context.stroke(line, with: .color(.white.opacity(0.85)), lineWidth: max(1, s * 0.03))
        }
    }
}

/// Removes the resize handle from the hosting window, so it keeps the size its content needs.
private struct FixedWindow: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            view.window?.styleMask.remove(.resizable)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            nsView.window?.styleMask.remove(.resizable)
        }
    }
}

/// Looks like a standard small bordered button, but keeps its label in the accent colour.
private struct AccentTextButtonStyle: ButtonStyle {
    let color: Color
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.medium))
            .foregroundStyle(isEnabled ? color : color.opacity(0.4))
            .padding(.horizontal, 10)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.white.opacity(configuration.isPressed ? 0.28 : 0.16))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5)
            )
    }
}

/// A rounded panel used for each section, with an optional accessory on the title row.
private struct Card<Content: View, Accessory: View>: View {
    let title: String
    @ViewBuilder let accessory: Accessory
    @ViewBuilder let content: Content

    init(title: String, @ViewBuilder accessory: () -> Accessory, @ViewBuilder content: () -> Content) {
        self.title = title
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title.uppercased())
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.5))
                Spacer()
                accessory
            }
            .frame(minHeight: 18)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.white.opacity(0.06))
        )
    }
}

extension Card where Accessory == EmptyView {
    init(title: String, @ViewBuilder content: () -> Content) {
        self.init(title: title, accessory: { EmptyView() }, content: content)
    }
}
