#!/bin/bash
# v129 arrives as 12 parts (p129k00..p129k11): the web uploader refuses larger single commits, so the
# 11.3 MB patch is split into 1 MB pieces.
# The build workflow runs `bash ci/patch-iso.sh`, so reassemble it beside the parts and hand over.
d=$(dirname "$0")
p="$d/patch-iso-129-9a2140a7.sh"
if [ ! -s "$p" ]; then
  cat "$d/p129k00" "$d/p129k01" "$d/p129k02" "$d/p129k03" "$d/p129k04" "$d/p129k05" "$d/p129k06" "$d/p129k07" "$d/p129k08" "$d/p129k09" "$d/p129k10" "$d/p129k11" > "$p"
fi
exec bash "$p" "$@"
