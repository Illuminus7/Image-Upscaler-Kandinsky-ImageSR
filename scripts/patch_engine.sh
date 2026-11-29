#!/bin/bash
# Applies the app's patches in engine_patches/ to the KSR-Unofficial nodes, in order. A patch that is
# already in place is skipped; one that applies neither way stops the build.
#
#   ComfyUI-KSR-Unofficial-1-mps-vae-batch.patch
#       The node VAE-encodes and decodes 8 tiles per call. On Apple GPUs the VAE's attention for one
#       1024 px tile is a 16384 x 16384 matrix, and MPSGraph refuses tensors with more than INT_MAX
#       elements, which 8 tiles exceed: any image of more than 7 tiles failed with "MPSGraph does not
#       support tensor dims larger than INT_MAX". The patch uses 2 tiles per call on Apple GPUs.
#
# Usage: scripts/patch_engine.sh [<KSR node folder>]  (default: the one in build/engine-stage)
set -euo pipefail

cd "$(dirname "$0")/.."
DEST="${1:-build/engine-stage/ComfyUI/custom_nodes/ComfyUI-KSR-Unofficial}"
[ -f "$DEST/nodes.py" ] || { echo "No KSR nodes at $DEST" >&2; exit 1; }

for patch_file in engine_patches/ComfyUI-KSR-Unofficial-*.patch; do
    if patch -d "$DEST" -p1 -R --dry-run -s -f < "$patch_file" >/dev/null 2>&1; then
        echo "    $(basename "$patch_file"): already applied"
    else
        patch -d "$DEST" -p1 -s -f --no-backup-if-mismatch < "$patch_file"
        echo "    $(basename "$patch_file"): applied"
    fi
done
find "$DEST" \( -name "*.orig" -o -name "*.rej" \) -delete
grep -q 'VAE_CHUNK = 2 if mm.get_torch_device().type == "mps"' "$DEST/nodes.py" ||
    { echo "The KSR patches did not apply." >&2; exit 1; }
