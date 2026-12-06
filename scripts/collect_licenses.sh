#!/bin/bash
# Puts the licence texts of everything the app bundles into <out dir> (the app's
# Contents/Resources/Licenses), with THIRD-PARTY-NOTICES.txt listing each part, its licence,
# where its source is and where its texts are. Called by build_app.sh.
#
#   scripts/collect_licenses.sh <staged engine> <out dir>
#
# The bundled Python (python-build-standalone) has OpenSSL, SQLite, libffi, zlib, Tcl/Tk and more
# built in; their texts are only in the release's "full" archive, so that archive is downloaded
# once (about 60 MB), checked against the release's SHA256SUMS, and its licences kept in
# build/sources. The archive is zstd-compressed; it is unpacked with the zstandard package
# (installed into a temporary folder), so the zstd tool isn't needed.
set -euo pipefail

cd "$(dirname "$0")/.."
STAGE="$1"
OUT="$2"
SOURCES="build/sources"
PY="$STAGE/python/bin/python3"

# The pinned commits, from the script that stages the engine.
eval "$(grep -E '^(COMFY|KSR|INT8)_(REPO|COMMIT)=' scripts/build_engine.sh)"

rm -rf "$OUT"
mkdir -p "$OUT"

# --- Python and the libraries built into it
PBS_TAG="$(head -1 "$STAGE/python/BUILD")"
PY_FULL="$("$PY" -I -B -c 'import platform; print(platform.python_version())')"
PBS_NAME="cpython-$PY_FULL+$PBS_TAG-aarch64-apple-darwin-pgo+lto-full.tar.zst"
PBS_LICENSES="$SOURCES/python-licenses-$PY_FULL+$PBS_TAG"
if [ ! -f "$PBS_LICENSES/.complete" ] || [ ! -f "$PBS_LICENSES/PYTHON.json" ]; then
    echo "==> Downloading the licence texts of Python $PY_FULL ($PBS_TAG)"
    base="https://github.com/astral-sh/python-build-standalone/releases/download/$PBS_TAG"
    tmp="$(mktemp -d)"
    curl -fsSL -o "$tmp/full.tar.zst" "$base/${PBS_NAME//+/%2B}"
    expected="$(curl -fsSL "$base/SHA256SUMS" | awk -v n="$PBS_NAME" '$2 == n {print $1}')"
    actual="$(shasum -a 256 "$tmp/full.tar.zst" | cut -d' ' -f1)"
    if [ -z "$expected" ] || [ "$expected" != "$actual" ]; then
        rm -rf "$tmp"
        echo "The Python archive does not match the release's SHA256SUMS." >&2
        exit 1
    fi
    "$PY" -I -B -m pip install --quiet --no-cache-dir --no-compile --disable-pip-version-check \
        --target "$tmp/zstd" "zstandard==0.26.0"
    rm -rf "$PBS_LICENSES"
    mkdir -p "$PBS_LICENSES"
    "$PY" -I -B - "$tmp/zstd" "$tmp/full.tar.zst" "$PBS_LICENSES" <<'EOF2'
import sys, tarfile
from pathlib import Path
lib, archive, dest = sys.argv[1], sys.argv[2], Path(sys.argv[3])
sys.path.insert(0, lib)
import zstandard
with open(archive, "rb") as f, zstandard.ZstdDecompressor().stream_reader(f) as stream, \
        tarfile.open(fileobj=stream, mode="r|") as tar:
    for member in tar:
        if member.isfile() and (member.name == "python/PYTHON.json"
                                or member.name.startswith("python/licenses/")):
            (dest / Path(member.name).name).write_bytes(tar.extractfile(member).read())
EOF2
    rm -rf "$tmp"
    touch "$PBS_LICENSES/.complete"
fi
# Only the texts of what this build links in (PYTHON.json lists them; the archive also has
# texts for libraries other platforms' builds use).
mkdir -p "$OUT/Python"
/usr/bin/python3 -I - "$PBS_LICENSES" "$OUT/Python" <<'EOF2'
import json, shutil, sys
from pathlib import Path
src, dest = Path(sys.argv[1]), Path(sys.argv[2])
info = json.loads((src / "PYTHON.json").read_text())
paths = {info["license_path"]}
def walk(node):
    if isinstance(node, dict):
        for key, value in node.items():
            if key == "license_paths" and isinstance(value, list):
                paths.update(value)
            else:
                walk(value)
    elif isinstance(node, list):
        for value in node:
            walk(value)
walk(info)
for path in sorted(paths):
    shutil.copyfile(src / Path(path).name, dest / Path(path).name)
EOF2

