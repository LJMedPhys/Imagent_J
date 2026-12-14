# Agentic-J

An AI-powered agent for microscopy image analysis. Agentic-J runs ImageJ inside a container together with an LLM-driven chat panel that can plan analyses, write and execute Groovy macros, install plugins, and report results.

## Quick start: from Docker Hub (no Git, no build)

Everything Agentic-J needs (Fiji with its plugins, the deep-learning models, the knowledge base) is inside the published image. You need:

- **Docker**: [Docker Desktop](https://www.docker.com/products/docker-desktop/) on macOS and Windows, Docker Engine on Linux
- **~12 GB of RAM** for Docker, and **15 GB** (CPU image) or **25 GB** (GPU image) of free disk
- An **OpenAI or OpenRouter API key**

**1. Pick your image.** The GPU images need an NVIDIA graphics card. The driver version is shown at the top of the output of `nvidia-smi` ("Driver Version").

| Your computer | Image |
|---------------|-------|
| Mac (Apple Silicon or Intel), or any computer without an NVIDIA GPU | `mmvlab/agentic_j:0.4.0-cpu` |
| NVIDIA GPU, driver 570 or newer | `mmvlab/agentic_j:0.4.0-cu128` |
| NVIDIA GPU, driver 560 to 569 | `mmvlab/agentic_j:0.4.0-cu126` |

**2. Create a folder for your images and start Agentic-J**, as described for your system below. Copy the commands as they are; only the image name changes for a GPU.

<details>
<summary><b>macOS</b> (Apple Silicon and Intel)</summary>

1. Install and open [Docker Desktop](https://www.docker.com/products/docker-desktop/). In *Settings → Resources*, give it at least **12 GB of memory**, then *Apply & restart*.
2. Open the *Terminal* app and run:

   ```bash
   mkdir -p ~/AgenticJ
   docker run -d --name agentic-j -p 127.0.0.1:6080:6080 --shm-size 2g \
     -v agentic-j-home:/home/imagentj \
     -v agentic-j-kb:/app/qdrant_data \
     -v ~/AgenticJ:/data -v ~/AgenticJ:/app/data \
     mmvlab/agentic_j:0.4.0-cpu
   ```

   The first start downloads about 6 GB. On Apple Silicon, Docker picks the arm64 build of the image by itself. There is no GPU image for Macs.

Your folder is `AgenticJ` in your home folder (in Finder: *Go → Home*).

</details>

<details>
<summary><b>Windows</b> (10 and 11)</summary>

1. Install and open [Docker Desktop](https://www.docker.com/products/docker-desktop/) and keep its default, the WSL 2 backend. Docker then gets half of the PC's memory; on a PC with 16 GB or less, raise it to at least 12 GB with a file `%UserProfile%\.wslconfig` containing

   ```ini
   [wsl2]
   memory=12GB
   ```

   and restart Docker Desktop.
2. Open *PowerShell* and run:

   ```powershell
   New-Item -ItemType Directory -Force "$HOME\AgenticJ" | Out-Null
   docker run -d --name agentic-j -p 127.0.0.1:6080:6080 --shm-size 2g `
     -v agentic-j-home:/home/imagentj `
     -v agentic-j-kb:/app/qdrant_data `
     -v "$HOME\AgenticJ:/data" -v "$HOME\AgenticJ:/app/data" `
     mmvlab/agentic_j:0.4.0-cpu
   ```

   **With an NVIDIA GPU:** install the current NVIDIA driver for Windows (nothing else, no CUDA), add `--gpus all` after `--shm-size 2g`, and use the `cu128` or `cu126` image from the table.

Your folder is `C:\Users\<your name>\AgenticJ`.

</details>

<details>
<summary><b>Linux</b> (desktop or server)</summary>

1. Install [Docker Engine](https://docs.docker.com/engine/install/) and let your user run it: `sudo usermod -aG docker $USER`, then log out and in again.
2. Create the folder **before** the first start and make it writable for Agentic-J. It runs as user id 1000 inside the container; unless that is your own user id (`id -u`), it cannot write to your folder otherwise:

   ```bash
   mkdir -p ~/AgenticJ && chmod a+rwx ~/AgenticJ
   ```

   Files Agentic-J writes there belong to user id 1000 (on some machines shown with another user's name), and are writable for you as well.
3. Start it:

   ```bash
   docker run -d --name agentic-j -p 127.0.0.1:6080:6080 --shm-size 2g \
     -v agentic-j-home:/home/imagentj \
     -v agentic-j-kb:/app/qdrant_data \
     -v ~/AgenticJ:/data -v ~/AgenticJ:/app/data \
     mmvlab/agentic_j:0.4.0-cpu
   ```

**With an NVIDIA GPU:** the host needs the NVIDIA driver and the [NVIDIA Container Toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/install-guide.html), no CUDA. Add `--gpus all` after `--shm-size 2g` (or `--gpus device=0` for one GPU of a shared machine) and use the `cu128` or `cu126` image. Check that the GPU is seen:

```bash
docker exec agentic-j /opt/conda/envs/cellpose/bin/python -c "import torch; print(torch.cuda.is_available())"   # True
```

**On a remote server**, keep the port bound to `127.0.0.1` as above and open it through SSH from your own computer: `ssh -L 6080:localhost:6080 you@server`, then use the address below on your computer. If another Agentic-J already uses port 6080 on the server, use e.g. `-p 127.0.0.1:6081:6080` (and `6081` in the SSH command and the address).

</details>

**3. Open <http://localhost:6080/vnc.html?autoconnect=true&resize=scale>** in your browser (click *Connect* if a button shows). The first time, a setup window asks for your API key; it is stored with Agentic-J and not asked again. Then Fiji and the Agentic-J chat window appear. The first start takes a minute or two.

**4. Work with your images.** Put them into your `AgenticJ` folder. Inside Agentic-J the folder is `/data`: tell the assistant e.g. *"segment the nuclei in /data/experiment1/image01.tif"*. Results, scripts and reports are saved to `AgenticJ/projects/<project name>/`, the chat history to `AgenticJ/chats/`.

<details>
<summary><b>Stop, start again, update, remove</b></summary>

| To | Run |
|----|-----|
| stop Agentic-J | `docker stop agentic-j` |
| start it again (same settings, key and chats) | `docker start agentic-j` |
| see what it is doing | `docker logs -f agentic-j` |
| update to a new image | `docker pull mmvlab/agentic_j:0.4.0-cpu`, then `docker rm -f agentic-j`, then the same `docker run` command as the first time |
| remove it completely | `docker rm -f agentic-j`, `docker volume rm agentic-j-home agentic-j-kb`, `docker rmi mmvlab/agentic_j:0.4.0-cpu` |

Use your image name in place of `0.4.0-cpu`. Updating keeps your API key and the knowledge base (they are in the two `agentic-j-…` volumes) and of course your folder. Fiji plugins that the assistant installed during a session are not kept by an update.

</details>

<details>
<summary><b>Troubleshooting</b></summary>

- **The browser cannot connect.** Check that it is running: `docker ps -a --filter name=agentic-j`. If its status is *Exited*, `docker logs agentic-j` says why.
- **"Agentic-J cannot write to its data folder"** in the log (Linux): run `chmod a+rwx ~/AgenticJ` (the message shows the exact command), then `docker start agentic-j`. If the folder belongs to root, Docker created it because it did not exist yet; the message shows how to fix that too.
- **"port is already allocated"**: something else uses port 6080. Remove the container (`docker rm -f agentic-j`) and start it with `-p 127.0.0.1:6081:6080`, then open `localhost:6081`.
- **"The container name "/agentic-j" is already in use"**: it exists already; use `docker start agentic-j`, or remove it first to start it with other options.
- **It closes or restarts during a large analysis**: Docker has too little memory; give it more (macOS: Docker Desktop settings; Windows: `.wslconfig` above).
- **The assistant does not find an image**: refer to it with its path under `/data`, and check that it is in your `AgenticJ` folder (not a subfolder you did not name).

</details>

<details>
<summary><b>What the options of the command mean</b></summary>

| Option | Meaning |
|--------|---------|
| `-d --name agentic-j` | run in the background, under the name `agentic-j` |
| `-p 127.0.0.1:6080:6080` | make the virtual desktop reachable at port 6080, from this computer only (it has no password) |
| `--shm-size 2g` | shared memory for Fiji and the deep-learning tools |
| `-v agentic-j-home:/home/imagentj` | keeps your API key, settings and downloaded models across restarts and updates |
| `-v agentic-j-kb:/app/qdrant_data` | the knowledge base the assistant searches; filled from the image at the first start |
| `-v ~/AgenticJ:/data -v ~/AgenticJ:/app/data` | your folder: images are read from `/data`, results written to `/app/data` |
| `--gpus all` | hand the NVIDIA GPUs to Agentic-J (GPU images only) |

Agentic-J takes half of the memory it can see for Fiji. To limit it on a shared machine, add e.g. `--memory 16g`.

</details>

## Quick start from the source repository (Docker Compose)

For development, or to change the configuration and code of a running installation. Users who just want to run Agentic-J do not need this; see above.

Prerequisites:

- [Docker Desktop](https://www.docker.com/products/docker-desktop/) (or Docker Engine + Compose on Linux)
- [Git](https://git-scm.com/downloads) **and** [Git LFS](https://git-lfs.com/) — the RAG vector database (`qdrant_data/**/storage.sqlite`) is stored via Git LFS, so a plain clone without LFS will give you stub files. The uv images (`Dockerfile.uv`, the Docker Hub images) carry the database and replace such stubs at start; the conda image built by `docker compose up` needs the real files.
- ~12 GB RAM and ~30 GB free disk
- An OpenAI **or** OpenRouter API key

> The optional VLM Judge uses `google/gemini-3.5-flash` when
> `OPEN_ROUTER_API_KEY` is set (including when both keys are present). OpenAI-only
> setups use `gpt-5.6-luna` with high reasoning through the Responses API.

Steps:

```bash
# 1. One-time: enable Git LFS for your user (skip if already done)
git lfs install

# 2. Clone the repository (LFS files download automatically)
git clone https://github.com/MMV-Lab/Agentic-J.git Agentic-J
cd Agentic-J

# If you cloned BEFORE running `git lfs install`, hydrate the LFS files now:
# git lfs pull

# 3. Configure credentials
cp .env.template .env
# edit .env and fill in OPENAI_API_KEY or OPEN_ROUTER_API_KEY

# 4. Start the container
docker compose up
```

Then open <http://localhost:6080/vnc.html> in your browser. Fiji and the Agentic-J chat panel run inside the virtual desktop.

If no API key is set in `.env`, a setup wizard appears in the browser before Fiji launches.

Place images you want to analyse in [`./data/`](data/) — the agent sees them at `/app/data` inside the container.

> **Verifying LFS worked:** after cloning, check that `qdrant_data/collection/BioimageAnalysisDocs/storage.sqlite` is several MB, not a ~130-byte text file starting with `version https://git-lfs.github.com/...`. If it's a stub, run `git lfs install && git lfs pull`.

## GPU support (optional)

By default the container runs on **CPU** (`docker compose up`). On an NVIDIA GPU host you can run the GPU build, which accelerates the deep-learning segmentation steps — **Cellpose** (v3 + Cellpose-SAM, PyTorch) and **StarDist** (TensorFlow).

Requirements:

- NVIDIA GPU + driver **560+** (for the default CUDA 12.6 build; `560+` for `cu126`, `570+` for `cu128`)
- [nvidia-container-toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/install-guide.html)
- **CDI enabled** in Docker (Docker 25+). Verify:

  ```bash
  docker info | grep -iA2 'CDI spec'   # must list the CDI spec directories
  nvidia-ctk cdi list                   # must list nvidia.com/gpu=all, =0, ...
  ```

  If those are empty, enable CDI once (needs host admin):

  ```bash
  sudo nvidia-ctk cdi generate --output=/etc/cdi/nvidia.yaml
  # add   "features": { "cdi": true }   to /etc/docker/daemon.json
  sudo systemctl restart docker
  ```

**1. Set the build parameters.** Two build args in the [`Dockerfile`](Dockerfile) control the image — both **default to a CPU build**:

- **`USE_GPU`** — `false` (default) installs CPU PyTorch/TensorFlow; `true` installs CUDA PyTorch + `tensorflow[and-cuda]`.
- **`CUDA_TAG`** — the PyTorch CUDA wheel index. `cu126` (default) targets driver **560+**; `cu128` targets driver **570+** (newest CUDA / RTX 50xx).

`docker-compose.gpu.yml` already sets `USE_GPU=true` (and `CUDA_TAG=cu126`) for you. To pick a different CUDA build, export `CUDA_TAG` before building:

```bash
export CUDA_TAG=cu128     # optional; default is cu126
```

> **Older drivers (< 560).** `torch==2.11.0` wheels are published **only** for `cu126` and `cu128`. To target a lower tag (`cu121`/`cu124`), setting `CUDA_TAG` is not enough — you must also lower the pinned `torch==2.11.0` and `torchvision==0.26.0` strings in the [`Dockerfile`](Dockerfile) to a release that exists for that tag (e.g. `torch==2.6.0` for `cu124`), or the build fails with `No matching distribution found for torch==2.11.0`.

**2. Build and start** with the `docker-compose.gpu.yml` override:

```bash
# First time: build the GPU image (~30–60 min; downloads CUDA torch + tensorflow[and-cuda])
docker compose -f docker-compose.yml -f docker-compose.gpu.yml build

# Start
docker compose -f docker-compose.yml -f docker-compose.gpu.yml up -d
```

(To build the GPU image without the override, pass the args directly: `docker compose build --build-arg USE_GPU=true --build-arg CUDA_TAG=cu126`.)

**3. Verify** the GPU is active inside the container:

```bash
docker compose -f docker-compose.yml -f docker-compose.gpu.yml exec imagentj \
  /opt/conda/envs/cellpose/bin/python -c "import torch; print(torch.cuda.is_available())"   # -> True
```

## The uv image and the start script (optional)

[`Dockerfile.uv`](Dockerfile.uv) builds the same application with uv instead of conda, at roughly a third of the size: about 12 GB instead of 34 GB for the CPU image, and about 21 GB instead of 58 GB for the GPU image. It uses the same compose files, entrypoint, skills and source tree.

The image comes in three variants, and the start script picks the one that fits the machine:

| Variant | Chosen when |
|---------|-------------|
| `cpu` | no NVIDIA GPU, or Docker cannot pass one to a container (CDI not enabled, see "GPU support" above); always on arm64 |
| `cu128` | NVIDIA driver 570 or newer and GPUs from RTX 20xx / T4 up to RTX 50xx / B300 |
| `cu126` | NVIDIA driver 560 or newer and GPUs from GTX 9xx up to RTX 40xx / H100 |

```bash
./start.sh              # Linux, WSL2, macOS: detect, get the image, start
./start.sh --dry-run    # only show which variant would be used, and why
./start.sh down         # any other docker compose command
```

```powershell
.\start.ps1             # Windows; same options as -DryRun, -Variant, -Update
```

The host needs no CUDA installation: every image carries its own CUDA runtime. Only the driver version and the GPU generation have to fit, which is what the script checks. `--variant cpu|cu126|cu128` overrides the choice.

By default the script pulls the published image `mmvlab/agentic_j:<version>-<variant>` from Docker Hub when it is not on the machine yet. To build it yourself from `Dockerfile.uv` instead (for development, or for a version that is not published), give a local image name: `IMAGENTJ_REPO=agenticj ./start.sh`.

Without the script, the same image is selected by hand:

```bash
# CPU
IMAGENTJ_DOCKERFILE=Dockerfile.uv IMAGENTJ_IMAGE=agenticj:0.4.0-cpu docker compose up --build

# GPU
IMAGENTJ_DOCKERFILE=Dockerfile.uv IMAGENTJ_IMAGE=agenticj:0.4.0-cu128 CUDA_TAG=cu128 \
  docker compose -f docker-compose.yml -f docker-compose.gpu.yml up --build
```

Use a fresh compose project (or `docker compose down -v` first) when switching an existing installation: the `fiji_jars`, `fiji_plugins` and `imagentj_home` volumes otherwise keep the files of the previous image.

What is in it:

| Kept | Where |
|------|-------|
| Fiji with the StarDist, CSBDeep, DeepImageJ, TrackMate and CLIJ2 plugins | `/opt/Fiji.app` |
| micro_sam (`vit_t_lm`, `vit_t_em_organelles`, `vit_b_lm`), Cellpose-SAM, BrainGlobe, napari | env `napari-mcp` (also reachable as `cellpose4` and `brainglobe`) |
| Cellpose 3 and Omnipose | env `cellpose` |
| StarDist and CSBDeep (TensorFlow 2.15) | env `stardist` |

What differs from the conda image:

- **No conda, pip or micromamba inside the container.** The environments are uv virtual environments under the usual `/opt/conda/envs/<name>` paths, installed from the lock files in [`docker/requirements/`](docker/requirements/). `conda run -n <env>`, `conda activate <env>` and `micromamba run -n <env>` work; `conda install` and `conda create` do not. To add a package, add it to the matching `.in` file, run `docker/requirements/compile.sh` and rebuild.
- **No docling.** Reading PDFs in a chat (PyMuPDF) is unaffected. Only re-ingesting documents into the RAG database (`src/imagentj/rag/loaders.py`) needs docling, in a separate environment.
- **Model weights are checked at build time.** Every file in [`docker/models.txt`](docker/models.txt) is pinned by sha256 and has a mirror, so a model host that is down does not fail the build or postpone the download to first use. Cellpose models that are not in that list are downloaded when first used.
- **arm64 has the CPU image only.** `0.4.0-cpu` is built and smoke-tested on x86-64 and on arm64 (Apple Silicon); the GPU variants are x86-64. On arm64 the versions are the same, a few packages without an arm64 wheel are compiled during the build, and NiftyReg (for brainreg, whose wheel carries x86-64 binaries only) is built from source.

Check a built image (runs without network access; exit code is the number of failed checks):

```bash
docker/smoke_test.sh agenticj:0.4.0-cpu
docker/smoke_test.sh agenticj:0.4.0-cu128 --device nvidia.com/gpu=0
```

## Documentation

The full user guide lives in [`user_guide/`](user_guide/):

| Guide | Contents |
|-------|----------|
| [01 Getting started](user_guide/01_getting_started.md) | What you need, the `.env` file, starting Agentic-J, using a GPU |
| [02 The interface](user_guide/02_interface_and_agents.md) | Chat window, modes, helpers, plugins, settings |
| [03 Writing good requests](user_guide/03_prompting.md) | What to tell the assistant, examples, tips |
| [04 Your files, chats and reports](user_guide/04_data_history_and_reports.md) | Where results are saved, chat history, cost and issue reports |
| [05 Security and privacy](user_guide/05_security.md) | What is sent to the AI provider, the Vision Judge, network access |
| [06 napari, segmentation and fine-tuning](user_guide/06_napari_and_fine_tuning.md) | napari, micro-sam, fine-tuning on your corrections, sorting objects |
| [07 Learning mode](user_guide/07_learning_mode.md) | Learning bioimage analysis with the built-in course |

## Project layout

- [`src/imagentj/`](src/imagentj/) — main Python package (agents, tools, RAG)
- [`skills/`](skills/) — per-plugin documentation packs the agent retrieves at runtime
- [`bundled_jars/`](bundled_jars/), [`bundled_cache/`](bundled_cache/) — JARs and a pre-warmed jgo/Maven cache used to build the image offline
- [`data/`](data/) — image data and per-run outputs (mounted into the container)
- [`models/`](models/) — Cellpose models (bind-mounted at runtime)

## Development (without Docker)

Running on the host is supported but not the recommended path. See [environment.yml](environment.yml) for the conda environment, set `FIJI_PATH` to your local Fiji install, and run `python gui_runner.py` (GUI) or `python run.py` (CLI).

## Reporting issues

Open an issue at <https://github.com/MMV-Lab/Agentic-J/issues/new>, or email `agentj.help@gmail.com`. The **Report Issue** button in the chat panel shows both.

## License

Apache License 2.0 — see [LICENSE](LICENSE) and [NOTICE](NOTICE).
Copyright © 2026 ISAS e.V.
