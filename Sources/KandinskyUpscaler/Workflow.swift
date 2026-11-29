import Foundation

/// The upscale graph for one image, in ComfyUI's API format. It is the KSR-Unofficial example
/// workflow, with the app's own load and save nodes in place of Load Image and Save Image so the
/// engine reads and writes the user's files where they are:
///
///   KUPLoadImage (path) ─────────────────────────────┐
///   KandinskySRModelLoader ──> KandinskySRUpscale <──┘ ──> KUPSaveImage (final path)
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
            "2": node("KandinskySRModelLoader", [
                "model_name": KandinskyModels.transformer.name,
                "weight_dtype": "default",
            ]),
            "3": node("VAELoader", ["vae_name": KandinskyModels.vae.name]),
            upscaleNode: node("KandinskySRUpscale", [
                "sr_model": link("2", 0),
                "vae": link("3", 0),
                "image": link("1", 0),
                "upscale_factor": String(scale.rawValue),
                "creativity": creativity,
                "overlap": 0.25,
                "tile_batch_size": 1,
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
