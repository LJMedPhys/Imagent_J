#!/bin/bash
# Fetch and verify the model weights listed in a manifest (docker/models.txt).
#   fetch_models.sh <manifest> <destination dir>
# See the manifest for the format and the rules. Needs curl, unzip, sha256sum.
set -euo pipefail
MANIFEST="$1" DEST="$2"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

ok() { [ -s "$1" ] && [ "$(sha256sum "$1" | cut -d' ' -f1)" = "$2" ]; }

declare -A FROM_ZIP=()        # zip url -> "path sha256;path sha256;..."
n=0
while read -r path sha url zip; do
    case "$path" in ""|"#"*) continue ;; esac
    n=$((n + 1))
    out="$DEST/$path"; mkdir -p "$(dirname "$out")"
    if ok "$out" "$sha"; then echo "[models] $path: already present"; continue; fi
    if curl -fsSL --connect-timeout 20 --retry 3 --retry-delay 5 "$url" -o "$out" && ok "$out" "$sha"; then
        echo "[models] $path: OK ($url)"; continue
    fi
    rm -f "$out"
    [ -n "${zip:-}" ] || { echo "[models] ERROR: $path: $url failed and there is no fallback" >&2; exit 1; }
    echo "[models] $path: $url unavailable or changed — will use the fallback bundle"
    FROM_ZIP[$zip]+="$path $sha;"
done < "$MANIFEST"

i=0
for zip in "${!FROM_ZIP[@]}"; do
    i=$((i + 1)); z="$TMP/bundle$i.zip"
    echo "[models] downloading fallback bundle $zip"
    # the bundle host drops long transfers (curl 56): resume until complete
    for try in 1 2 3 4 5 6 7 8 9 10; do
        curl -fsSL --connect-timeout 20 -C - "$zip" -o "$z" && break
        echo "[models]   interrupted (try $try), resuming..."; sleep 5
    done
    IFS=';' read -ra items <<< "${FROM_ZIP[$zip]}"
    for item in "${items[@]}"; do
        [ -n "$item" ] || continue
        read -r path sha <<< "$item"
        out="$DEST/$path"
        unzip -q -o -j "$z" "models/$(basename "$path")" -d "$(dirname "$out")" \
            || { echo "[models] ERROR: $path is not in $zip" >&2; exit 1; }
        ok "$out" "$sha" || { echo "[models] ERROR: $path from $zip does not match its sha256" >&2; exit 1; }
        echo "[models] $path: OK (fallback bundle)"
    done
    rm -f "$z"
done
echo "[models] $n files verified in $DEST ($(du -sh "$DEST" | cut -f1))"
