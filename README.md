# matinee-rpm

RPM packaging for [Matinee](https://github.com/getmatinee/matinee). Builds native packages for Enterprise Linux 9 and 10 (RHEL, Rocky, Alma) on x86_64 and aarch64, as an alternative to the container deployment.

One build produces two packages:

| Package | Contents |
|---------|----------|
| `matinee-server` | The Go backend (API, transcoding, scanning) on port 8080, with Matinee's patched FFmpeg bundled under `/usr/lib/matinee/ffmpeg` |
| `matinee-web` | The web interface on port 3000, with a bundled Node.js runtime |

Matinee cannot run on a distro ffmpeg: the transcode throttle depends on the pause patch carried by [matinee-ffmpeg](https://github.com/getmatinee/matinee-ffmpeg), which owns the recipe and patches. The patched build therefore ships inside the matinee-server package under a private prefix and never collides with a system ffmpeg.

The FFmpeg build compiles x264, x265, SVT-AV1, zimg and chromaprint from source and links them statically, and on x86_64 also the Intel oneVPL dispatcher `libvpl`, so the package needs no RPM Fusion repository. Every other codec library resolves as a normal RPM dependency, which is why the target machine needs EPEL enabled.

## Building

### Prerequisites

- podman 4 or newer on the build host.
- For cross-building aarch64 on x86_64: qemu-user-static with binfmt registration. Verify it with `podman run --rm --arch arm64 docker.io/library/alpine uname -m`, which must print `aarch64`.
- Network access. The build downloads Go modules, npm packages and the pinned Node.js tarball.
- Roughly 10 GB of free disk for the build container images, sources and caches.

### Usage

```
./build.sh --tag v2.3.0 --distro el9 --arch x86_64
./build.sh --source /path/to/matinee --distro el10 --arch aarch64
./build.sh --source local
```

`--tag` clones the tag from GitHub; `--source` builds from a local checkout instead, and the keyword `local` resolves to the workspace this repository sits in. Without either flag the tag `v$(cat VERSION)` is built. `--distro` accepts `el9` (the default) and `el10`; `--arch` accepts `x86_64` and `aarch64` and defaults to the host architecture.

Tunables:

| Variable | Where | Default | Effect |
|----------|-------|---------|--------|
| `NODE_VERSION` | build.sh environment | 24.21.0 | Node.js runtime bundled into matinee-web |
| `FFMPEG_REF` | fetch-source.sh environment | `7d045d82b547a1fbaa85a1d51e982a18f5f2f90a` | Reviewed matinee-ffmpeg commit for `--tag` builds |
| `REPO_BASE` | fetch-source.sh environment | `https://github.com/getmatinee` | base URL the component repos are cloned from |

The Go toolchain is pinned as the `GO_VERSION` build argument in `containers/Containerfile` and is not plumbed through build.sh; edit the Containerfile to change it.

### Build times and the ffmpeg cache

The first build per distro/arch compiles the patched FFmpeg, which takes hours natively and far longer under qemu; later builds finish in minutes. The result lands in `cache/` as `matinee-ffmpeg-<version>-<key>-<distro>-<arch>.tar.zst`, where `<key>` is the first eight characters of a SHA-256 over the matinee-ffmpeg build script, `common.sh`, `versions.env` and the patch series, so the cache invalidates itself whenever any ffmpeg input changes. Delete the tarball to force a rebuild.

Neither `cache/` nor `SOURCES/` is pruned automatically: superseded ffmpeg tarballs (about 33 MB each) and old Node tarballs accumulate until you remove them by hand.

### Verification

Packages land in `out/<arch>/`, for example:

```
out/x86_64/matinee-server-2.3.0-1.el9.x86_64.rpm
out/x86_64/matinee-web-2.3.0-1.el9.x86_64.rpm
```

1. Check the server entrypoint: `rpm -qpl out/x86_64/matinee-server-*.rpm | grep libexec` must list `/usr/libexec/matinee/matinee-server`.
2. Check the dependency set with `rpm -qpR out/x86_64/matinee-server-*.rpm`.
3. After installing on a target machine, run `/usr/lib/matinee/ffmpeg/bin/ffmpeg -version | head -1`; the banner must mention Matinee.

When a build fails, `rpmbuild/BUILDROOT` keeps the staged install tree of the last run for inspection.

### CI and releases

`.github/workflows/build.yml` runs on pushes to `dev` and `main`, on pull requests to `dev`, on `v*` tags and by hand. It runs the same build.sh over the full matrix, el9 and el10 on x86_64 and aarch64, with the aarch64 jobs on native `ubuntu-24.04-arm` runners. The ffmpeg cache travels through actions/cache with a per-run key and a restore-keys prefix, so every job restores the newest cache and saves an updated one. A branch build packages the release named in `VERSION` and keeps the result as a workflow artifact, so the tag of that release must exist in matinee-server and matinee-web. Every run then installs the packages in fresh systemd containers with `tests/install.sh`, creates an account and plays media, once on SQLite and once on PostgreSQL. `sudo tests/install.sh el9 out` runs the same test on your own build and needs Podman. On a tag push, the release job attaches the RPMs and a `SHA256SUMS` file to the GitHub release. The release sequence is described under Versioning.

The packages on the GitHub release are not GPG-signed, and neither the build nor the workflow has a signing step. The release carries `provenance.jsonl`, which proves that this workflow built the files, and the package repository checks it before it signs them. To sign built packages locally, use `rpm --addsign`.

## Installing

The package repository <https://repo.swissmakers.ch/matinee/> has the same packages, signed and with updates through `dnf upgrade`:

```
dnf install epel-release
curl -fsSL -o /etc/yum.repos.d/matinee.repo https://repo.swissmakers.ch/matinee/matinee.repo
rpm --import https://repo.swissmakers.ch/matinee/matinee.asc
dnf install matinee-server matinee-web
```

To install the files of a release or of your own build instead:

```
dnf install epel-release
dnf install ./matinee-server-*.rpm ./matinee-web-*.rpm
```

Set `MEDIA_PATH` in `/etc/matinee/matinee.conf` to your media directory, then start:

```
systemctl enable --now matinee-server matinee-web
```

The server creates its embedded SQLite database at `/var/lib/matinee/matinee.db` on first start.

Change detection follows a media directory on a local disk with one inotify watch per folder, counted against `fs.inotify.max_user_watches` of the `matinee` user. Kernels 5.11 and newer size that limit from the RAM, and the package does not change it. When the admin banner reports that a library ran out of watches, raise the limit as described in [DEPLOYMENT.md](https://github.com/getmatinee/matinee/blob/main/docs/DEPLOYMENT.md#troubleshooting). NFS and SMB mounts are compared every few minutes instead and need no watches.

The web interface answers on port 3000 and talks to the API on port 8080; open both in firewalld or put a reverse proxy in front (route `/api` to 8080 and everything else to 3000).

The server announces itself on the local network with multicast DNS, so the phone and TV apps offer it on their connect screen without an address. The announcement needs UDP port 5353 inbound. Allow the mDNS service in firewalld:

```
firewall-cmd --permanent --add-service=mdns
firewall-cmd --reload
```

The commands assume firewalld manages the zone of the network the apps use, and each prints `success`. To switch the announcement off instead, open **Server settings -> General -> Home network** in the web interface.

Data lives in `/var/lib/matinee` (including the SQLite database `matinee.db` and its WAL files `matinee.db-wal` and `matinee.db-shm`), caches in `/var/cache/matinee`, and both services run as the `matinee` system user, which must be able to read the media. For NVIDIA transcoding install the proprietary driver. VAAPI and Intel Quick Sync need the matinee user in the `video` and `render` groups, which the unit already grants. Quick Sync is available in the x86_64 packages only.

The service unit sets `ProtectHome=read-only`, so a media library under `/home` can be scanned and played but never receives NFO or artwork writeback. To lift that, create a drop-in with `systemctl edit matinee-server` containing:

```
[Service]
ProtectHome=off
```

The RPM and DEB packages ship the same unit, so this applies to both.

## Optional PostgreSQL backend

Matinee runs on its embedded SQLite database by default. Use PostgreSQL 15 or newer (18 recommended) instead when you already operate PostgreSQL or when the database should live on an external database server. Exactly one Matinee instance is active against a given database at any time. An active/passive standby setup is described in the database reference. The full reference for `DATABASE_URL` and `migrate-db` is [docs/DATABASE.md](https://github.com/getmatinee/matinee/blob/main/docs/DATABASE.md).

### Provisioning a local PostgreSQL server

Prerequisites:

- matinee-server is installed.
- EL9 only: the ungated default module stream still ships PostgreSQL 13, below the supported floor, so a newer stream must be enabled first. EL10 ships PostgreSQL 16 directly and needs no module command.

Procedure:

1. On EL9, enable a current module stream: `dnf module enable postgresql:16`. Skip this step on EL10.
2. Install the server: `dnf install postgresql-server`.
3. Initialize the cluster: `postgresql-setup --initdb`.
4. Start it: `systemctl enable --now postgresql`.
5. Provision the Matinee role and database: `matinee-db-setup`.
6. Open `/var/lib/pgsql/data/pg_hba.conf` and set the method of the `host` lines for `127.0.0.1/32` and `::1/128` to `scram-sha-256`. The Enterprise Linux default uses `ident` there, which rejects TCP password logins. `matinee-db-setup` writes a URL with the host `localhost`, which can resolve to either address.
7. Apply the change: `systemctl reload postgresql`.

Verification:

```
psql "$(grep '^DATABASE_URL=' /etc/matinee/matinee.conf | cut -d= -f2-)" -c 'select 1'
```

The query must return `1`. If you have existing SQLite data to keep, continue with the migration procedure below before restarting matinee-server; otherwise restart it now.

`matinee-db-setup` creates the `matinee` role and database, generates a random password and writes `DATABASE_URL` into `/etc/matinee/matinee.conf` (mode 0640, root:matinee), which is the only place the password is stored. It requires the PostgreSQL server to be running and refuses versions older than 15. If the role already exists, it leaves the password unchanged and tells you to set `DATABASE_URL` yourself.

To rotate the password:

1. Set a new one: `sudo -u postgres psql -c "ALTER ROLE matinee PASSWORD 'new-password'"`.
2. Update the password inside `DATABASE_URL` in `/etc/matinee/matinee.conf`.
3. Restart: `systemctl restart matinee-server`.

### Moving data between SQLite and PostgreSQL

The procedure, its rollback and the package values for every step are in [migrate-db: moving between the backends](https://github.com/getmatinee/matinee/blob/main/docs/DATABASE.md#migrate-db-moving-between-the-backends). Stop the server with `systemctl stop matinee-server` before the copy and start it with `systemctl start matinee-server` afterwards. Run the command as the `matinee` user, because as root it creates files under `/var/lib/matinee` that the service can no longer write. `sudo` starts it without the service environment, so it needs both flags. It prints one line per copied table:

```
sudo -u matinee /usr/libexec/matinee/matinee-server migrate-db \
    --from sqlite:///var/lib/matinee/matinee.db \
    --to "$(grep '^DATABASE_URL=' /etc/matinee/matinee.conf | cut -d= -f2-)"
```

To move back to SQLite, move `/var/lib/matinee/matinee.db` and its `matinee.db-wal` and `matinee.db-shm` files aside, swap the two URLs, and comment `DATABASE_URL` out in `/etc/matinee/matinee.conf` before you start the server.

### Using a remote PostgreSQL server

Skip `matinee-db-setup`. Create the role and an empty database on the remote server yourself, then set in `/etc/matinee/matinee.conf`:

```
DATABASE_URL=postgres://matinee:password@db.example.com:5432/matinee?sslmode=require
```

Keep `sslmode=require` for every connection that leaves the machine. Restart matinee-server afterwards. The migration above works unchanged with this URL.

## Backup

`/var/lib/matinee` also holds the metadata cache, branding and plugins, so it belongs in every backup regardless of the database backend.

With the SQLite backend:

1. Stop the server: `systemctl stop matinee-server`.
2. Copy `/var/lib/matinee/matinee.db`, and `matinee.db-wal` and `matinee.db-shm` if they exist.
3. Start the server: `systemctl start matinee-server`.

With the PostgreSQL backend, dump the database while the server keeps running:

```
sudo -u postgres pg_dump matinee > backup.sql
```

## Removing

Before removing the package or restoring a backup, keep a protected copy of `/etc/matinee/matinee.conf` together with the matching database backup. Matinee derives the encryption key for the stored metadata provider keys, the SMTP password, the invite codes and the two-factor secrets of every account from `JWT_SECRET`. Restoring the database with a different secret invalidates sessions, leaves those values unreadable and locks out every account that signs in with two factors.

`dnf remove matinee-server matinee-web` removes the programs. The package installs `/etc/matinee/matinee.conf` as a configuration file and the post-install step writes `JWT_SECRET` into it, so removal saves it as `/etc/matinee/matinee.conf.rpmsave`. `/var/lib/matinee` and `/var/cache/matinee` stay in place with the database, plugins, branding, artwork and caches. Delete them by hand to remove the data.

## SELinux

On enforcing hosts both services run in the `unconfined_service_t` domain, which the entrypoints under `/usr/libexec` provide through their `bin_t` label. No policy module ships and media paths need no semanage labeling. If you move `/var/lib/matinee` or `/var/cache/matinee` by hand, run `restorecon -Rv` on them afterwards.

Verification:

1. `ps -eZ | grep matinee` shows both processes in `unconfined_service_t`.
2. `ausearch -m avc -ts recent` shows no denials for matinee.

## Repository layout

| Path | Contents |
|------|----------|
| `matinee.spec` | The spec, with the subpackages server and web |
| `build.sh` | Entry point, runs everything in podman containers |
| `tests/` | The install test. `install.mjs` is the same file in the other packaging repositories |
| `fetch-source.sh` | Sources from a tag of the matinee-server and matinee-web repositories plus the pinned matinee-ffmpeg commit, or from a local workspace. It also copies matinee-web's `scripts/fetch-node.sh` to `SOURCES/`, which downloads the Node.js tarball and checks it against the release `SHASUMS256.txt` |
| `containers/` | The build container definition, parameterized by distro |
| `systemd/` | Service units |
| `config/` | The `matinee.conf` template, sysusers and tmpfiles |
| `scripts/` | `matinee-db-setup` |

The cached patched-FFmpeg stage runs `build-el.sh` from the matinee-ffmpeg checkout, so ffmpeg versions, patches and build flags are maintained in that repository, not here.

## Versioning

The package version is derived from `matinee-server/internal/product/product.go` in the fetched sources; the packaging repo cannot drift from it. `VERSION` here only pins the default tag for local builds. Packaging-only changes bump `Release:` in the spec. A release tags matinee-server and matinee-web with the same vX.Y.Z first, then this repo is tagged alike and CI builds from that tag; the default `FFMPEG_REF` pins the reviewed FFmpeg commit. Update that pin only after validating a replacement build.

## Support the project

Matinee is free software. You can support its maintenance through [GitHub Sponsors](https://github.com/sponsors/getmatinee) or [Ko-fi](https://ko-fi.com/matinee). Building the apps from source is free of charge. The phone and tablet apps cost CHF 3 once in the Apple App Store and on Google Play, and the TV app is free of charge. See [Support the project](https://github.com/getmatinee/matinee#support-the-project).

## License

AGPL-3.0-or-later, like Matinee itself. The bundled FFmpeg build is GPL-3.0-or-later (GPL with the version3 option, no nonfree components), so the matinee-server package is labeled `AGPL-3.0-or-later AND GPL-3.0-or-later` and stays redistributable.
