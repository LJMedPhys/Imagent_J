#!/bin/bash
# `conda` for the slim image (Dockerfile.slim), which has no conda.
#
# The Python envs are uv virtualenvs under /opt/uv/envs/<name>. They are also
# reachable at the paths the conda image uses — /opt/conda/envs is a symlink to
# /opt/uv/envs — and this script is installed as /opt/conda/bin/conda. So the
# rest of the repository (micromamba_shim.sh, docker-entrypoint.sh, the skills,
# src/) keeps addressing "/opt/conda/envs/<name>" and "conda run" unchanged, and
# one checkout serves both images.
#
# Who calls it:
#   * micromamba_shim.sh (TrackMate-Cellpose / -StarDist hardcode a micromamba
#     path):   conda run --prefix /opt/conda/envs/<env> <cmd...>
#              conda env list --no-pip
#   * TrackMate v8's conda configurator (~/.imagej/trackmate-conda.prefs):
#              conda env list [--json], conda info --json, conda run -n <env> <cmd...>
#   * conda.sh (the `conda activate` shell function, see docker/conda_profile.sh).
#
# Env names → directories (several names share one env, see docker/requirements/):
#   main, local_imagent_J            → main
#   napari-mcp, cellpose4, brainglobe → napari-mcp   (micro_sam, Cellpose-SAM, BrainGlobe)
#   cellpose, omnipose, base, <none> → cellpose     (Cellpose 3 + Omnipose; TrackMate's default is 'base')
#   stardist                         → stardist     (TensorFlow, CSBDeep, StarDist)
# The aliases exist as symlinks in /opt/uv/envs, so a name resolves by directory;
# only 'base'/'omnipose'/<none> are mapped here.

ENVS_ROOT="${IMAGENTJ_ENVS_ROOT:-/opt/conda/envs}"
ROOT_PREFIX="$(dirname "$ENVS_ROOT")"

_die() { echo "[conda-shim] ERROR: $*" >&2; exit 1; }

_env_dir() {
    case "$1" in
        ""|base|omnipose) echo "$ENVS_ROOT/cellpose" ;;
        */*)              [ -d "$1" ] || _die "prefix '$1' does not exist"; echo "$1" ;;
        *)                [ -x "$ENVS_ROOT/$1/bin/python" ] \
                              || _die "unknown env '$1' (available: $(_env_names | tr '\n' ' '))"
                          echo "$ENVS_ROOT/$1" ;;
    esac
}

_env_names() {
    local d
    for d in "$ENVS_ROOT"/*/; do
        d="${d%/}"
        [ -x "$d/bin/python" ] && basename "$d"
    done
}

CMD="${1:-}"
case "$CMD" in
    run)
        shift
        ENV_NAME="" PREFIX="" ARGS=()
        # Options conda/micromamba accept before the command; the first
        # non-option word starts the command, which is passed through untouched.
        while [ $# -gt 0 ]; do
            case "$1" in
                -n|--name)    ENV_NAME="$2"; shift 2 ;;
                -p|--prefix)  PREFIX="$2";   shift 2 ;;
                --cwd)        cd "$2" || _die "cannot cd to $2"; shift 2 ;;
                --)           shift; ARGS=("$@"); break ;;
                -*)           shift ;;      # --no-capture-output, --live-stream, -v, ...
                *)            ARGS=("$@"); break ;;
            esac
        done
        [ ${#ARGS[@]} -gt 0 ] || _die "'run' needs a command"
        ENV_DIR="$(_env_dir "${PREFIX:-$ENV_NAME}")" || exit 1
        # cpsam is the Cellpose-SAM model: it only runs under Cellpose 4.
        if [ "$(basename "$ENV_DIR")" = "cellpose" ]; then
            for arg in "${ARGS[@]}"; do
                if [ "$arg" = "cpsam" ]; then
                    echo "[conda-shim] cpsam requested → cellpose4 env" >&2
                    ENV_DIR="$ENVS_ROOT/cellpose4"
                fi
            done
        fi
        echo "[conda-shim] env='${PREFIX:-${ENV_NAME:-<none>}}' → $ENV_DIR" >&2
        export VIRTUAL_ENV="$ENV_DIR" CONDA_PREFIX="$ENV_DIR" \
               CONDA_DEFAULT_ENV="$(basename "$ENV_DIR")" PATH="$ENV_DIR/bin:$PATH"
        exec "${ARGS[@]}"
        ;;
    env|info)
        if [ "$CMD" = "env" ] && [ "${2:-}" != "list" ]; then
            _die "only 'env list' is supported — the envs are built into the image (docker/requirements/)"
        fi
        if [[ " $* " == *" --json "* ]]; then
            printf '{"envs": ["%s"' "$ROOT_PREFIX"
            for name in $(_env_names); do printf ', "%s"' "$ENVS_ROOT/$name"; done
            printf '], "envs_dirs": ["%s"], "root_prefix": "%s", "conda_prefix": "%s", "default_prefix": "%s", "conda_version": "24.1.0"}\n' \
                "$ENVS_ROOT" "$ROOT_PREFIX" "$ROOT_PREFIX" "$ROOT_PREFIX"
        elif [ "$CMD" = "info" ] && [[ " $* " == *" --base "* ]]; then
            echo "$ROOT_PREFIX"
        else
            # conda's own table; micromamba_shim.sh re-renders it for TrackMate.
            # 'base' is TrackMate-Cellpose's default env name.
            printf '# conda environments:\n#\n'
            printf '%-24s %s\n' "base" "$ROOT_PREFIX"
            for name in $(_env_names); do printf '%-24s %s\n' "$name" "$ENVS_ROOT/$name"; done
            printf '\n'
        fi
        ;;
    __envdir)
        # used by the `conda activate` shell function
        _env_dir "${2:-}"
        ;;
    --version|-V|version)
        echo "conda 24.1.0 (Agentic-J uv shim)"
        ;;
    create|install|update|remove|uninstall)
        _die "'$CMD' is not available — this image has no conda; its envs are prebuilt uv venvs under $ENVS_ROOT. To add a package, add it to docker/requirements/<env>.in and rebuild."
        ;;
    *)
        _die "unsupported command '$*' — this image has no conda; its envs are prebuilt uv venvs under $ENVS_ROOT"
        ;;
esac
