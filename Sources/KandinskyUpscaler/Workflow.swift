import Foundation

/// The upscale graph for one image, in ComfyUI's API format. It is ComfyUI-KandinskySR's example
/// image workflow with the int8 transformer, with the app's own load and save nodes in place of
/// Load Image and Save Image so the engine reads and writes the user's files where they are:
///
///   KUPLoadImage (path) ───────────────────────────────┐
///   KandinskyImageSRLoader ──> KandinskyImageSRUpscale <┘ ──> KUPSaveImage (final path)
///   VAELoader (FLUX.1 ae) ───┘
enum KandinskyWorkflow {
    /// The node whose progress bar counts the tiles (encode, transformer and decode, in turn).
    static let upscaleNode = "4"
    static let saveNode = "5"

    /// `longSide` above 0 scales the result down to that long side before it is saved.
    static func graph(source: URL, destination: URL, scale: Scale, creativity: Int, format: OutputFormat,
                      longSide: Int) -> [String: Any] {
        [
            "1": node("KUPLoadImage", ["path": source.path]),
            // The node lists files by their path under diffusion_models.
            "2": node("KandinskyImageSRLoader", [
                "model": "kandinsky-sr/" + KandinskyModels.transformer.name,
            ]),
            "3": node("VAELoader", ["vae_name": KandinskyModels.vae.name]),
            upscaleNode: node("KandinskyImageSRUpscale", [
                "model": link("2", 0),
                "vae": link("3", 0),
                "image": link("1", 0),
                "scale": "\(scale.rawValue)x",
                "creativity": creativity,
                // One tile per call: more is not faster, and the FLUX VAE's attention for many tiles
                // at once exceeds what Metal allows in one tensor.
                "tile_batch_size": 1,
                // "fast" needs CUDA and Triton; on a Mac the node runs the exact ops either way.
                "kernels": "exact",
            ]),
            saveNode: node("KUPSaveImage", [
                "images": link(upscaleNode, 0),
                "source_path": source.path,
                "dest_path": destination.path,
                "format": format.rawValue,
                "max_long_side": longSide,
            ]),
        ]
    }

    private static func node(_ classType: String, _ inputs: [String: Any]) -> [String: Any] {
        ["class_type": classType, "inputs": inputs]
    }

    private static func link(_ nodeID: String, _ output: Int) -> [Any] {
        [nodeID, output]
    }
}
