#!/bin/bash
# v144 arrives as 12 parts (p144k00..p144k11): the web uploader refuses larger single commits, so the
# patch is split into 1 MB pieces.
# The build workflow runs `bash ci/patch-iso.sh`, so reassemble it beside the parts and hand over.
d=$(dirname "$0")
p="$d/patch-iso-144-4f757f79.sh"
if [ ! -s "$p" ]; then
  cat "$d"/p144k* > "$p"
fi
exec bash "$p" "$@"
