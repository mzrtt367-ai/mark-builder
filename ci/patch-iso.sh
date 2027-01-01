#!/bin/bash
# v139 arrives as 12 parts (p139k00..p139k11): the web uploader refuses larger single commits, so the
# 11.3 MB patch is split into 1 MB pieces.
# The build workflow runs `bash ci/patch-iso.sh`, so reassemble it beside the parts and hand over.
d=$(dirname "$0")
p="$d/patch-iso-139-3bab059d.sh"
if [ ! -s "$p" ]; then
  cat "$d"/p139k* > "$p"
fi
exec bash "$p" "$@"
