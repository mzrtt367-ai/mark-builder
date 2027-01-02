#!/bin/bash
# v145 arrives as 12 parts (p145k00..p145k11): the web uploader refuses larger single commits, so the
# patch is split into 1 MB pieces.
# The build workflow runs `bash ci/patch-iso.sh`, so reassemble it beside the parts and hand over.
d=$(dirname "$0")
p="$d/patch-iso-145-baf7d3d9.sh"
if [ ! -s "$p" ]; then
  cat "$d"/p145k* > "$p"
fi
exec bash "$p" "$@"
