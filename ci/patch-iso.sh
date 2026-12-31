#!/bin/bash
# v126 arrives as 12 parts (p126k00..p126k06, p126n07, p126k08..p126k11): the web uploader refuses
# larger single commits, so the 11.3 MB patch is split into 1 MB pieces.
# The build workflow runs `bash ci/patch-iso.sh`, so reassemble it beside the parts and hand over.
d=$(dirname "$0")
p="$d/patch-iso-126-ddda28e4.sh"
if [ ! -s "$p" ]; then
  cat "$d/p126k00" "$d/p126k01" "$d/p126k02" "$d/p126k03" "$d/p126k04" "$d/p126k05" "$d/p126k06" "$d/p126n07" "$d/p126k08" "$d/p126k09" "$d/p126k10" "$d/p126k11" > "$p"
fi
exec bash "$p" "$@"
