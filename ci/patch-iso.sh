#!/bin/bash
# The current patch (v114: wayland capture, theme qdbus, catalog check) is stored in this directory under the name GitHub's upload page gave it.
# The build workflow runs `bash ci/patch-iso.sh`, so this hands over to the real file.
exec bash "$(dirname "$0")/patch-iso-114-e10cecc0 (2).sh" "$@"
