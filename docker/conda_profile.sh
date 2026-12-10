# Installed as /opt/conda/etc/profile.d/conda.sh in the slim image (Dockerfile.slim).
#
# src/imagentj/imagej_context.py points BASH_ENV here when the file exists, so a
# plain `bash -c "conda activate <env> && python -m cellpose ..."` — what the BIOP
# Cellpose wrapper may spawn — finds a `conda` shell function. The image has no
# conda; "activating" a uv venv is just putting its bin/ first on PATH.
conda() {
    case "${1:-}" in
        activate)
            _conda_env_dir="$(/opt/conda/bin/conda __envdir "${2:-base}")" || return 1
            export CONDA_PREFIX="$_conda_env_dir" VIRTUAL_ENV="$_conda_env_dir" \
                   CONDA_DEFAULT_ENV="$(basename "$_conda_env_dir")" \
                   PATH="$_conda_env_dir/bin:$PATH"
            unset _conda_env_dir
            ;;
        deactivate)
            ;;
        *)
            /opt/conda/bin/conda "$@"
            ;;
    esac
}
