#!/bin/bash
# Build one uv virtualenv of the slim image (Dockerfile.slim, stages env-*).
#   install_env.sh <env name> <lock name> <python version> [torch]
#
# Installs docker/requirements/<lock>.txt into /opt/uv/envs/<env>. With `torch`,
# torch.txt is installed first from the PyTorch wheel index — the CPU build, or
# the CUDA_TAG build when USE_GPU=true (x86-64 only).
#
# x86-64: the lock is the complete, exact package list (--no-deps: nothing is
#         resolved at build time, so a new upstream release cannot change the
#         image). The locks are resolved for this platform, see compile.sh.
# arm64:  the *.in file is resolved with the lock as a constraint file — the
#         same versions, plus whatever only arm64 needs.
set -euo pipefail
ENV="$1" LOCK="$2" PYVER="$3" WITH_TORCH="${4:-}"
REQ=/tmp/requirements
PY="/opt/uv/envs/$ENV/bin/python"
: "${USE_GPU:=false}" "${CUDA_TAG:=cu126}" "${TARGETARCH:=amd64}"

uv venv --python "$PYVER" "/opt/uv/envs/$ENV"

if [ "$WITH_TORCH" = "torch" ]; then
    pins=()
    if [ "$USE_GPU" = "true" ] && [ "$TARGETARCH" != "arm64" ]; then
        index="https://download.pytorch.org/whl/$CUDA_TAG"
        # torch's CUDA runtime wheels, frozen from a cu126 build. Another
        # CUDA_TAG pulls a different set; then torch's own exact pins decide.
        [ "$CUDA_TAG" = "cu126" ] && pins=(--constraint "$REQ/torch-cu126.txt")
    else
        index="https://download.pytorch.org/whl/cpu"
    fi
    echo "[install_env] $ENV: torch from $index"
    uv pip install --python "$PY" -r "$REQ/torch.txt" --index-url "$index" "${pins[@]}"
fi

over=()
[ -f "$REQ/$LOCK-overrides.txt" ] && over=(--override "$REQ/$LOCK-overrides.txt")
if [ "$TARGETARCH" = "arm64" ]; then
    uv pip install --python "$PY" -r "$REQ/$LOCK.in" \
        --constraint "$REQ/$LOCK.txt" --constraint "$REQ/torch.txt" "${over[@]}"
else
    uv pip install --python "$PY" --no-deps -r "$REQ/$LOCK.txt"
fi

# Exactly one numpy. Two copies in one site-packages (conda's under pip's) is
# what broke the conda image's micro_sam import in MMV-Lab/Agentic-J#9.
n="$(find "/opt/uv/envs/$ENV/lib" -maxdepth 3 -iname 'numpy-*.dist-info' | wc -l)"
[ "$n" = "1" ] || { echo "[install_env] ERROR: $ENV has $n numpy installs" >&2; exit 1; }

if [ "$WITH_TORCH" = "torch" ]; then
    if [ "$USE_GPU" = "true" ] && [ "$TARGETARCH" != "arm64" ]; then
        "$PY" -c "import torch; assert torch.version.cuda, 'expected a CUDA torch build in the GPU image'"
    else
        "$PY" -c "import torch; assert torch.version.cuda is None, 'expected a CPU torch build'"
    fi
fi
echo "[install_env] $ENV: $(uv pip list --python "$PY" 2>/dev/null | tail -n +3 | wc -l) packages, $(du -sh "/opt/uv/envs/$ENV" | cut -f1)"
# Report (not fail on) declared-dependency conflicts: the *-overrides.txt files
# deliberately break a few stale upper bounds.
uv pip check --python "$PY" || true
