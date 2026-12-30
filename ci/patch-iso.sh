#!/bin/bash
# The current patch (v113: themes, screenshots, catalog fix) is stored in this directory under the name GitHub's upload page gave it.
# The build workflow runs `bash ci/patch-iso.sh`, so this hands over to the real file.
exec bash "$(dirname "$0")/patch-iso-113-d3c9ad64.sh" "$@"
