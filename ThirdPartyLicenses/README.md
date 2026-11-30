# Licence texts the bundled packages leave out

A few Python packages in the engine ship as wheels without their licence text. These are the texts
from each project's own repository, copied into the app by `scripts/collect_licenses.py`:

| File | Package(s) | Licence | Taken from |
|---|---|---|---|
| `spandrel.txt` | spandrel | MIT | https://github.com/chaiNNer-org/spandrel/blob/main/LICENSE |
| `trampoline.txt` | trampoline | MIT | https://gitlab.com/ferreum/trampoline/-/blob/master/LICENSE |
| `pyopengl.txt` | PyOpenGL | BSD-3-Clause | https://github.com/mcfletch/pyopengl/blob/master/license.txt |
| `mtlflashattn.txt` | mtlflashattn | MIT | its README and package metadata say MIT; the project has no licence file, so this is the standard MIT text with its author |
| `comfyui-workflow-templates.txt` | comfyui-workflow-templates-* | MIT | https://github.com/Comfy-Org/workflow_templates/blob/main/LICENSE |

Packages under Apache-2.0 or GPL-3.0 without a text get the standard text, taken from the engine
itself (ComfyUI-KSR-Unofficial's `LICENSE-APACHE-2.0`, ComfyUI's `LICENSE`). A package added later
that ships no text and has no entry here stops the build, so it can be added.
