#!/usr/bin/env bash
# Copyright (C) 2024-2026 Swissmakers GmbH
# Author: Michael André Reber
# License: AGPL-3.0-or-later
# https://github.com/getmatinee/matinee
#
# Installs built RPMs in fresh systemd containers as the README describes and plays media, once on SQLite and once on PostgreSQL. Needs root

set -euo pipefail
cd "$(dirname "$0")/.."

distro="${1:-}"
packages="$(cd "${2:-out}" && pwd)"
case "$distro" in
    el9) image=docker.io/rockylinux/rockylinux:9-ubi-init ;;
    el10) image=docker.io/rockylinux/rockylinux:10-ubi-init ;;
    *) echo "usage: $0 el9|el10 [directory with the RPMs]" >&2; exit 1 ;;
esac

name="matinee-install-$distro"
trap 'podman rm -f "$name" >/dev/null 2>&1' EXIT
in_container() { podman exec "$name" bash -euc "$1"; }

# The first seconds after the boot have no systemd to ask, and the package timers would hold the lock
wait_for_boot() {
    for _ in $(seq 60); do
        case "$(podman exec "$name" systemctl is-system-running 2>/dev/null || true)" in
            running | degraded)
                podman exec "$name" systemctl stop dnf-makecache.timer dnf-makecache.service
                return
                ;;
        esac
        sleep 1
    done
    echo "error: the container did not finish its boot" >&2
    return 1
}

for database in sqlite postgres; do
    echo "== $distro on $database"
    podman rm -f "$name" >/dev/null 2>&1 || true
    podman run -d --name "$name" --privileged --systemd=always \
        -v "$packages:/packages:ro" -v "$PWD/tests:/tests:ro" "$image" /usr/sbin/init >/dev/null
    wait_for_boot
    in_container 'dnf -y -q install epel-release
        dnf -y -q install $(find /packages -name "matinee-*.rpm")
        mkdir -p /srv/media
        sed -i "s|^MEDIA_PATH=.*|MEDIA_PATH=/srv/media|" /etc/matinee/matinee.conf'
    if [ "$database" = postgres ]; then
        [ "$distro" != el9 ] || in_container 'dnf -y -q module enable postgresql:16'
        in_container 'dnf -y -q install postgresql-server
            postgresql-setup --initdb
            systemctl enable --now postgresql
            matinee-db-setup
            sed -i -E "/^host +all +all +(127\.0\.0\.1\/32|::1\/128)/s/[a-z0-9-]+$/scram-sha-256/" /var/lib/pgsql/data/pg_hba.conf
            systemctl reload postgresql'
    fi
    in_container 'systemctl enable --now matinee-server matinee-web'
    in_container '/usr/libexec/matinee/node /tests/install.mjs /usr/lib/matinee/ffmpeg/bin /srv/media' || {
        in_container 'journalctl --no-pager -u matinee-server -u matinee-web | tail -n 60' >&2
        exit 1
    }
    in_container 'journalctl --no-pager -u matinee-server | grep -m1 "Database: '"$database"'" >/dev/null' || {
        echo "error: the server did not run on $database" >&2
        exit 1
    }
done
