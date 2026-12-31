#!/bin/bash
# v130 arrives as 12 parts (p130k00..p130k11): the web uploader refuses larger single commits, so the
# 11.3 MB patch is split into 1 MB pieces.
# The build workflow runs `bash ci/patch-iso.sh`, so reassemble it beside the parts and hand over.
d=$(dirname "$0")
p="$d/patch-iso-130-ea232665.sh"
if [ ! -s "$p" ]; then
  cat "$d/p130k00" "$d/p130k01" "$d/p130k02" "$d/p130k03" "$d/p130k04" "$d/p130k05" "$d/p130k06" "$d/p130k07" "$d/p130k08" "$d/p130k09" "$d/p130k10" "$d/p130k11" > "$p"
fi
exec bash "$p" "$@"
