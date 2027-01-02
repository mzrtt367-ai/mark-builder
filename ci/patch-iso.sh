#!/bin/bash
# v147 arrives as 12 parts (p147k00..p147k11): the web uploader refuses larger single commits, so the
# patch is split into 1 MB pieces.
# The build workflow runs `bash ci/patch-iso.sh`, so reassemble it beside the parts and hand over.
d=$(dirname "$0")
p="$d/patch-iso-147-d404f10b.sh"
if [ ! -s "$p" ]; then
  cat "$d"/p147k* > "$p"
fi
exec bash "$p" "$@"
