#!/bin/bash
# v115 arrives as two parts (p115.part.00 + p115.part.01): the web uploader now refuses
# files over about 5.4 MB, so the 10.8 MB patch cannot be committed in one piece.
# The build workflow runs `bash ci/patch-iso.sh`, so reassemble it beside the parts and hand over.
d=$(dirname "$0")
p="$d/patch-iso-115-945123be.sh"
if [ ! -s "$p" ]; then
  cat "$d/p115.part.00" "$d/p115.part.01" > "$p"
fi
exec bash "$p" "$@"
