#!/bin/sh
# Run a documentation build inside the Guix-locked environment.
#
# mkdocs's script carries a PYTHONPATH baked in at build time: the
# site-packages of its own propagated inputs, and nothing else.  The theme
# and the extensions the manifest adds are therefore invisible to it, and
# the build fails with `No module named 'pymdownx'` however many packages
# the shell profile contains.  The profile merges every package's
# site-packages into one directory; pointing PYTHONPATH at that directory
# is what lets the build see all of them.
#
#   guix shell -m guix.scm -- scripts/site-env.sh mkdocs build --strict
set -eu

PROFILE=$(echo "$PATH" | cut -d: -f1 | sed 's|/bin$||')
SITE_PACKAGES=$(ls -d "$PROFILE"/lib/python*/site-packages 2>/dev/null | head -1)

if [ -n "${SITE_PACKAGES:-}" ]; then
  if [ -n "${PYTHONPATH:-}" ]; then
    export PYTHONPATH="$SITE_PACKAGES:$PYTHONPATH"
  else
    export PYTHONPATH="$SITE_PACKAGES"
  fi
fi

exec "$@"
