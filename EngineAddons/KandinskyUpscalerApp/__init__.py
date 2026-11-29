"""Kandinsky Upscaler's own add-on for the bundled ComfyUI. It keeps the app free of temporary files:

- The models folder the user chose is registered from the KUP_MODELS_DIR environment variable, so
  no extra_model_paths.yaml has to be written.
- KUPLoadImage reads the user's image where it is: nothing is copied into ComfyUI's input folder.
- KUPSaveImage writes the upscaled image straight to its final path, next to the original: nothing
  is written to ComfyUI's output folder. Transparency, the colour profile, EXIF and the print size
  of the original are kept.

Nothing here writes logs.
"""

from __future__ import annotations

import os

import numpy as np
import torch
from PIL import Image, ImageOps

import folder_paths

# HEIC/HEIF (iPhone photos), when pillow-heif is in the engine.
try:
    from pillow_heif import register_heif_opener

    register_heif_opener()
except Exception:  # pragma: no cover - optional
    pass

# The user's own files: large images are expected, not a decompression bomb.
Image.MAX_IMAGE_PIXELS = None

_MODELS = os.environ.get("KUP_MODELS_DIR")
if _MODELS:
    folder_paths.add_model_folder_path("diffusion_models", os.path.join(_MODELS, "diffusion_models"), is_default=True)
    folder_paths.add_model_folder_path("vae", os.path.join(_MODELS, "vae"), is_default=True)


def _has_alpha(img: Image.Image) -> bool:
    return img.mode in ("RGBA", "LA", "PA", "RGBa", "La") or (img.mode == "P" and "transparency" in img.info)


def _open_upright(path: str) -> Image.Image:
    img = Image.open(path)
    img.seek(0)  # first frame of a multi-frame file
    return ImageOps.exif_transpose(img)


def _to_rgb8(img: Image.Image) -> Image.Image:
    """8-bit RGB (or RGBA when the image has transparency). 16-bit and float images are scaled down."""
    if img.mode in ("I;16", "I;16B", "I;16L", "I"):
        arr = np.asarray(img, dtype=np.float32)
        peak = 65535.0 if arr.max() > 255 else 255.0
        img = Image.fromarray(np.clip(arr / peak * 255.0 + 0.5, 0, 255).astype(np.uint8), "L")
    elif img.mode == "F":
        arr = np.asarray(img, dtype=np.float32)
        img = Image.fromarray(np.clip(arr * 255.0 + 0.5, 0, 255).astype(np.uint8), "L")
    return img.convert("RGBA" if _has_alpha(img) else "RGB")


def _downsized(size: tuple[int, int], long_side: int) -> tuple[int, int]:
    """The size with the longer side at `long_side`, keeping the aspect ratio; never larger than `size`."""
    width, height = size
    if long_side <= 0 or max(width, height) <= long_side:
        return size
    scale = long_side / max(width, height)
    if width >= height:
        return long_side, max(1, round(height * scale))
    return max(1, round(width * scale)), long_side


class KUPLoadImage:
    """Loads an image from an absolute path, upright (EXIF orientation applied), as RGB."""

    @classmethod
    def INPUT_TYPES(cls):
        return {"required": {"path": ("STRING", {"default": ""})}}

    RETURN_TYPES = ("IMAGE",)
    FUNCTION = "load"
    CATEGORY = "Kandinsky Upscaler"

    def load(self, path):
        with _open_upright(path) as img:
            rgb = _to_rgb8(img).convert("RGB")
        arr = np.asarray(rgb, dtype=np.float32) / 255.0
        return (torch.from_numpy(arr)[None],)

    @classmethod
    def IS_CHANGED(cls, path):
        # Re-read the file when it changed on disk, even under the same name.
        try:
            st = os.stat(path)
            return f"{path}|{st.st_size}|{st.st_mtime_ns}"
        except OSError:
            return float("nan")


class KUPSaveImage:
    """Writes the upscaled image to `dest_path`, which must not exist yet. A half-written file is removed.

    With `max_long_side` above 0, the image is first scaled down (Lanczos) so that its longer side is that
    many pixels. A result that is already that small or smaller is never enlarged."""

    @classmethod
    def INPUT_TYPES(cls):
        return {
            "required": {
                "images": ("IMAGE",),
                "source_path": ("STRING", {"default": ""}),
                "dest_path": ("STRING", {"default": ""}),
                "format": (["png", "jpeg"], {"default": "png"}),
            },
            "optional": {
                "max_long_side": ("INT", {"default": 0, "min": 0, "max": 65535,
                                  "tooltip": "Scale the result down to this long side in pixels; 0 keeps the full size."}),
            },
        }

    RETURN_TYPES = ()
    FUNCTION = "save"
    OUTPUT_NODE = True
    CATEGORY = "Kandinsky Upscaler"

    def save(self, images, source_path, dest_path, format, max_long_side=0):
        # Converted to 8 bits a strip of rows at a time: a 16384 x 16384 result is 3.2 GB as floats, and
        # converting it in one go would hold two or three more float copies at once.
        source = images[0]
        height = source.shape[0]
        pixels = np.empty((height, source.shape[1], 3), dtype=np.uint8)
        for top in range(0, height, 1024):
            strip = source[top:top + 1024, :, :3].to("cpu", torch.float32)
            pixels[top:top + 1024] = strip.clamp(0.0, 1.0).mul_(255.0).add_(0.5).to(torch.uint8).numpy()
        del strip, source
        out = Image.fromarray(pixels, "RGB")
        del pixels
        target = _downsized(out.size, max_long_side)
        if target != out.size:
            out = out.resize(target, Image.Resampling.LANCZOS, reducing_gap=3.0)

        with _open_upright(source_path) as src:
            icc = src.info.get("icc_profile")
            dpi = src.info.get("dpi")
            exif = src.getexif()
            alpha = _to_rgb8(src).getchannel("A") if _has_alpha(src) else None

        if alpha is not None and format == "png":
            out.putalpha(alpha.resize(out.size, Image.Resampling.LANCZOS))
        del alpha

        params = {}
        if icc:
            params["icc_profile"] = icc
        if dpi and len(dpi) == 2 and src.size[0] > 0:
            # Same print size as the original: more pixels per inch.
            factor = out.size[0] / src.size[0]
            params["dpi"] = (float(dpi[0]) * factor, float(dpi[1]) * factor)
        if exif:
            exif[0x0112] = 1  # the pixels are already upright
            for tag in (0xA002, 0xA003):  # PixelXDimension / PixelYDimension would be stale
                exif.pop(tag, None)
            params["exif"] = exif.tobytes()

        if format == "jpeg":
            params.update(quality=95, subsampling=0)
            pil_format = "JPEG"
        else:
            params.update(compress_level=4)
            pil_format = "PNG"

        handle = open(dest_path, "xb")  # never overwrites an existing file
        try:
            with handle:
                out.save(handle, pil_format, **params)
        except BaseException:
            try:
                os.remove(dest_path)
            except OSError:
                pass
            raise
        return {"ui": {"kup_output": [dest_path]}}


NODE_CLASS_MAPPINGS = {"KUPLoadImage": KUPLoadImage, "KUPSaveImage": KUPSaveImage}
NODE_DISPLAY_NAME_MAPPINGS = {
    "KUPLoadImage": "Load Image From Path (Kandinsky Upscaler)",
    "KUPSaveImage": "Save Image To Path (Kandinsky Upscaler)",
}