# --- ComfyUI and the Kandinsky ImageSR nodes
KSR="$STAGE/ComfyUI/custom_nodes/ComfyUI-KandinskySR"
mkdir -p "$OUT/ComfyUI" "$OUT/ComfyUI-KandinskySR"
cp "$STAGE/ComfyUI/LICENSE" "$OUT/ComfyUI/LICENSE"
cp "$KSR/LICENSE" "$KSR/LICENSE-MIT" "$KSR/NOTICE" "$OUT/ComfyUI-KandinskySR/"
KSR_VERSION="$(sed -nE 's/^version = "(.*)"/\1/p' "$KSR/pyproject.toml")"
INT8="$STAGE/ComfyUI/custom_nodes/ComfyUI-AppleSilicon-int8-Fast"
mkdir -p "$OUT/ComfyUI-AppleSilicon-int8-Fast"
cp "$INT8/LICENSE" "$OUT/ComfyUI-AppleSilicon-int8-Fast/LICENSE"
INT8_VERSION="$(sed -nE 's/^version = "(.*)"/\1/p' "$INT8/pyproject.toml")"

# --- Python packages (written by the engine's own Python, which knows what is installed)
packages="$("$PY" -I -B scripts/collect_licenses.py "$OUT" ThirdPartyLicenses \
    ThirdPartyLicenses/Apache-2.0.txt "$STAGE/ComfyUI/LICENSE")"

COMFY_VERSION="$(sed -nE 's/^__version__ = "(.*)"/\1/p' "$STAGE/ComfyUI/comfyui_version.py")"
python_libs="$(cd "$OUT/Python" && ls LICENSE.* | sed -E 's/^LICENSE\.(.*)\.txt$/\1/' | grep -v '^cpython$' | paste -sd ',' - | sed 's/,/, /g' | fold -s -w 90 | sed 's/^/    /')"

{
cat <<EOF
Kandinsky Upscaler: third-party notices
=======================================

The app's own code is under the MIT License (Contents/Resources/LICENSE). It bundles the parts
below, each under its own licence. Every licence text is in this folder (Contents/Resources/Licenses).

The model files (Kandinsky ImageSR 2.0, MIT, by Kandinsky Lab; the FLUX.1 VAE, Apache-2.0, by
Black Forest Labs) are not part of the app; they are downloaded separately.


ENGINE

ComfyUI $COMFY_VERSION  (GPL-3.0)
    Source: ${COMFY_REPO%.git}/tree/$COMFY_COMMIT
    Its source is also in the app, unchanged (without its tests): Contents/Resources/Engine/ComfyUI
    Licence text: Licenses/ComfyUI/LICENSE

ComfyUI-KandinskySR $KSR_VERSION  (GPL-3.0, with MIT parts from Kandinsky Lab's code)
    Source: ${KSR_REPO%.git}/tree/$KSR_COMMIT
    Its source is also in the app, unchanged (without its tests, tools, examples and README
    media): Contents/Resources/Engine/ComfyUI/custom_nodes/ComfyUI-KandinskySR
    Licence texts: Licenses/ComfyUI-KandinskySR/ (LICENSE, LICENSE-MIT, NOTICE)

ComfyUI-AppleSilicon-int8-Fast $INT8_VERSION  (MIT)
    Source: ${INT8_REPO%.git}/tree/$INT8_COMMIT
    Licence text: Licenses/ComfyUI-AppleSilicon-int8-Fast/LICENSE

KandinskyUpscalerApp (the app's own ComfyUI add-on)  (MIT, the app's licence)
    Contents/Resources/Engine/ComfyUI/custom_nodes/KandinskyUpscalerApp

Python $PY_FULL  (PSF License), built by python-build-standalone $PBS_TAG
    Source: https://github.com/astral-sh/python-build-standalone/releases/tag/$PBS_TAG
    Licence texts: Licenses/Python/LICENSE.cpython.txt, and Licenses/Python/LICENSE.<name>.txt
    for the libraries built into it:
$python_libs


GPL-3.0 PARTS

ComfyUI, ComfyUI-KandinskySR, comfyui-frontend-package and comfyui-embedded-docs are under the
GNU General Public License, version 3 (Licenses/ComfyUI/LICENSE). Their source is at the addresses
listed for them. ComfyUI's and ComfyUI-KandinskySR's are also in the app, unchanged; the two
packages are included as installed from PyPI, unchanged.


EOF
echo "$packages"
} > "$OUT/THIRD-PARTY-NOTICES.txt"

echo "==> Licence texts collected: $(find "$OUT" -type f | wc -l | tr -d ' ') files"
