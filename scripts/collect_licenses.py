"""Copies the licence texts of every Python package in the engine into the app, and writes the
package part of the third-party notices.

Run with the engine's own Python (it lists the packages installed there):
    python3 -I -B collect_licenses.py <out dir> <ThirdPartyLicenses dir> <Apache-2.0 text> <GPL-3.0 text>

Writes <out dir>/python-packages/<name>-<version>/... and prints the notices for the packages.
Fails when a package ships no licence text and none is known for it.
"""
import importlib.metadata as metadata
import re
import shutil
import sys
from pathlib import Path

out, extra, apache, gpl = (Path(p) for p in sys.argv[1:5])

# A text this large is not copied; the notices point to it where it is in the engine.
MAX_COPY = 1_000_000
# Where the engine's site-packages is inside the app.
SITE_PACKAGES = "Contents/Resources/Engine/python/lib/python3.13/site-packages"

LICENSE_NAME = re.compile(r"^(LICEN[CS]E|COPYING|NOTICE|AUTHORS)", re.IGNORECASE)

# Packages whose wheel has no licence text: (licence, text file, source).
templates = ("MIT", extra / "comfyui-workflow-templates.txt", "https://github.com/Comfy-Org/workflow_templates")
KNOWN = {
    "spandrel": ("MIT", extra / "spandrel.txt", None),
    "trampoline": ("MIT", extra / "trampoline.txt", None),
    "pyopengl": ("BSD-3-Clause", extra / "pyopengl.txt", None),
    "mtlflashattn": ("MIT", extra / "mtlflashattn.txt", None),
    "sentencepiece": ("Apache-2.0", apache, None),
    "tokenizers": ("Apache-2.0", apache, None),
    "kernels": ("Apache-2.0", apache, "https://github.com/huggingface/kernels"),
    "comfyui-frontend-package": ("GPL-3.0", gpl, "https://github.com/Comfy-Org/ComfyUI_frontend"),
}
# Projects that state their licence but publish no text of it (see ThirdPartyLicenses/README.md).
NO_PROJECT_TEXT = {"mtlflashattn"}


def canonical(name):
    return re.sub(r"[-_.]+", "-", name).lower()


def known(name):
    if name.startswith("comfyui-workflow-templates-"):
        return templates
    return KNOWN.get(name)


def licence_label(md):
    if md.get("License-Expression"):
        return md["License-Expression"]
    text = (md.get("License") or "").strip()
    if text and "\n" not in text and len(text) <= 60:
        return text
    classifiers = [c.split("::")[-1].strip() for c in md.get_all("Classifier") or [] if c.startswith("License ::")]
    return ", ".join(classifiers) or None


def source_url(md):
    urls = {}
    for entry in md.get_all("Project-URL") or []:
        label, _, url = entry.partition(",")
        urls[label.strip().lower()] = url.strip()
    for key in ("source", "source code", "repository", "homepage", "home"):
        if key in urls:
            return urls[key]
    return md.get("Home-page") or next(iter(urls.values()), None)


notices = []
missing = []
dists = {canonical(d.metadata["Name"]): d for d in metadata.distributions()}
for name in sorted(dists):
    dist = dists[name]
    md = dist.metadata
    folder = f"{md['Name']}-{dist.version}"
    dest = out / "python-packages" / folder
    label = licence_label(md)
    source = source_url(md)

    copied = []
    in_place = []
    for file in dist.files or []:
        if file.suffix == ".pyc" or not LICENSE_NAME.match(file.name):
            continue
        if Path(dist.locate_file(file)).stat().st_size > MAX_COPY:
            in_place.append(f"{SITE_PACKAGES}/{file}")
            continue
        parts = file.parts
        # dist-info/licenses/<path> or dist-info/<file> keep the path below the dist-info folder.
        if parts[0].endswith(".dist-info"):
            parts = parts[2:] if len(parts) > 2 and parts[1] == "licenses" else parts[1:]
        target = dest.joinpath(*parts)
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(dist.locate_file(file), target)
        copied.append("/".join(parts))

    if not copied and not in_place:
        entry = known(name)
        if entry is None:
            missing.append(folder)
            continue
        label, text, url = entry
        source = url or source
        dest.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(text, dest / "LICENSE")
        if name in NO_PROJECT_TEXT:
            copied.append(f"LICENSE (the standard {label} text with its author; the project publishes none)")
        elif text.parent == extra:
            copied.append("LICENSE (from the project's repository; the package ships none)")
        else:
            copied.append(f"LICENSE (the standard {label} text; the package ships none)")

    lines = [f"{md['Name']} {dist.version}  ({label or 'see the licence text'})"]
    if source:
        lines.append(f"    Source: {source}")
    if copied:
        lines.append(f"    Licence texts: Licenses/python-packages/{folder}/")
        if len(copied) <= 4:
            lines.extend(f"        {c}" for c in copied)
        else:
            lines.append(f"        {len(copied)} files, including those of the code it bundles")
    lines.extend(f"    Licence text (large, kept where the package installed it): {p}" for p in in_place)
    notices.append("\n".join(lines))

if missing:
    sys.exit("These packages ship no licence text and none is known for them; add one to "
             "ThirdPartyLicenses/ and scripts/collect_licenses.py:\n  " + "\n  ".join(missing))

print(f"PYTHON PACKAGES ({len(notices)})\n")
print("\n\n".join(notices))
