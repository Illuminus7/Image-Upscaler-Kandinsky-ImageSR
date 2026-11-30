#!/bin/bash
# Stages the ComfyUI engine that ships inside Kandinsky Upscaler.app:
#   - a standalone Python 3.13 (python-build-standalone, fetched by uv)
#   - PyTorch (pinned below), ComfyUI's requirements and pillow-heif (HEIC input)
#   - ComfyUI (without models, outputs or other custom nodes)
#   - the ComfyUI-KSR-Unofficial nodes (Kandinsky ImageSR 2.0), with this app's patch from
#     engine_patches/ (fewer tiles per VAE call on Apple GPUs; see scripts/patch_engine.sh)
#   - the ComfyUI-AppleSilicon-int8-Fast node (Metal kernels and memory handling for Apple
#     Silicon) and its requirements
# ComfyUI and the nodes are downloaded from GitHub at the commits pinned below, so no local
# ComfyUI is needed. To use local copies instead, set COMFY_SRC (and KSR_SRC, INT8_SRC).
# The app's own add-on (EngineAddons/) is added by build_app.sh.
# Output: build/engine-stage (copied into the app by build_app.sh).
# Run once; delete build/engine-stage to rebuild from scratch.
set -euo pipefail

cd "$(dirname "$0")/.."

# Sources, pinned to the commits the app was tested with: ComfyUI 0.46.4,
# ComfyUI-KSR-Unofficial 0.1.0 and int8-Fast 1.4.0.
COMFY_REPO="https://github.com/Comfy-Org/ComfyUI.git"
COMFY_COMMIT="4fcb66254e833ef1f22a81f8bcdd033b57579618"
KSR_REPO="https://github.com/the-aSak/ComfyUI-KSR-Unofficial.git"
KSR_COMMIT="33c2ed97064cd7333989d6f27d7eea0e13b0249a"
INT8_REPO="https://github.com/Illuminus7/ComfyUI-AppleSilicon-int8-Fast.git"
INT8_COMMIT="4e0bb13b7d7ebb7f1564c3e316e77f9a6ed5fe2b"

# PyTorch for Apple Silicon, pinned to the version the engine was tested with. torchaudio is
# left out: the engine does not process audio.
TORCH_PINS=("torch==2.15.0" "torchvision==0.29.2")
# HEIC/HEIF input (iPhone photos) for Pillow.
HEIF_PIN="pillow-heif==1.8.1"
STAGE="build/engine-stage"
SOURCES="build/sources"
PY_VERSION="3.13"

if [ -f "$STAGE/.complete" ]; then
    echo "Engine already staged at $STAGE (delete it to rebuild)."
    exit 0
fi

# Downloads one repository at one commit (no history) into build/sources/<name>.
fetch_source() {
    local name="$1" repo="$2" commit="$3" dest="$SOURCES/$1"
    if [ "$(git -C "$dest" rev-parse HEAD 2>/dev/null || true)" = "$commit" ]; then
        echo "==> $name already at ${commit:0:12}"
        return
    fi
    echo "==> Downloading $name at ${commit:0:12}"
    rm -rf "$dest"
    mkdir -p "$dest"
    git -C "$dest" init -q
    git -C "$dest" fetch -q --depth 1 "$repo" "$commit"
    git -C "$dest" -c advice.detachedHead=false checkout -q FETCH_HEAD
}

if [ -z "${COMFY_SRC:-}" ]; then
    fetch_source ComfyUI "$COMFY_REPO" "$COMFY_COMMIT"
    COMFY_SRC="$SOURCES/ComfyUI"
fi
if [ -z "${KSR_SRC:-}" ]; then
    fetch_source ComfyUI-KSR-Unofficial "$KSR_REPO" "$KSR_COMMIT"
    KSR_SRC="$SOURCES/ComfyUI-KSR-Unofficial"
fi
if [ -z "${INT8_SRC:-}" ]; then
    fetch_source ComfyUI-AppleSilicon-int8-Fast "$INT8_REPO" "$INT8_COMMIT"
    INT8_SRC="$SOURCES/ComfyUI-AppleSilicon-int8-Fast"
fi

for required in "$COMFY_SRC/main.py" "$COMFY_SRC/requirements.txt" \
                "$KSR_SRC/__init__.py" "$KSR_SRC/nodes.py" "$KSR_SRC/native/model.py" \
                "$INT8_SRC/__init__.py" "$INT8_SRC/requirements.txt"; do
    if [ ! -e "$required" ]; then
        echo "Missing: $required" >&2
        exit 1
    fi
done

rm -rf "$STAGE"
mkdir -p "$STAGE"

echo "==> Fetching standalone Python $PY_VERSION"
UV_PYTHON_INSTALL_DIR="$PWD/$STAGE/.uv" uv python install --no-bin "$PY_VERSION"
PY_BIN="$(UV_PYTHON_INSTALL_DIR="$PWD/$STAGE/.uv" uv python find --managed-python "$PY_VERSION")"
PY_ROOT="$(cd "$(dirname "$PY_BIN")/.." && pwd -P)"
mv "$PY_ROOT" "$STAGE/python"
rm -rf "$STAGE/.uv"
PY="$STAGE/python/bin/python3"
# uv marks its interpreters as externally managed (PEP 668); this copy is ours to fill.
rm -f "$STAGE"/python/lib/python3*/EXTERNALLY-MANAGED

echo "==> Installing PyTorch, ComfyUI's and int8-Fast's requirements, and pillow-heif"
"$PY" -m pip --version >/dev/null 2>&1 || "$PY" -m ensurepip
"$PY" -m pip install --no-cache-dir --disable-pip-version-check \
    "${TORCH_PINS[@]}" "$HEIF_PIN" \
    -r "$COMFY_SRC/requirements.txt" \
    -r "$INT8_SRC/requirements.txt"

echo "==> Copying ComfyUI"
mkdir -p "$STAGE/ComfyUI"
# '/.*' skips every hidden top-level entry, including a source install's own .venv and .git.
rsync -a \
    --exclude='/.*' --exclude='/models' --exclude='/input' --exclude='/output' \
    --exclude='/temp' --exclude='/user' --exclude='/custom_nodes' --exclude='/tests' \
    --exclude='/tests-unit' --exclude='__pycache__' \
    "$COMFY_SRC/" "$STAGE/ComfyUI/"
mkdir -p "$STAGE/ComfyUI/models/diffusion_models" "$STAGE/ComfyUI/models/vae" "$STAGE/ComfyUI/custom_nodes"

echo "==> Copying the KSR-Unofficial nodes and applying the app's patches"
KSR_DEST="$STAGE/ComfyUI/custom_nodes/ComfyUI-KSR-Unofficial"
# The example images, workflows and conversion tools are not needed to run them.
rsync -a --exclude='/.*' --exclude='/docs' --exclude='/tools' --exclude='/workflows' --exclude='__pycache__' \
    "$KSR_SRC/" "$KSR_DEST/"
./scripts/patch_engine.sh "$KSR_DEST"

echo "==> Copying the int8-Fast node"
# Its tests are not needed to run it.
rsync -a --exclude='/.*' --exclude='/tests' --exclude='/conftest.py' --exclude='__pycache__' \
    "$INT8_SRC/" "$STAGE/ComfyUI/custom_nodes/ComfyUI-AppleSilicon-int8-Fast/"

echo "==> Removing bytecode caches"
find "$STAGE" -name "__pycache__" -type d -prune -exec rm -rf {} +

./scripts/scrub_engine.sh

date -u +%Y-%m-%dT%H:%M:%SZ > "$STAGE/.complete"
echo "Engine staged at $STAGE"
