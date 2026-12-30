#!/bin/bash
# v121 arrives as two parts (p121.part.00 + "p121.part (5).01"): the web uploader refuses
# files over about 5.4 MB, so the 10.8 MB patch cannot be committed in one piece.
# The build workflow runs `bash ci/patch-iso.sh`, so reassemble it beside the parts and hand over.
d=$(dirname "$0")
p="$d/patch-iso-121-b7e540eb.sh"
if [ ! -s "$p" ]; then
  cat "$d/p121.part.00" "$d/p121.part (5).01" > "$p"
fi
exec bash "$p" "$@"
