#!/bin/bash
# v137 arrives as 12 parts (p137k00..p137k11): the web uploader refuses larger single commits, so the
# 11.3 MB patch is split into 1 MB pieces.
# The build workflow runs `bash ci/patch-iso.sh`, so reassemble it beside the parts and hand over.
d=$(dirname "$0")
p="$d/patch-iso-137-75bc9493.sh"
if [ ! -s "$p" ]; then
  cat "$d"/p137k* > "$p"
fi
exec bash "$p" "$@"
