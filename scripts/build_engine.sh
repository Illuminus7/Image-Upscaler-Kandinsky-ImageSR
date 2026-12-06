#!/bin/bash
# Stages the ComfyUI engine that ships inside Kandinsky Upscaler.app:
#   - a standalone Python 3.13 (python-build-standalone, pinned below)
#   - PyTorch, ComfyUI's and int8-Fast's requirements and pillow-heif (HEIC input), at the
#     versions in scripts/engine-requirements.txt
#   - ComfyUI (without models, outputs or other custom nodes)
#   - the ComfyUI-KandinskySR nodes (Kandinsky ImageSR 2.0, with int8 ConvRot model files)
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
# ComfyUI-KandinskySR 1.0.0 (main, with its sample media) and int8-Fast 1.4.0.
COMFY_REPO="https://github.com/Comfy-Org/ComfyUI.git"
COMFY_COMMIT="4fcb66254e833ef1f22a81f8bcdd033b57579618"
KSR_REPO="https://github.com/PedroMarinhoDev/ComfyUI-KandinskySR.git"
KSR_COMMIT="a5ab693585df5d53686057f3edf5aae8bcbe66a1"
INT8_REPO="https://github.com/Illuminus7/ComfyUI-AppleSilicon-int8-Fast.git"
INT8_COMMIT="4e0bb13b7d7ebb7f1564c3e316e77f9a6ed5fe2b"

# The standalone Python, pinned to the build the engine was tested with. Its archive is
# checked against the release's SHA256SUMS.
PBS_TAG="20261124"
PY_FULL="3.13.18"
# Every Python package, at the version the engine was tested with (torchaudio is left out:
# the engine does not process audio).
LOCK="scripts/engine-requirements.txt"
STAGE="build/engine-stage"
SOURCES="build/sources"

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
    fetch_source ComfyUI-KandinskySR "$KSR_REPO" "$KSR_COMMIT"
    KSR_SRC="$SOURCES/ComfyUI-KandinskySR"
fi
if [ -z "${INT8_SRC:-}" ]; then
    fetch_source ComfyUI-AppleSilicon-int8-Fast "$INT8_REPO" "$INT8_COMMIT"
    INT8_SRC="$SOURCES/ComfyUI-AppleSilicon-int8-Fast"
fi

for required in "$COMFY_SRC/main.py" "$COMFY_SRC/requirements.txt" \
                "$KSR_SRC/__init__.py" "$KSR_SRC/kandinsky_sr/image/nodes.py" \
                "$INT8_SRC/__init__.py" "$INT8_SRC/requirements.txt" "$LOCK"; do
    if [ ! -e "$required" ]; then
        echo "Missing: $required" >&2
        exit 1
    fi
done

rm -rf "$STAGE"
mkdir -p "$STAGE"

echo "==> Downloading standalone Python $PY_FULL ($PBS_TAG)"
PBS_ARCHIVE="cpython-$PY_FULL+$PBS_TAG-aarch64-apple-darwin-install_only.tar.gz"
PBS_BASE="https://github.com/astral-sh/python-build-standalone/releases/download/$PBS_TAG"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
curl -fsSL -o "$tmp/python.tar.gz" "$PBS_BASE/${PBS_ARCHIVE//+/%2B}"
expected="$(curl -fsSL "$PBS_BASE/SHA256SUMS" | awk -v n="$PBS_ARCHIVE" '$2 == n {print $1}')"
actual="$(shasum -a 256 "$tmp/python.tar.gz" | cut -d' ' -f1)"
if [ -z "$expected" ] || [ "$expected" != "$actual" ]; then
    echo "The Python archive does not match the release's SHA256SUMS." >&2
    exit 1
fi
tar -xzf "$tmp/python.tar.gz" -C "$STAGE"
# The release tag, for the licence step (collect_licenses.sh).
echo "$PBS_TAG" > "$STAGE/python/BUILD"
PY="$STAGE/python/bin/python3"
# In case the build marks itself as externally managed (PEP 668): this copy is ours to fill.
rm -f "$STAGE"/python/lib/python3*/EXTERNALLY-MANAGED

echo "==> Installing PyTorch, ComfyUI's and int8-Fast's requirements, and pillow-heif"
"$PY" -m pip --version >/dev/null 2>&1 || "$PY" -m ensurepip
# Exactly the tested versions: --no-deps installs nothing the list doesn't name, and
# pip check then makes sure the list is complete and consistent.
"$PY" -m pip install --no-cache-dir --disable-pip-version-check --no-deps -r "$LOCK"
"$PY" -m pip check --disable-pip-version-check

echo "==> Copying ComfyUI"
mkdir -p "$STAGE/ComfyUI"
# '/.*' skips every hidden top-level entry, including a source install's own .venv and .git.
rsync -a \
    --exclude='/.*' --exclude='/models' --exclude='/input' --exclude='/output' \
    --exclude='/temp' --exclude='/user' --exclude='/custom_nodes' --exclude='/tests' \
    --exclude='/tests-unit' --exclude='__pycache__' \
    "$COMFY_SRC/" "$STAGE/ComfyUI/"
mkdir -p "$STAGE/ComfyUI/models/diffusion_models" "$STAGE/ComfyUI/models/vae" "$STAGE/ComfyUI/custom_nodes"

echo "==> Copying the KandinskySR nodes"
# The README media, tests, example workflows and conversion tools are not needed to run them.
rsync -a --exclude='/.*' --exclude='/assets' --exclude='/tests' --exclude='/tools' \
    --exclude='/example_workflows' --exclude='__pycache__' \
    "$KSR_SRC/" "$STAGE/ComfyUI/custom_nodes/ComfyUI-KandinskySR/"

echo "==> Copying the int8-Fast node"
# Its tests are not needed to run it.
rsync -a --exclude='/.*' --exclude='/tests' --exclude='/conftest.py' --exclude='__pycache__' \
    "$INT8_SRC/" "$STAGE/ComfyUI/custom_nodes/ComfyUI-AppleSilicon-int8-Fast/"

echo "==> Removing bytecode caches"
find "$STAGE" -name "__pycache__" -type d -prune -exec rm -rf {} +

./scripts/scrub_engine.sh

date -u +%Y-%m-%dT%H:%M:%SZ > "$STAGE/.complete"
echo "Engine staged at $STAGE"
