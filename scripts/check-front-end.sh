#!/bin/sh
# Compile the console front end and fail on a compiler warning.
#
# Guile warns rather than errors when it cannot check a call: a named
# `let loop' invoked with the wrong number of arguments is a warning at
# compile time and a page error the moment that branch runs.  One such sat in
# page-source since the substitute list was written; nothing failed, because
# the warning went to a log nobody reads and the branch it broke was only
# reached by removing every substitute server and asking to remove another.
#
# Read alone cannot see it -- scripts/check-syntax.scm reads forms on purpose
# and does not compile -- so this is the gate that can.
set -eu

out=$(guile -L . -c '(use-modules (gradus tui))' 2>&1) || {
  printf '%s\n' "$out"
  exit 1
}
printf '%s\n' "$out"

case $out in
  *": warning:"*)
    echo "FAIL: the console front end compiles with warnings" >&2
    exit 1 ;;
esac

echo "front end compiles clean"
