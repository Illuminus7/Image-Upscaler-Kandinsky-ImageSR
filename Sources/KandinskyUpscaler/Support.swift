import Foundation

/// A user-facing error. Messages are shown in the UI and never written to disk.
struct AppError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// The folders ComfyUI insists on having, under ~/Library/Application Support/Kandinsky Upscaler.
///
/// They stay empty: the engine reads each image where it is and writes the result straight to its
/// final place (see EngineAddons/KandinskyUpscalerApp), its database lives in memory, and nothing
/// is logged. They are emptied at launch in case anything was ever left there.
enum AppPaths {
    static let root: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Kandinsky Upscaler", isDirectory: true)
    }()

    static let input = root.appendingPathComponent("input", isDirectory: true)
    static let output = root.appendingPathComponent("output", isDirectory: true)
    static let temp = root.appendingPathComponent("temp", isDirectory: true)
    static let user = root.appendingPathComponent("user", isDirectory: true)

    static func cleanWorkFolders() {
        let fm = FileManager.default
        for folder in [input, output, temp, user] {
            guard let entries = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { continue }
            for entry in entries {
                try? fm.removeItem(at: entry)
            }
        }
    }

    static func prepare() throws {
        for folder in [input, output, temp, user] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }
}

/// The ComfyUI engine that ships inside the app bundle:
///   Resources/Engine/python      standalone Python 3.13 with PyTorch and ComfyUI's requirements
///   Resources/Engine/ComfyUI     ComfyUI, with custom_nodes/ComfyUI-KSR-Unofficial,
///                                custom_nodes/ComfyUI-AppleSilicon-int8-Fast and
///                                custom_nodes/KandinskyUpscalerApp
struct EngineLocation {
    let comfyDir: URL
    let python: URL

    static var bundled: EngineLocation {
        let engine = Bundle.main.resourceURL!.appendingPathComponent("Engine", isDirectory: true)
        return EngineLocation(comfyDir: engine.appendingPathComponent("ComfyUI", isDirectory: true),
                              python: engine.appendingPathComponent("python/bin/python3"))
    }

    var isReady: Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: comfyDir.appendingPathComponent("main.py").path)
            && fm.isExecutableFile(atPath: python.path)
            && fm.fileExists(atPath: comfyDir.appendingPathComponent("custom_nodes/ComfyUI-KSR-Unofficial").path)
            && fm.fileExists(atPath: comfyDir.appendingPathComponent("custom_nodes/ComfyUI-AppleSilicon-int8-Fast").path)
            && fm.fileExists(atPath: comfyDir.appendingPathComponent("custom_nodes/KandinskyUpscalerApp").path)
    }
}

/// 0:42, 12:05, 1:02:09
func clockText(_ seconds: TimeInterval) -> String {
    let total = max(0, Int(seconds))
    return total >= 3600
        ? String(format: "%d:%02d:%02d", total / 3600, total % 3600 / 60, total % 60)
        : String(format: "%d:%02d", total / 60, total % 60)
}
