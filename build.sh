#!/usr/bin/env bash
# Copyright (C) 2024-2026 Swissmakers GmbH
# Author: Michael André Reber
# License: AGPL-3.0-or-later
# https://github.com/getmatinee/matinee
#
# Builds the Matinee RPMs

set -euo pipefail

cd "$(dirname "$0")"

NODE_VERSION="${NODE_VERSION:-24.21.0}"

DISTRO=el9
ARCH="$(uname -m)"
SOURCE=""
TAG=""

usage() {
    echo "usage: $0 [--source /path|local | --tag vX.Y.Z] [--distro el9|el10] [--arch x86_64|aarch64]" >&2
    exit 1
}

while [ $# -gt 0 ]; do
    case "$1" in
        --source) SOURCE="$2"; shift 2 ;;
        --tag) TAG="$2"; shift 2 ;;
        --distro) DISTRO="$2"; shift 2 ;;
        --arch) ARCH="$2"; shift 2 ;;
        *) usage ;;
    esac
done
[ -z "$SOURCE" ] || [ -z "$TAG" ] || usage
[ -n "$SOURCE" ] || [ -n "$TAG" ] || TAG="v$(cat VERSION)"

case "$DISTRO" in
    el9) base_image=rockylinux/rockylinux:9 ;;
    el10) base_image=rockylinux/rockylinux:10 ;;
    *) usage ;;
esac
case "$ARCH" in
    x86_64) podman_arch=amd64; node_arch=x64 ;;
    aarch64) podman_arch=arm64; node_arch=arm64 ;;
    *) usage ;;
esac

image="localhost/matinee-rpm-build:$DISTRO-$ARCH"
podman build --arch "$podman_arch" -t "$image" \
    --build-arg BASE_IMAGE="$base_image" \
    -f containers/Containerfile containers

if [ -n "$SOURCE" ]; then
    version="$(./fetch-source.sh --source "$SOURCE" | tail -1)"
else
    version="$(./fetch-source.sh --tag "$TAG" | tail -1)"
fi

nodetar="node-v${NODE_VERSION}-linux-${node_arch}.tar.xz"
sh SOURCES/fetch-node.sh "$NODE_VERSION" "$nodetar" SOURCES

. SOURCES/matinee-ffmpeg/versions.env
ffkey="$( (cat SOURCES/matinee-ffmpeg/build-el.sh SOURCES/matinee-ffmpeg/common.sh SOURCES/matinee-ffmpeg/versions.env; cat SOURCES/matinee-ffmpeg/patches/*) | sha256sum | cut -c1-8)"
ffmpegtar="matinee-ffmpeg-${FFMPEG_VERSION}-${ffkey}-${DISTRO}-${ARCH}.tar.zst"
mkdir -p cache
if [ ! -f "cache/$ffmpegtar" ]; then
    podman run --rm --arch "$podman_arch" -v "$PWD:/work:z" \
        -e FFMPEG_VERSION="$FFMPEG_VERSION" \
        -e PATCHDIR=/work/SOURCES/matinee-ffmpeg/patches \
        -e OUT="/work/cache/$ffmpegtar" \
        "$image" /work/SOURCES/matinee-ffmpeg/build-el.sh
fi
cp "cache/$ffmpegtar" SOURCES/

cp systemd/matinee-server.service systemd/matinee-web.service \
    config/matinee.conf config/matinee.sysusers config/matinee.tmpfiles \
    scripts/matinee-db-setup SOURCES/

mkdir -p out
podman run --rm --arch "$podman_arch" -v "$PWD:/work:z" "$image" \
    rpmbuild -bb /work/matinee.spec \
    --define "_topdir /work/rpmbuild" \
    --define "_sourcedir /work/SOURCES" \
    --define "_rpmdir /work/out" \
    --define "srcver $version" \
    --define "nodetar $nodetar" \
    --define "ffmpegtar $ffmpegtar"

echo "packages in out/$ARCH:"
ls -1 "out/$ARCH"
