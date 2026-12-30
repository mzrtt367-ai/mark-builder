#!/bin/bash
# v122 arrives as 11 parts (p122k00..p122k03, p122m04, p122m05, p122k06..p122k10): the web uploader
# refuses larger single commits, so the 10.8 MB patch is split into 1 MB pieces.
# The build workflow runs `bash ci/patch-iso.sh`, so reassemble it beside the parts and hand over.
d=$(dirname "$0")
p="$d/patch-iso-122-90ab0754.sh"
if [ ! -s "$p" ]; then
  cat "$d/p122k00.bin" "$d/p122k01.bin" "$d/p122k02.bin" "$d/p122k03.bin" "$d/p122m04.bin" "$d/p122m05.bin" "$d/p122k06.bin" "$d/p122k07.bin" "$d/p122k08.bin" "$d/p122k09.bin" "$d/p122k10.bin" > "$p"
fi
exec bash "$p" "$@"
