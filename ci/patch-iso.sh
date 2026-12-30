#!/bin/bash
# v118 arrives as two parts (p118.part.00 + p118.part.01): the web uploader now refuses
# files over about 5.4 MB, so the 10.8 MB patch cannot be committed in one piece.
# The build workflow runs `bash ci/patch-iso.sh`, so reassemble it beside the parts and hand over.
d=$(dirname "$0")
p="$d/patch-iso-118-58900151.sh"
if [ ! -s "$p" ]; then
  cat "$d/p118.part.00" "$d/p118.part.01" > "$p"
fi
exec bash "$p" "$@"
