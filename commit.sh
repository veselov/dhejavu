#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Prints the commit of this source tree, for the reports. $COMMIT overrides it: build.sh sets that,
# because the build container has no git.
[ -z "$COMMIT" ] || { echo "$COMMIT"; exit; }
cd "$(dirname "$0")" || exit
# a copy inside some other git repository does not count
if id=$(git rev-parse --verify HEAD 2>/dev/null) && [ -z "$(git rev-parse --show-prefix)" ]; then
    [ -z "$(git status --porcelain)" ] || id="$id, with uncommitted changes"
    echo "$id"
else
    echo "(unknown)"
fi
