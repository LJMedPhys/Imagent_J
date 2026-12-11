#!/usr/bin/env bash
# Start Agentic-J with the image that fits this machine (Linux, WSL2, macOS).
#
#   ./start.sh                 detect the GPU, fetch the image if needed, start
#   ./start.sh --dry-run       only print what would be chosen
#   ./start.sh --variant cpu   skip the detection: cpu | cu126 | cu128
#   ./start.sh --update        pull (or rebuild) the image even if it is present
#   ./start.sh down            any other docker compose command instead of "up -d"
#
# The image comes in three variants, <repository>:<version>-<variant>:
#   cpu     no NVIDIA GPU, or Docker cannot hand one to a container; x86-64
#           and arm64 (Apple Silicon, Linux on ARM)
#   cu128   NVIDIA driver 570+, GPUs from RTX 20xx / T4 up to RTX 50xx / B300
#   cu126   NVIDIA driver 560+, GPUs from GTX 9xx up to RTX 40xx / H100
# cu128 and cu126 are x86-64 images: an arm64 machine gets cpu.
# The host needs no CUDA installation: each image carries its own CUDA runtime.
# What has to match is the driver (new enough for that runtime) and the GPU
# generation (the PyTorch build of the image must contain code for it).
#
# Environment:
#   IMAGENTJ_REPO     image repository. Default "mmvlab/agentic_j": the published
#                     image, pulled from Docker Hub when missing. A name
#                     without "/" such as "agenticj" means a local image, built
#                     from Dockerfile.uv when missing (for development).
#   IMAGENTJ_VERSION  image version. Default: the version in pyproject.toml.
#   IMAGENTJ_VARIANT  same as --variant.
set -euo pipefail
cd "$(dirname "$0")"

DRY_RUN=false UPDATE=false VARIANT="${IMAGENTJ_VARIANT:-}"
while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run)   DRY_RUN=true; shift ;;
        --update)    UPDATE=true; shift ;;
        --variant)   VARIANT="${2:?--variant needs cpu, cu126 or cu128}"; shift 2 ;;
        --variant=*) VARIANT="${1#*=}"; shift ;;
        -h|--help)   sed -n '2,/^set -euo/p' "$0" | sed -e '$d' -e 's/^# \{0,1\}//'; exit 0 ;;
        --)          shift; break ;;
        *)           break ;;
    esac
done
case "$VARIANT" in ""|cpu|cu126|cu128) ;; *) echo "start.sh: unknown variant '$VARIANT' (cpu, cu126, cu128)" >&2; exit 2 ;; esac

say() { echo "[start] $*"; }
die() { echo "[start] ERROR: $*" >&2; exit 1; }

command -v docker >/dev/null 2>&1 || die "docker not found. Install Docker Desktop or Docker Engine first."
docker compose version >/dev/null 2>&1 || die "'docker compose' not available. Update Docker (Compose v2 is required)."

# "10.3" -> 103, "8.6" -> 86
cap10() { local major="${1%%.*}" minor="${1#*.}"; [ "$minor" = "$1" ] && minor=0; echo $(( major * 10 + ${minor:0:1} )); }

