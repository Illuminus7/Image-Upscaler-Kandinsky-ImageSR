import Foundation

/// Upscale factor. Kandinsky ImageSR 2.0 ships calibrated settings for ×2 and ×4 only.
enum Scale: Int, CaseIterable, Identifiable {
    case x2 = 2
    case x4 = 4

    var id: Int { rawValue }
    var label: String { "×\(rawValue)" }
}

/// How much detail the model may invent: the node's calibrated presets 0…8, 4 being the model's default.
enum Creativity {
    static let range = 0...8
    static let standard = 4
}

/// The file written next to the original.
enum OutputFormat: String, CaseIterable, Identifiable {
    case png, jpeg

    var id: String { rawValue }
    var label: String { self == .png ? "PNG" : "JPEG" }
    var fileExtension: String { self == .png ? "png" : "jpg" }
}

/// Whether the upscaled image is scaled down before it is saved, to a long side in pixels.
enum ResizeMode: String, CaseIterable, Identifiable {
    case full, preset, custom

    var id: String { rawValue }
    var label: String {
        switch self {
        case .full: return "Full Size"
        case .preset: return String(Self.presetLongSide)
        case .custom: return "Custom"
        }
    }

    static let presetLongSide = 2048
    /// The custom long side the app accepts (JPEG allows at most 65,500 pixels per side).
    static let customRange = 16...65_500
}

/// The size an image is saved at: upscaled by `scale`, then, with `longSide`, scaled down so its longer
/// side is that many pixels. A result that is already that small is never enlarged. This mirrors the
/// engine's save node (EngineAddons/KandinskyUpscalerApp).
func finalSize(width: Int, height: Int, scale: Scale, longSide: Int?) -> (width: Int, height: Int) {
    let w = width * scale.rawValue, h = height * scale.rawValue
    guard let longSide, longSide > 0, max(w, h) > longSide else { return (w, h) }
    let ratio = Double(longSide) / Double(max(w, h))
    // Python's round() rounds halves to even; .toNearestOrEven matches it.
    return w >= h ? (longSide, max(1, Int((Double(h) * ratio).rounded(.toNearestOrEven))))
                  : (max(1, Int((Double(w) * ratio).rounded(.toNearestOrEven))), longSide)
}

/// The two files Kandinsky ImageSR needs, in a ComfyUI models layout (the layout of
/// PedroMarinhoDev/Kandinsky-SR-ComfyUI, which the ComfyUI-KandinskySR nodes read):
///
/// - the transformer, Kandinsky Lab's release as one ComfyUI file in int8 ConvRot, in
///   `diffusion_models/kandinsky-sr/`;
/// - the FLUX.1 VAE (`ae.safetensors`), which is the VAE Kandinsky ImageSR ships with, in `vae/`.
///   Black Forest Labs' own copy needs a Hugging Face login; Comfy-Org's copy is the same file
///   (same SHA-256) and needs none.
enum KandinskyModels {
    static let transformer = ModelFile(
        name: "kandinsky_image_sr_2.0_int8_convrot.safetensors",
        folder: "diffusion_models/kandinsky-sr",
        remote: "https://huggingface.co/PedroMarinhoDev/Kandinsky-SR-ComfyUI/resolve/main/diffusion_models/kandinsky-sr/kandinsky_image_sr_2.0_int8_convrot.safetensors",
        knownSize: 5_135_652_200,
        knownSHA256: "a9e7029891ae737dca2b91710282ca7316f310ea5f5fd13e45ac13ac737d218f")

    static let vae = ModelFile(
        name: "ae.safetensors",
        folder: "vae",
        remote: "https://huggingface.co/Comfy-Org/Lumina-Image-2/resolve/main/split_files/vae/ae.safetensors",
        knownSize: 335_304_388,
        knownSHA256: "afc8e28272cd15db3919bacdb6918ce9c1ed22e96cb12c4d5ed0fba823529e38")

    /// Smallest first, so a quick download proves the connection.
    static let all = [vae, transformer]
    /// The top-level folders the files go in ("diffusion_models", "vae").
    static let subfolders = Set(all.map { String($0.folder.split(separator: "/")[0]) })

    /// What versions 1.x used in place of the int8 transformer: the bf16 file from
    /// hmdlsk/Kandinsky-ImageSR-2.0-ComfyUI-Unofficial (10.25 GB), and its partial download.
    /// Version 2.0 deletes them when it switches the folder to the int8 file.
    static let legacyTransformer = "diffusion_models/kandinsky_imagesr_2.0.safetensors"
    static let legacy = [legacyTransformer, legacyTransformer + ".download"]

    /// The old files present in a models folder.
    static func legacyFiles(in modelsFolder: URL) -> [URL] {
        legacy.map { modelsFolder.appendingPathComponent($0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }
}

/// One model file and where it comes from on Hugging Face.
///
/// `knownSize` and `knownSHA256` are the published values when this app was built. A download
/// is checked against the hash Hugging Face reports at download time, and falls back to these.
struct ModelFile: Hashable {
    let name: String
    let folder: String
    let remote: String
    let knownSize: Int64
    let knownSHA256: String

    var relativePath: String { "\(folder)/\(name)" }
    var remoteURL: URL { URL(string: remote)! }
    var approxSizeGB: Double { Double(knownSize) / 1_000_000_000 }

    func localURL(in modelsFolder: URL) -> URL {
        modelsFolder.appendingPathComponent(relativePath)
    }

    /// True when the file is in the folder and is not obviously truncated. The bound is loose
    /// (90%) so that a newer upstream version of the file is still accepted.
    func isPresent(in modelsFolder: URL) -> Bool {
        let path = localURL(in: modelsFolder).path
        guard let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int64 else {
            return false
        }
        return size >= knownSize * 9 / 10
    }
}
