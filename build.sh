#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Builds out/dhejavu.img, a bootable USB image. Needs podman or docker; no root.
# The container runs image/make-image.sh, which builds the programs with cmake.
set -e
cd "$(dirname "$0")"
mkdir -p out
if command -v podman >/dev/null; then
    engine=podman user=
else
    engine=docker user="--user $(id -u):$(id -g)"
fi
commit=$(./commit.sh)   # goes into the image and its reports
$engine build -t dhejavu-build -f image/Containerfile image
$engine run --rm $user --network none -e "COMMIT=$commit" --security-opt label=disable \
    -v "$PWD:/src:ro" -v "$PWD/out:/out" dhejavu-build bash /src/image/make-image.sh
echo "Built $PWD/out/dhejavu.img from commit $commit"