# Can Docker give an NVIDIA GPU to a container? docker-compose.gpu.yml asks for
# it through CDI, so the daemon must know a nvidia.com/gpu device.
docker_has_gpu() {
    local devices dir
    if devices="$(docker info --format '{{json .DiscoveredDevices}}' 2>/dev/null)"; then
        case "$devices" in *nvidia.com/gpu*) return 0 ;; *) return 1 ;; esac
    fi
    # Docker older than 28 does not list devices: look at the CDI spec files.
    for dir in /etc/cdi /var/run/cdi; do
        grep -qs 'nvidia.com/gpu' "$dir"/*.yaml "$dir"/*.yml "$dir"/*.json 2>/dev/null && return 0
    done
    return 1
}

# Sets VARIANT and REASON from the GPUs, the driver and Docker's GPU support.
detect_variant() {
    local smi rows driver driver_major cap c min_cap=999 max_cap=0 names
    VARIANT=cpu
    smi="$(command -v nvidia-smi || true)"
    [ -z "$smi" ] && [ -x /usr/lib/wsl/lib/nvidia-smi ] && smi=/usr/lib/wsl/lib/nvidia-smi
    if [ -z "$smi" ]; then REASON="no NVIDIA GPU found (nvidia-smi is not installed)"; return; fi
    if ! rows="$("$smi" --query-gpu=driver_version,compute_cap,name --format=csv,noheader 2>/dev/null)" || [ -z "$rows" ]; then
        # compute_cap is unknown to nvidia-smi of drivers older than about 510
        driver="$("$smi" --query-gpu=driver_version --format=csv,noheader 2>/dev/null | head -n 1 || true)"
        case "$driver" in
            [0-9]*.[0-9]*) REASON="NVIDIA driver $driver is older than 560. Update the driver to use the GPU" ;;
            *)             REASON="nvidia-smi is installed but finds no GPU (driver not loaded?)" ;;
        esac
        return
    fi
    driver="$(echo "$rows" | head -n 1 | cut -d, -f1 | tr -d ' ')"
    driver_major="${driver%%.*}"
    names="$(echo "$rows" | cut -d, -f3- | sed 's/^ *//' | sort | uniq -c | sed -E 's/^ *([0-9]+) /\1x /' | paste -sd ',' - | sed 's/,/, /g')"
    while IFS= read -r cap; do
        cap="$(echo "$cap" | tr -d ' ')"
        case "$cap" in [0-9]*.[0-9]*|[0-9]*) c="$(cap10 "$cap")" ;; *) continue ;; esac
        [ "$c" -lt "$min_cap" ] && min_cap="$c"
        [ "$c" -gt "$max_cap" ] && max_cap="$c"
    done <<< "$(echo "$rows" | cut -d, -f2)"
    case "$driver_major" in ''|*[!0-9]*) REASON="cannot read the NVIDIA driver version ('$driver')"; return ;; esac
    [ "$max_cap" -gt 0 ] || { REASON="cannot read the GPU generation from nvidia-smi"; return; }
    GPU_INFO="$names, driver $driver"

    if ! docker_has_gpu; then
        REASON="$GPU_INFO, but Docker cannot pass it to containers (CDI is not enabled, see 'GPU support' in README.md)"
    elif [ "$driver_major" -ge 570 ] && [ "$min_cap" -ge 75 ]; then
        VARIANT=cu128; REASON="$GPU_INFO"
    elif [ "$driver_major" -ge 560 ] && [ "$min_cap" -ge 50 ] && [ "$max_cap" -le 90 ]; then
        VARIANT=cu126; REASON="$GPU_INFO"
    elif [ "$driver_major" -ge 570 ] && [ "$max_cap" -ge 100 ]; then
        VARIANT=cu128; REASON="$GPU_INFO. GPUs older than RTX 20xx in this machine will not be usable"
    elif [ "$driver_major" -lt 560 ]; then
        REASON="$GPU_INFO: the driver is older than 560. Update the driver to use the GPU"
    elif [ "$max_cap" -ge 100 ]; then
        REASON="$GPU_INFO: this GPU needs driver 570 or newer. Update the driver to use the GPU"
    else
        REASON="$GPU_INFO: this GPU is too old for the PyTorch build of the image"
    fi
}

GPU_INFO="" REASON=""
if [ -n "$VARIANT" ]; then
    REASON="set by --variant / IMAGENTJ_VARIANT"
else
    detect_variant
fi

case "$(uname -m)" in
    x86_64|amd64) ;;
    arm64|aarch64)
        # Only the CPU image is built for arm64 (Dockerfile.uv: GPU is x86-64 only).
        if [ "$VARIANT" != cpu ]; then
            [ -n "$GPU_INFO" ] || die "variant $VARIANT exists for x86-64 only and this machine is $(uname -m). Use --variant cpu."
            REASON="$GPU_INFO, but the GPU images exist for x86-64 only and this machine is $(uname -m)"
            VARIANT=cpu
        fi ;;
    *) die "this image exists for x86-64 and arm64 only and this machine is $(uname -m)." ;;
esac

REPO="${IMAGENTJ_REPO:-mmvlab/agentic_j}"
VERSION="${IMAGENTJ_VERSION:-$(sed -n 's/^version *= *"\([^"]*\)".*/\1/p' pyproject.toml | head -n 1)}"
[ -n "$VERSION" ] || die "no version found in pyproject.toml. Set IMAGENTJ_VERSION."
export IMAGENTJ_IMAGE="$REPO:$VERSION-$VARIANT" IMAGENTJ_DOCKERFILE=Dockerfile.uv

FILES=(-f docker-compose.yml)
if [ "$VARIANT" != cpu ]; then
    FILES+=(-f docker-compose.gpu.yml)
    export CUDA_TAG="$VARIANT"
fi
# Passing -f switches off Compose's own pick-up of the override file: keep it.
[ -f docker-compose.override.yml ] && FILES+=(-f docker-compose.override.yml)

say "variant: $VARIANT  ($REASON)"
say "image:   $IMAGENTJ_IMAGE"
$DRY_RUN && exit 0

[ $# -eq 0 ] && set -- up -d
if [ "$1" = up ]; then
    if $UPDATE || ! docker image inspect "$IMAGENTJ_IMAGE" >/dev/null 2>&1; then
        case "$REPO" in
            */*) say "pulling $IMAGENTJ_IMAGE"
                 docker pull "$IMAGENTJ_IMAGE" || die "could not pull $IMAGENTJ_IMAGE.
        If version $VERSION is not published yet, build it here instead:  IMAGENTJ_REPO=agenticj ./start.sh" ;;
            *)   say "building $IMAGENTJ_IMAGE from Dockerfile.uv (takes a while the first time)"
                 docker compose "${FILES[@]}" build ;;
        esac
    fi
    docker compose "${FILES[@]}" "$@" --no-build
    case " $* " in *" -d "*|*" --detach "*)
        # the published port, in case an override file moved it
        addr="$(docker compose "${FILES[@]}" port imagentj 6080 2>/dev/null | head -n 1 || true)"
        port="${addr##*:}"
        say "Agentic-J is starting: open http://localhost:${port:-6080}/vnc.html" ;;
    esac
else
    docker compose "${FILES[@]}" "$@"
fi
