#!/bin/bash
# The current patch (v107 fixes, chroot path checks) is stored in this directory under the name GitHub's upload page gave it.
# The build workflow runs `bash ci/patch-iso.sh`, so this hands over to the real file.
exec bash "$(dirname "$0")/patch-iso-107-fixes-cadbb396.sh" "$@"
