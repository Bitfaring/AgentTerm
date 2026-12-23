#!/usr/bin/env bash
# For the workflows: says "true" when a pull request changes a file whose path the pattern finds, and
# always for anything but a pull request. Needs a checkout with the merge's parents (fetch-depth: 2).
#
#   scripts/has-changed.sh '^client/apple/'
set -euo pipefail

if [ "${GITHUB_EVENT_NAME:-}" != pull_request ]; then
  echo true
  exit 0
fi
# Both names of a file that was moved.
files="$(git diff --name-only --no-renames HEAD^1 HEAD)"
if grep -qE "$1" <<<"$files"; then echo true; else echo false; fi
