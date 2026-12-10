#!/usr/bin/env python3
"""Write the container snapshot of the slim image (Dockerfile.slim, final stage).

    make_snapshot.py <conda image snapshot> <output>

The agent's check_environment tool answers "is X installed, which version, in
which env" from data/environment/container_snapshot.md. That file describes the
conda image and is bind-mounted from the host, the same for every image. The
slim image differs — no conda, four envs under six names, other Python versions,
no docling — so it ships its own snapshot and names it in
IMAGENTJ_CONTAINER_SNAPSHOT.

The curated parts of the conda snapshot (alias rows, notes, the Fiji tables'
selection of jars) are kept; everything that can be read off this image is:
package tables, Python versions, Java, the Fiji jar versions. Nothing here is
typed in by hand, so the snapshot cannot drift from the image it is baked into.

Standard library only; run with any Python of the image.
"""
from __future__ import annotations

import datetime
import importlib.metadata
import json
import re
import subprocess
import sys
from pathlib import Path

ENVS = Path("/opt/uv/envs")
FIJI = Path("/opt/Fiji.app")
MODELS = Path("/opt/models")


def packages(env: str) -> dict[str, str]:
    """Installed distributions of an env: name -> version."""
    site = next((ENVS / env / "lib").glob("python3.*/site-packages"))
    found = {}
    for dist in importlib.metadata.distributions(path=[str(site)]):
        name = dist.metadata["Name"]
        if name:
            found[name] = dist.version
    return dict(sorted(found.items(), key=lambda kv: kv[0].lower()))


def python_version(env: str) -> str:
    out = subprocess.run([str(ENVS / env / "bin/python"), "-c",
                          "import sys; print('.'.join(map(str, sys.version_info[:3])))"],
                         capture_output=True, text=True, check=True)
    return out.stdout.strip()


def table(rows: dict[str, str], only: list[str] | None = None) -> str:
    lower = {k.lower().replace("_", "-"): (k, v) for k, v in rows.items()}
    if only is not None:
        picked = [lower[n.lower().replace("_", "-")] for n in only if n.lower().replace("_", "-") in lower]
    else:
        picked = list(rows.items())
    return "\n".join(["| Package | Version |", "|---------|---------|"]
                     + [f"| {k} | {v} |" for k, v in picked])


def split_sections(text: str) -> list[tuple[str, str]]:
    """[(heading line or '', body)] split at '## ' headings, order kept."""
    parts, heading, body = [], "", []
    for line in text.splitlines():
        if line.startswith("## "):
            parts.append((heading, "\n".join(body)))
            heading, body = line, []
        else:
            body.append(line)
    parts.append((heading, "\n".join(body)))
    return parts


def set_row(body: str, key: str, value: str) -> str:
    """Replace the value cell of the table row whose first cell contains `key`; append if absent."""
    out, done = [], False
    for line in body.splitlines():
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if line.lstrip().startswith("|") and len(cells) >= 2 and key in cells[0] and not done:
            out.append(f"| {cells[0]} | {value} |")
            done = True
        else:
            out.append(line)
    if not done:
        out = add_row(out, f"| **{key}** | {value} |")
    return "\n".join(out)


def add_row(lines: list[str], row: str) -> list[str]:
    """Insert `row` after the last table row."""
    last = max((i for i, l in enumerate(lines) if l.lstrip().startswith("|")), default=len(lines) - 1)
    return lines[:last + 1] + [row] + lines[last + 1:]


def jar_versions() -> dict[str, str]:
    """Fiji jar base name -> version, read from the file names in plugins/ and jars/."""
    found = {}
    for jar in list((FIJI / "plugins").rglob("*.jar")) + list((FIJI / "jars").rglob("*.jar")):
        m = re.match(r"^(.*?)-(\d[\w.+-]*)\.jar$", jar.name)
        # jogl-all-2.6.0.jar next to jogl-all-2.6.0-natives-linux-amd64.jar: keep the plain one
        if m and len(m.group(2)) < len(found.get(m.group(1), "x" * 99)):
            found[m.group(1)] = m.group(2)
    return found


