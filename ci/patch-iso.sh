#!/bin/bash
# v138 arrives as 12 parts (p138k00..p138k11): the web uploader refuses larger single commits, so the
# 11.3 MB patch is split into 1 MB pieces.
# The build workflow runs `bash ci/patch-iso.sh`, so reassemble it beside the parts and hand over.
d=$(dirname "$0")
p="$d/patch-iso-138-a07670d9.sh"
if [ ! -s "$p" ]; then
  cat "$d"/p138k* > "$p"
fi
exec bash "$p" "$@"
