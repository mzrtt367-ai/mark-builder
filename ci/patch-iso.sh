#!/bin/bash
# v128 arrives as 12 parts (p128k00..p128k11): the web uploader refuses larger single commits, so the
# 11.3 MB patch is split into 1 MB pieces.
# The build workflow runs `bash ci/patch-iso.sh`, so reassemble it beside the parts and hand over.
d=$(dirname "$0")
p="$d/patch-iso-128-99b1271f.sh"
if [ ! -s "$p" ]; then
  cat "$d/p128k00" "$d/p128k01" "$d/p128k02" "$d/p128k03" "$d/p128k04" "$d/p128k05" "$d/p128k06" "$d/p128k07" "$d/p128k08" "$d/p128k09r" "$d/p128k10r" "$d/p128k11" > "$p"
fi
exec bash "$p" "$@"
