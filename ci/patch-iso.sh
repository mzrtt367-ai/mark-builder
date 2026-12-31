#!/bin/bash
# v125 arrives as 12 parts (p125k00..p125k08, p125m09, p125m10, p125k11): the web uploader refuses
# larger single commits, so the 11.3 MB patch is split into 1 MB pieces.
# The build workflow runs `bash ci/patch-iso.sh`, so reassemble it beside the parts and hand over.
d=$(dirname "$0")
p="$d/patch-iso-125-c2c5a9d3.sh"
if [ ! -s "$p" ]; then
  cat "$d/p125k00" "$d/p125k01" "$d/p125k02" "$d/p125k03" "$d/p125k04" "$d/p125k05" "$d/p125k06" "$d/p125k07" "$d/p125k08" "$d/p125m09" "$d/p125m10" "$d/p125k11" > "$p"
fi
exec bash "$p" "$@"
