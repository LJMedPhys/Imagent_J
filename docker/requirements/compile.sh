#!/bin/bash
# Re-pin the lock files Dockerfile.uv installs. Run after editing a *.in file:
#     docker/requirements/compile.sh            # re-resolve, keeping the upstream pins
#     docker/requirements/compile.sh --upgrade  # also move unpinned packages to latest
# Needs uv, or docker (then uv runs in its official image).
#
# Each lock is resolved under the matching constraints/<env>.txt — the frozen
# package set of the tested upstream (conda) image — so the uv image carries
# the same versions wherever both install a package.
#
# The locks are resolved for x86-64 Linux, the platform the image is built and
# tested on. An arm64 build installs the same *.in files with the lock as a
# constraint file instead (see Dockerfile.uv), so it gets the same versions
# plus whatever arm64 alone needs.
#
# torch / torchvision and their CUDA runtime wheels are stripped from the
# napari and cellpose locks: the Dockerfile installs torch.txt from the PyTorch
# index (CPU or CUDA) first, then the lock with --no-deps.
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(cd ../.. && pwd)"

if command -v uv >/dev/null 2>&1; then
    UV=(uv)
else
    UV=(docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp -e UV_CACHE_DIR=/tmp/uv-cache
        -v "$ROOT":"$ROOT" -w "$PWD" ghcr.io/astral-sh/uv:0.11-trixie uv)   # not the -slim tag: needs git
fi

# compile <env> <python> <upstream pin file> "<pins to ignore>" [uv args...]
#
# A few upstream pins cannot be used here and are left out by name:
#   scikit-misc      conda build reports 0.0.0, a version PyPI never published
#   mpmath           frozen next to conda's torch 2.10; torch 2.11 needs sympy 1.14 -> mpmath<1.4
#   python-dateutil  napari-mcp froze 4.0.0, but BrainGlobe (aiobotocore) needs <3;
#                    the upstream brainglobe env runs 2.9.0.post0
# If uv reports a new clash after an upstream re-freeze, add the pin it names.
compile() {
    local env="$1" py="$2" pins="$3" drop="$4"; shift 4
    local tmp; tmp="$(mktemp -p . ".pins-$env.XXXXXX")"
    grep -viE "^(${drop// /|})==" "$ROOT/constraints/$pins" > "$tmp"
    echo "[compile] $env.in -> $env.txt (python $py; upstream pins ignored: ${drop:-none})"
    "${UV[@]}" pip compile "$env.in" --python-version "$py" \
        --python-platform x86_64-manylinux_2_39 \
        --constraint "$tmp" --constraint torch.txt \
        --custom-compile-command "docker/requirements/compile.sh" \
        --output-file "$env.txt" --quiet "$@" || { rm -f "$tmp"; return 1; }
    rm -f "$tmp"
}

# Drop torch, torchvision and the CUDA wheels torch pulls on x86-64 Linux.
strip_torch() {
    awk '/^[A-Za-z0-9]/ { skip = ($0 ~ /^(torch|torchvision|triton|nvidia-[a-z0-9-]+|cuda-[a-z0-9-]+)(==|\[| )/) } !skip' \
        "$1" > "$1.tmp" && mv "$1.tmp" "$1"
}

compile main     3.13 local_imagent_J.txt "scikit-misc" "$@"
compile napari   3.12 napari-mcp.txt "mpmath python-dateutil" --override napari-overrides.txt "$@"
strip_torch napari.txt
compile cellpose 3.12 cellpose.txt "tifffile" --override cellpose-overrides.txt "$@"
strip_torch cellpose.txt
compile stardist 3.11 stardist.txt "NONE" "$@"
wc -l ./*.txt