def refresh_jar_table(body: str, jars: dict[str, str]) -> str:
    out = []
    for line in body.splitlines():
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if line.lstrip().startswith("|") and len(cells) == 2 and cells[0] in jars:
            line = f"| {cells[0]} | {jars[cells[0]]} |"
        out.append(line)
    return "\n".join(out)


def main(src: str, dst: str) -> None:
    today = datetime.date.today().isoformat()
    py = {env: python_version(env) for env in ("main", "napari-mcp", "cellpose", "stardist")}
    pk = {env: packages(env) for env in py}
    torch = pk["napari-mcp"].get("torch", "?")
    gpu = "+cu" in torch
    java = subprocess.run(["/opt/java/bin/java", "-version"], capture_output=True, text=True).stderr.splitlines()[0]
    novnc = json.loads(Path("/usr/share/novnc/package.json").read_text())["version"]
    cp_models = sorted(p.name for p in (MODELS / "cellpose").iterdir() if not p.name.startswith("size_"))
    ms_models = sorted(p.name for p in (MODELS / "micro_sam").iterdir() if not p.name.endswith("_decoder"))
    jars = jar_versions()

    out = [f"# Container Snapshot — slim image (Dockerfile.slim), generated at build {today}", ""]
    for heading, body in split_sections(Path(src).read_text(encoding="utf-8")):
        title = heading[3:].strip()
        if not heading:
            continue                        # the conda snapshot's title line
        if title.startswith("Cellpose aliases"):
            body = re.sub(r"(env `cellpose4` \()Python 3\.\d+", rf"\g<1>Python {py['napari-mcp'].rsplit('.', 1)[0]}", body)
            body = re.sub(r"(env `cellpose` \()Python 3\.\d+", rf"\g<1>Python {py['cellpose'].rsplit('.', 1)[0]}", body)
            body = re.sub(
                r"Weights are baked into the image \(`~/\.cellpose/models`\); no download needed\.",
                "Baked into the image (`~/.cellpose/models`, no download needed): "
                + ", ".join(f"`{m}`" for m in cp_models)
                + ". `nuclei` = `nucleitorch_0`, `cyto2` = `cyto2torch_0`, `cyto` = `cytotorch_0`. Any other "
                  "Cellpose model (`transformer_cp3`, `neurips_*`, `CP`, `CPx`, `TN1-3`, `LC1-4`) downloads on first use.",
                body)
            body = "\n".join(add_row(body.splitlines(), (
                "| env `cellpose4` = env `brainglobe` = env `napari-mcp` | one virtualenv under three names "
                f"(Python {py['napari-mcp']}) | Cellpose-SAM, BrainGlobe, micro_sam and napari share it; "
                "use whichever name the task is about. |")))
        elif title.startswith("System / runtime"):
            body = set_row(body, "Java", f"{java} — the JDK bundled with Fiji")
            body = set_row(body, "JAVA\\_HOME", "`/opt/java` (symlink into `/opt/Fiji.app/java/...`)")
            body = set_row(body, "conda", "NOT installed. The Python envs are uv virtualenvs under `/opt/uv/envs`, "
                           "also reachable as `/opt/conda/envs/<name>`. `conda` and `micromamba` are shims that "
                           "support only `run` and `env list` (for TrackMate). There is no `pip` in the envs: "
                           "packages cannot be added at runtime.")
            body = set_row(body, "CUDA", f"torch {torch} in envs `napari-mcp` and `cellpose`; "
                           + ("TensorFlow with CUDA 12.2 in env `stardist`" if gpu else "this is the CPU image"))
            body = set_row(body, "noVNC", novnc)
            body = set_row(body, "websockify", pk["main"].get("websockify", "?"))
            mvn = subprocess.run(["/opt/maven/bin/mvn", "--version"], capture_output=True, text=True).stdout
            body = set_row(body, "Maven", (re.search(r"Apache Maven (\S+)", mvn) or [0, "?"])[1]
                           + " (`/opt/maven`); pyimagej resolves from the pre-seeded `~/.jgo` / `~/.m2` cache")
            body = set_row(body, "Base image", "debian:trixie-slim")
        elif title.startswith("Python environments"):
            alias_cp4 = ["cellpose", "segment-anything", "torch", "torchvision", "numpy", "scipy",
                         "scikit-image", "tifffile", "opencv-python-headless", "fastremap", "roifile", "pandas"]
            alias_bg = ["brainglobe-atlasapi", "brainglobe-utils", "brainglobe-space", "brainglobe-segmentation",
                        "brainglobe-napari-io", "brainreg", "napari", "numpy", "scipy", "scikit-image",
                        "tifffile", "pandas", "dask", "nibabel"]
            body = "\n".join([
                "",
                "Generated at image build from the installed packages; versions are pinned in",
                "`docker/requirements/*.txt`. The envs are uv virtualenvs: no conda, no pip.",
                "Six env names, four envs — `cellpose4` and `brainglobe` are the `napari-mcp` env.",
                "",
                f"### Main conda env (`local_imagent_J`, `main`) — Python {py['main']}",
                "",
                "NOT installed: docling (PDF layout parsing). PDFs are read with pymupdf / pymupdf4llm.",
                "",
                table(pk["main"]),
                "",
                f"### conda env `stardist` — Python {py['stardist']}",
                "",
                "TensorFlow + CSBDeep (CARE, N2V) + StarDist. TrackMate-StarDist runs here.",
                "",
                table(pk["stardist"]),
                "",
                f"### conda env `cellpose4` — Python {py['napari-mcp']} (the same env as `napari-mcp`)",
                "",
                "Cellpose 4 / Cellpose-SAM (`cpsam`, weights baked in). Main packages:",
                "",
                table(pk["napari-mcp"], alias_cp4),
                "",
                f"### conda env `cellpose` — Python {py['cellpose']}",
                "",
                "Cellpose 3 and Omnipose.",
                "",
                table(pk["cellpose"]),
                "",
                f"### conda env `napari-mcp` — Python {py['napari-mcp']} (micro_sam + in-container napari MCP viewer)",
                "",
                "Baked micro_sam checkpoints, each with its AIS decoder, no download needed: "
                + ", ".join(f"`{m}`" for m in ms_models) + ". Hosts",
                "`micro_sam` (\"Segment Anything for Microscopy\") for both the interactive napari viewer",
                "(backend `napari`, driven via `mcp__napari_mcp__*`) and the headless batch route",
                "(`# imagentj-env: napari-mcp`). Also holds Cellpose 4 (env name `cellpose4`) and BrainGlobe",
                "(env name `brainglobe`)." + (" torch is a CUDA build, so micro_sam uses the GPU." if gpu else ""),
                "",
                table(pk["napari-mcp"]),
                "",
                f"### conda env `brainglobe` — Python {py['napari-mcp']} (whole-brain registration and atlases; the same env as `napari-mcp`)",
                "",
                "Selected with `# imagentj-env: brainglobe` from python_data_analyst. Holds the BrainGlobe",
                "stack for atlas-based work — registering a sample brain to a reference atlas and querying",
                "anatomical regions. Atlases download on first use into `~/.brainglobe`. Main packages:",
                "",
                table(pk["napari-mcp"], alias_bg),
                "",
                "---",
                "",
            ])
        elif title.startswith(("Fiji plugins", "Key Fiji jars")):
            body = refresh_jar_table(body, jars)
        out += [heading, "", body.strip("\n"), ""]
    Path(dst).parent.mkdir(parents=True, exist_ok=True)
    Path(dst).write_text("\n".join(out).rstrip() + "\n", encoding="utf-8")
    print(f"[snapshot] {dst}: {sum(len(v) for v in pk.values())} package rows, {len(jars)} Fiji jars read")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
