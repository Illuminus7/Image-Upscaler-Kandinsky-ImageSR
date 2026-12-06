# Kandinsky Upscaler

<p align="center">
  <img src="Design/screenshot.webp" width="646" alt="The Kandinsky Upscaler window: an image drop area, the Factor, Final size, Creativity and Save as settings, the model files folder, and the Upscale button">
</p>

A macOS app (Apple Silicon, macOS 14+) that upscales images ×2 or ×4 with
[Kandinsky ImageSR 2.0](https://huggingface.co/kandinskylab/Kandinsky-ImageSR-2.0) by Kandinsky Lab, a 4.5B
one-step diffusion super-resolution model, in its int8 ConvRot version. It runs on a ComfyUI engine
bundled inside the app, with the [ComfyUI-KandinskySR](https://github.com/PedroMarinhoDev/ComfyUI-KandinskySR)
nodes and the [ComfyUI-AppleSilicon-int8-Fast](https://github.com/Illuminus7/ComfyUI-AppleSilicon-int8-Fast)
node, on the Mac's GPU.

This is an independent app, not affiliated with or endorsed by Kandinsky Lab. All credit for the model
goes to Kandinsky Lab.

## Use

1. **Images**: drop images (or a folder of them) on the window, use **Add…** (⌘O), or open them with the
   app from Finder (Open With, or drop them on the Dock icon). PNG, JPEG, HEIC, TIFF, WebP and BMP work.
   Images can be added while others are being upscaled.
2. **Settings**:
   - **Factor**: ×2 or ×4, the two factors the model ships calibrated settings for.
   - **Final size**: Full Size, 2048, or Custom. With 2048 or a custom number, the upscaled image is
     scaled down (Lanczos) so its long side is that many pixels before it is saved, and the size is
     added to the name (`<name> upscaled 4x 2048px.png`). A result already that small is not
     enlarged. The full upscale is still made first, so memory and time are the same.
   - **Creativity**: 0–8, the model's calibrated presets. 4 is the model's default; lower stays closer to
     the original, higher invents more detail.
   - **Save as**: PNG (lossless) or JPEG (quality 95). The result is saved next to the original as
     `<name> upscaled 4x.png` (a number is added if the name is taken). Transparency, the colour
     profile, EXIF and the print size are kept. An image with transparency is always saved as PNG.
3. **Model files**: choose a folder. The two files are downloaded there on first use (about 5.5 GB),
   in a ComfyUI layout, so an existing ComfyUI `models` folder works as-is:

   | File | Size | From |
   |---|---|---|
   | `diffusion_models/kandinsky-sr/kandinsky_image_sr_2.0_int8_convrot.safetensors` | 5.14 GB | [PedroMarinhoDev/Kandinsky-SR-ComfyUI](https://huggingface.co/PedroMarinhoDev/Kandinsky-SR-ComfyUI) |
   | `vae/ae.safetensors` (FLUX.1 VAE) | 335 MB | [Comfy-Org/Lumina-Image-2](https://huggingface.co/Comfy-Org/Lumina-Image-2) |

   The VAE is the FLUX.1 VAE that Kandinsky ImageSR ships with. Black Forest Labs' own copy needs a
   Hugging Face login; Comfy-Org's copy is the identical file (same SHA-256) and needs none.

   **Coming from version 1.x:** versions 1.x used the bf16 model
   (`diffusion_models/kandinsky_imagesr_2.0.safetensors`, 10.25 GB). When 2.0 finds it in the models
   folder, it says the switch to the int8 model is needed, deletes the old file (and any partial
   download of it) and downloads the int8 model. The VAE is the same and is kept. **Not Now** leaves
   everything as it is; the app then asks again before the next upscale or download.
4. **Upscale**: images are upscaled from the top of the list. A failed image is marked with the reason
   and the run goes on. Finished images show buttons to open the result or show it in Finder.

## Build

Requires Xcode (or the Command Line Tools) and git.

```bash
./scripts/build_app.sh       # builds build/Kandinsky Upscaler.app
./scripts/make_dmg.sh        # optional: build/Kandinsky-Upscaler-<version>.dmg
```

The first build downloads about 1 GB: `scripts/build_engine.sh` stages the engine in
`build/engine-stage` (delete it to stage again):

- a standalone Python 3.13.18 ([python-build-standalone](https://github.com/astral-sh/python-build-standalone)
  20261124), with PyTorch 2.15.0, the requirements of ComfyUI and int8-Fast, and pillow-heif (HEIC
  input), each at the version listed in `scripts/engine-requirements.txt`, the versions the app was
  tested with;
- [ComfyUI](https://github.com/Comfy-Org/ComfyUI) 0.46.4, at its pinned release commit;
- [ComfyUI-KandinskySR](https://github.com/PedroMarinhoDev/ComfyUI-KandinskySR) 1.0.0, at a pinned commit:
  Kandinsky ImageSR 2.0 as native ComfyUI nodes, which load the int8 ConvRot model;
- [ComfyUI-AppleSilicon-int8-Fast](https://github.com/Illuminus7/ComfyUI-AppleSilicon-int8-Fast) 1.4.0,
  at a pinned commit: Metal kernels and memory handling for ComfyUI on Apple Silicon.

## How it works

The bundled ComfyUI runs headless on a free localhost port. Each image is one run of this graph:
Load Image From Path → Kandinsky Image SR Upscale (with Load Kandinsky Image SR Model and the FLUX.1
VAE) → Save Image To Path. It is ComfyUI-KandinskySR's example image workflow with the int8 model, one
tile per call and the `exact` kernels (the `fast` ones need CUDA and Triton). The image is cut into tiles that are 1024 px at output size; each tile is VAE-encoded,
corrected in one transformer step and decoded, and the tiles are blended with Hanning windows. The
model is deterministic: the same image and settings give the same result. The engine stays loaded for
five minutes after a run, then stops. Only one copy of the app runs at a time.

Small text turns into plausible but wrong letters, the usual failure of generative upscalers. Don't
use it where small print has to be exact.

## License

The app's own code is under the [MIT License](LICENSE). The built app bundles ComfyUI (GPL-3.0),
ComfyUI-KandinskySR (GPL-3.0, with MIT parts), ComfyUI-AppleSilicon-int8-Fast (MIT), PyTorch
(BSD-3-Clause), Python (PSF License) and
the Python packages ComfyUI installs, each under its own licence. Their licence texts are in the app,
in `Contents/Resources/Licenses`, with `THIRD-PARTY-NOTICES.txt` listing each part, its licence and
where its source is (the DMG carries a copy of the notices). `scripts/collect_licenses.sh` gathers them
at build time; it downloads the bundled Python's licence texts once (about 60 MB), and the few texts
that packages leave out of their wheels are kept in `ThirdPartyLicenses/`. The model files are not part of the
app; Kandinsky ImageSR 2.0 is MIT-licensed by Kandinsky Lab (the int8 file is PedroMarinhoDev's
conversion of it, also MIT), and the FLUX.1 VAE is Apache-2.0 by Black Forest Labs.
