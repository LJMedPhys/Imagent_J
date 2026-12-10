#!/bin/bash
# Smoke test for a built Agentic-J image: does every deep-learning stack the
# image promises actually load its baked weights and run an inference?
#
#   docker/smoke_test.sh <image> [docker run args...]
#   docker/smoke_test.sh agenticj:0.4.0-cpu
#   docker/smoke_test.sh agenticj:0.4.0-cu128 --device nvidia.com/gpu=0
#
# The container starts through the image's own entrypoint (Xvfb, home-directory
# seeding) and runs with --network none: anything that would download a model
# at first use fails here instead of in front of a user. Works on the conda
# image too (same paths), so the two can be compared.
#
# Exit code = number of failed checks.
if [ "${1:-}" != "--inside" ]; then
    IMAGE="${1:?usage: smoke_test.sh <image> [docker run args...]}"; shift
    # a dummy key: without one the entrypoint opens the setup wizard and waits
    exec docker run --rm --network none --shm-size 2g -e OPENAI_API_KEY=smoke-test "$@" \
        -v "$(cd "$(dirname "$0")" && pwd)/smoke_test.sh:/smoke_test.sh:ro" \
        "$IMAGE" /bin/bash /smoke_test.sh --inside
fi

set -u
E=/opt/conda/envs
FAILED=0
export TF_CPP_MIN_LOG_LEVEL=2 MPLBACKEND=Agg
echo; echo "======== smoke test ========"
WORK="$(mktemp -d)"; cd "$WORK"

check() {   # check <name> <command...>
    local name="$1"; shift
    local t0=$SECONDS
    if "$@" > "$WORK/out.log" 2>&1; then
        printf 'PASS  %-34s %3ss  %s\n' "$name" "$((SECONDS - t0))" "$(grep -a '^\[ok\]' "$WORK/out.log" | tail -1 | cut -c6-)"
    else
        FAILED=$((FAILED + 1))
        printf 'FAIL  %-34s %3ss\n' "$name" "$((SECONDS - t0))"
        tail -n 15 "$WORK/out.log" | sed 's/^/      | /'
    fi
}

# A synthetic image with bright blobs on a dark background, written by each test.
BLOBS='
import numpy as np
def blobs(n=256, k=12, r=14, seed=0):
    rng = np.random.default_rng(seed); yy, xx = np.mgrid[:n, :n]; img = np.zeros((n, n), np.float32)
    for _ in range(k):
        cy, cx = rng.integers(r, n - r, 2)
        img += np.exp(-((yy - cy) ** 2 + (xx - cx) ** 2) / (2 * (r / 2.5) ** 2))
    return (np.clip(img, 0, 1) * 255 + rng.normal(0, 3, (n, n))).clip(0, 255).astype(np.uint8)
'

echo "== layout =="
for env in local_imagent_J napari-mcp cellpose cellpose4 stardist brainglobe; do
    check "env $env" "$E/$env/bin/python" -c "import sys, numpy; print('[ok] python', sys.version.split()[0], 'numpy', numpy.__version__)"
