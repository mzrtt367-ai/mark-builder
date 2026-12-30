#!/bin/bash
# v124 arrives as 12 parts (p124k00..p124k11): the web uploader refuses larger single commits,
# so the 11.3 MB patch is split into 1 MB pieces.
# The build workflow runs `bash ci/patch-iso.sh`, so reassemble it beside the parts and hand over.
d=$(dirname "$0")
p="$d/patch-iso-124-9354b28a.sh"
if [ ! -s "$p" ]; then
  cat "$d/p124k00" "$d/p124k01" "$d/p124k02" "$d/p124k03" "$d/p124k04" "$d/p124k05" "$d/p124k06" "$d/p124k07" "$d/p124k08" "$d/p124k09" "$d/p124k10" "$d/p124k11" > "$p"
fi
exec bash "$p" "$@"
