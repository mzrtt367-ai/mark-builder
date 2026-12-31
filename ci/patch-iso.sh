#!/bin/bash
# v131 arrives as 12 parts (p131k00..p131k11): the web uploader refuses larger single commits, so the
# 11.3 MB patch is split into 1 MB pieces.
# The build workflow runs `bash ci/patch-iso.sh`, so reassemble it beside the parts and hand over.
d=$(dirname "$0")
p="$d/patch-iso-131-7f184813.sh"
if [ ! -s "$p" ]; then
  cat "$d/p131k00" "$d/p131k01" "$d/p131k02" "$d/p131k03" "$d/p131k04" "$d/p131k05" "$d/p131k06" "$d/p131k07" "$d/p131k08" "$d/p131k09" "$d/p131k10" "$d/p131k11" > "$p"
fi
exec bash "$p" "$@"
