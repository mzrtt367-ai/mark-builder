#!/bin/bash
# v146 arrives as 12 parts (p146k00..p146k11): the web uploader refuses larger single commits, so the
# patch is split into 1 MB pieces.
# The build workflow runs `bash ci/patch-iso.sh`, so reassemble it beside the parts and hand over.
d=$(dirname "$0")
p="$d/patch-iso-146-d06b779b.sh"
if [ ! -s "$p" ]; then
  cat "$d"/p146k* > "$p"
fi
exec bash "$p" "$@"