done
check "one numpy per env" bash -c '
    for d in /opt/conda/envs/*/; do n=$(find -L "$d/lib" -maxdepth 3 -iname "numpy-*.dist-info" -exec realpath {} + | sort -u | wc -l)
        [ "$n" = 1 ] || { echo "$d has $n numpy installs"; exit 1; }; done; echo "[ok] 1 each"'
check "java" bash -c 'java -version 2>&1 | head -1 | sed "s/^/[ok] /"; test -x "$JAVA_HOME/bin/java"'

# Only when the container was given a GPU: then a framework that silently falls
# back to the CPU (wrong CUDA build for the card, missing cuDNN) is a failure.
if command -v nvidia-smi >/dev/null 2>&1 && nvidia-smi -L >/dev/null 2>&1; then
    echo "== GPU: $(nvidia-smi --query-gpu=name,driver_version --format=csv,noheader | head -1) =="
    for env in cellpose napari-mcp; do
        check "torch CUDA + cuDNN in $env" "$E/$env/bin/python" -c "
import torch
assert torch.cuda.is_available(), f'torch {torch.__version__} (CUDA {torch.version.cuda}) sees no GPU'
y = torch.nn.Conv2d(3, 8, 3).cuda()(torch.randn(1, 3, 64, 64, device='cuda'))
assert y.shape == (1, 8, 62, 62) and torch.isfinite(y).all()
print('[ok] torch', torch.__version__, torch.cuda.get_device_name(0))"
    done
    check "TensorFlow GPU + cuDNN in stardist" "$E/stardist/bin/python" -c "
import tensorflow as tf
assert tf.config.list_physical_devices('GPU'), f'TensorFlow {tf.__version__} sees no GPU'
with tf.device('/GPU:0'):
    y = tf.nn.conv2d(tf.random.normal((1, 64, 64, 3)), tf.random.normal((3, 3, 3, 8)), 1, 'VALID')
assert y.shape == (1, 62, 62, 8) and 'GPU' in y.device, y.device
print('[ok] tf', tf.__version__, y.device)"
else
    echo "== GPU: none visible, CPU checks only =="
fi

echo "== conda / micromamba shim =="
check "conda env list" bash -c 'conda env list | grep -q "cellpose4" && conda env list | grep -q "stardist" && echo "[ok] $(conda env list | grep -vc "^#") rows"'
check "micromamba env list" bash -c '/opt/micromamba/bin/micromamba env list | grep -q cellpose && echo "[ok]"'
check "micromamba run -n base (cp3)" /opt/micromamba/bin/micromamba run -n base python -c "from cellpose import version as v; assert v.startswith('3.'), v; print('[ok] cellpose', v)"
check "micromamba run -n cellpose4" /usr/local/opt/micromamba/bin/micromamba run -n cellpose4 python -c "from cellpose import version as v; assert v.startswith('4.'), v; print('[ok] cellpose', v)"
check "micromamba run -n stardist" /opt/micromamba/bin/micromamba run -n stardist python -c "import stardist; print('[ok] stardist', stardist.__version__)"
check "cpsam routes to cellpose4" bash -c '/opt/micromamba/bin/micromamba run -n base python -c "from cellpose import version as v; import sys; print(\"[ok] cellpose\", v, sys.argv[1]); assert v.startswith(\"4.\")" cpsam'
check "conda activate (BASH_ENV)" env BASH_ENV=/opt/conda/etc/profile.d/conda.sh bash -c 'conda activate cellpose && python -c "from cellpose import version as v; assert v.startswith(\"3.\"); print(\"[ok] cellpose\", v)"'

echo "== application =="
check "app modules import" python -c "
# every module of the app imports, i.e. the main env has all its third-party
# packages. (A module that names a missing module of the app itself is the
# app's business, not the image's.)
import importlib, pkgutil, imagentj
bad, own = [], 0
mods = [m.name for m in pkgutil.walk_packages(imagentj.__path__, 'imagentj.')]
for name in mods:
    try: importlib.import_module(name)
    except ModuleNotFoundError as e:
        if (e.name or '').split('.')[0] in ('imagentj', 'config'): own += 1
        else: bad.append(f'{name}: {e}')
    except Exception as e: bad.append(f'{name}: {type(e).__name__}: {e}')
print('\\n'.join(bad)); assert not bad
print('[ok]', len(mods), 'modules,', own, 'with a stale in-app import')"
check "pyimagej starts Fiji (offline)" python -c "
import imagej, scyjava
ij = imagej.init('/opt/Fiji.app', mode='headless')
print('[ok] ImageJ', ij.getVersion(), 'java', scyjava.jimport('java.lang.System').getProperty('java.version'))"

echo "== Cellpose 3 (env cellpose) =="
check "cyto3 + nuclei, baked weights" "$E/cellpose/bin/python" -c "$BLOBS
import torch
from cellpose import models
img = blobs()
for mt in ('cyto3', 'nuclei'):
    m = models.Cellpose(gpu=torch.cuda.is_available(), model_type=mt)
    masks = m.eval(img, diameter=30, channels=[0, 0])[0]
    assert masks.max() >= 5, (mt, masks.max())
print('[ok]', int(masks.max()), 'objects, cuda', torch.cuda.is_available())"
check "omnipose imports" "$E/cellpose/bin/python" -c "import cellpose_omni, omnipose; print('[ok]')"
check "cellpose CLI (BIOP wrapper path)" bash -c "$E/cellpose/bin/python -Xutf8 -m cellpose --version | head -3 | tr '\n' ' ' | sed 's/^/[ok] /'"

echo "== Cellpose-SAM (env cellpose4) =="
check "cpsam, baked weights" "$E/cellpose4/bin/python" -c "$BLOBS
import torch
from cellpose import models
m = models.CellposeModel(gpu=torch.cuda.is_available())      # default pretrained_model = cpsam
masks = m.eval(blobs(128, 5), diameter=30)[0]
assert masks.max() >= 2, masks.max()
print('[ok]', int(masks.max()), 'objects, cuda', torch.cuda.is_available())"

echo "== micro_sam (env napari-mcp) =="
check "annotator + training UI import" "$E/napari-mcp/bin/python" -c "
import micro_sam, micro_sam.sam_annotator
from micro_sam.sam_annotator.training_ui import TrainingWidget
print('[ok] micro_sam', micro_sam.__version__)"
for mt in vit_t_lm vit_b_lm; do
check "AIS segmentation $mt, baked" "$E/napari-mcp/bin/python" -c "$BLOBS
import torch
from micro_sam.automatic_segmentation import get_predictor_and_segmenter, automatic_instance_segmentation
dev = 'cuda' if torch.cuda.is_available() else 'cpu'
predictor, segmenter = get_predictor_and_segmenter(model_type='$mt', device=dev, segmentation_mode='ais')
seg = automatic_instance_segmentation(predictor=predictor, segmenter=segmenter, input_path=blobs(), ndim=2)
assert seg.max() >= 3, seg.max()
print('[ok]', int(seg.max()), 'objects, device', dev)"
done
check "vit_t_em_organelles loads, baked" "$E/napari-mcp/bin/python" -c "
from micro_sam.util import get_sam_model
get_sam_model(model_type='vit_t_em_organelles', device='cpu'); print('[ok]')"
check "napari viewer (Xvfb, software GL)" "$E/napari-mcp/bin/python" -c "
import numpy as np, napari, qtpy
v = napari.Viewer(show=False); v.add_image(np.zeros((16, 16))); v.add_labels(np.zeros((16, 16), int)); v.close()
print('[ok] napari', napari.__version__, qtpy.API_NAME)"
check "napari-mcp server entry point" bash -c "test -x $E/napari-mcp/bin/napari-mcp && $E/napari-mcp/bin/python -c 'import napari_mcp.server, napari_mcp.qt_helpers as q; assert \"Patched for Agent J\" in open(q.__file__).read(); print(\"[ok] patched\")'"
check "Qt plugin dir named in mcp.json" bash -c 'd=$(python -c "import json; print(json.load(open(\"/app/.imagentj/mcp.json\"))[\"mcpServers\"][\"napari-mcp\"][\"env\"][\"QT_QPA_PLATFORM_PLUGIN_PATH\"])") && test -e "$d/platforms/libqxcb.so" && echo "[ok] $d"'

echo "== StarDist + CSBDeep (env stardist) =="
check "StarDist2D network + C++ ext" "$E/stardist/bin/python" -c "$BLOBS
# An untrained net (the Python env ships no StarDist weights; Fiji's plugin has
# its own): run the TensorFlow forward pass, and the compiled star-distance and
# NMS code on a real label image. Not predict_instances — random weights give
# thousands of candidate polygons and NMS over them takes minutes.
import numpy as np, tensorflow as tf
from scipy import ndimage
from stardist import star_dist, relabel_image_stardist
from stardist.models import Config2D, StarDist2D
from csbdeep.utils import normalize
img = blobs(128)
m = StarDist2D(Config2D(n_rays=16, grid=(2, 2), n_channel_in=1), name='t', basedir='$WORK')
prob, dist = m.predict(normalize(img))
assert prob.shape == (64, 64) and dist.shape == (64, 64, 16), (prob.shape, dist.shape)
lbl = ndimage.label(img > 80)[0]
assert star_dist(lbl, 16).shape == (128, 128, 16) and relabel_image_stardist(lbl, 16).max() >= 3
print('[ok] tf', tf.__version__, 'gpus', len(tf.config.list_physical_devices('GPU')))"
check "CSBDeep CARE predict" "$E/stardist/bin/python" -c "$BLOBS
from csbdeep.models import Config, CARE
m = CARE(Config('YX', n_channel_in=1, n_channel_out=1, unet_n_depth=2, train_batch_size=1), 'c', basedir='$WORK')
out = m.predict(blobs(128).astype('float32'), 'YX')
assert out.shape == (128, 128), out.shape; print('[ok]', out.shape)"

echo "== BrainGlobe (env brainglobe) =="
check "brainglobe imports" "$E/brainglobe/bin/python" -c "
import brainglobe_atlasapi, brainglobe_space, brainglobe_utils, brainreg
from brainglobe_space import AnatomicalSpace
AnatomicalSpace('asl').map_stack_to('rai', __import__('numpy').zeros((4, 5, 6)))
print('[ok] atlasapi', brainglobe_atlasapi.__version__, 'brainreg', brainreg.__version__)"
check "NiftyReg binaries run" bash -c '
    b=$(find -L /opt/conda/envs/brainglobe/lib -type f -path "*linux*" -name "reg_aladin*" | head -1); test -n "$b"
    "$b" --version 2>&1 | head -1 | sed "s/^/[ok] reg_aladin /"; "$b" --version >/dev/null 2>&1'

echo "== Fiji plugins =="
check "plugin jars present" bash -c '
    cd /opt/Fiji.app
    for p in "plugins/StarDist_-*.jar" "jars/csbdeep-*.jar" "jars/TrackMate-StarDist-*.jar" "jars/TrackMate-Cellpose-*.jar" \
             "plugins/DeepImageJ*.jar" "jars/ijl-utilities-wrappers-*.jar" "jars/dl-modelrunner-*.jar" "plugins/clij2_-*.jar"; do
        ls $p >/dev/null 2>&1 || { echo "missing: $p"; exit 1; }
    done; echo "[ok]"'
check "StarDist in Fiji (TF Java, bundled model)" python -c "$BLOBS
import imagej, scyjava, tifffile
tifffile.imwrite('$WORK/blobs.tif', blobs())
ij = imagej.init('/opt/Fiji.app', mode='headless')
script = '''
#@ CommandService command
#@ DatasetIOService io
#@ OpService ops
#@output Double n
import de.csbdresden.stardist.StarDist2D
def img = io.open(\"$WORK/blobs.tif\")
def res = command.run(StarDist2D, false, \"input\", img, \"modelChoice\", \"Versatile (fluorescent nuclei)\",
    \"normalizeInput\", true, \"probThresh\", 0.5, \"nmsThresh\", 0.4, \"outputType\", \"Label Image\",
    \"nTiles\", 1, \"showCsbdeepProgress\", false, \"showProbAndDist\", false).get()
n = ops.stats().max(res.getOutput(\"label\")).getRealDouble()
'''
out = ij.py.run_script('groovy', script)
n = float(out.getOutput('n')); assert n >= 5, n
print('[ok]', int(n), 'nuclei')"
check "DeepImageJ commands registered" python -c "
import imagej
ij = imagej.init('/opt/Fiji.app', mode='headless')
cmds = [str(i.getTitle() or i.getClassName()) for i in ij.command().getCommands()]
cls = [str(i.getClassName()) for i in ij.command().getCommands()]
hits = sorted(c for c in cls if 'deepimagej' in c.lower() or 'DeepImageJ' in c)
import jpype
legacy = ij.legacy.getIJ1Helper() if ij.legacy and ij.legacy.isActive() else None
menu = str(jpype.JClass('ij.Menus').getCommands().toString()) if legacy else ''
assert hits or 'DeepImageJ' in menu, 'no DeepImageJ command found'
print('[ok]', (hits or ['IJ1 menu: DeepImageJ'])[:3])"

echo
if [ "$FAILED" = 0 ]; then echo "ALL CHECKS PASSED"; else echo "$FAILED CHECK(S) FAILED"; fi
exit "$FAILED"
