#!/bin/bash
# v127 arrives as 12 parts (p127k00..p127k11): the web uploader refuses larger single commits, so the
# 11.3 MB patch is split into 1 MB pieces.
# The build workflow runs `bash ci/patch-iso.sh`, so reassemble it beside the parts and hand over.
d=$(dirname "$0")
p="$d/patch-iso-127-42744abc.sh"
if [ ! -s "$p" ]; then
  cat "$d/p127k00" "$d/p127k01" "$d/p127k02" "$d/p127k03" "$d/p127k04" "$d/p127k05" "$d/p127k06" "$d/p127k07" "$d/p127k08" "$d/p127k09" "$d/p127k10" "$d/p127k11" > "$p"
fi
exec bash "$p" "$@"
