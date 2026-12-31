#!/bin/bash
# v132 arrives as 12 parts (p132k00..p132k11): the web uploader refuses larger single commits, so the
# 11.3 MB patch is split into 1 MB pieces.
# The build workflow runs `bash ci/patch-iso.sh`, so reassemble it beside the parts and hand over.
d=$(dirname "$0")
p="$d/patch-iso-132-f18fc2ed.sh"
if [ ! -s "$p" ]; then
  cat "$d/p132k00" "$d/p132k01" "$d/p132k02" "$d/p132k03" "$d/p132k04" "$d/p132k05" "$d/p132k06" "$d/p132k07" "$d/p132k08" "$d/p132k09" "$d/p132k10" "$d/p132k11" > "$p"
fi
exec bash "$p" "$@"
