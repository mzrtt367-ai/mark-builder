#!/bin/bash
# v143 arrives as 12 parts (p143k00..p143k11): the web uploader refuses larger single commits, so the
# patch is split into 1 MB pieces.
# The build workflow runs `bash ci/patch-iso.sh`, so reassemble it beside the parts and hand over.
d=$(dirname "$0")
p="$d/patch-iso-143-44bddda2.sh"
if [ ! -s "$p" ]; then
  cat "$d"/p143k* > "$p"
fi
exec bash "$p" "$@"
