# Copyright (C) 2024-2026 Swissmakers GmbH
# Author: Michael André Reber
# License: AGPL-3.0-or-later
# https://github.com/getmatinee/matinee
#
# Builds matinee-server and matinee-web from one source tarball. build.sh defines srcver, nodetar and ffmpegtar

%global libdir_matinee %{_prefix}/lib/matinee

%global debug_package %{nil}
%global _build_id_links none
%undefine __brp_mangle_shebangs

Name:           matinee
Version:        %{srcver}
Release:        1%{?dist}
Summary:        Self-hosted media server
License:        AGPL-3.0-or-later
URL:            https://github.com/getmatinee/matinee
ExclusiveArch:  x86_64 aarch64

Source0:        matinee-src.tar.gz
Source1:        %{nodetar}
Source2:        %{ffmpegtar}
Source10:       matinee-server.service
Source11:       matinee-web.service
Source12:       matinee.conf
Source13:       matinee.sysusers
Source14:       matinee.tmpfiles
Source15:       matinee-db-setup

BuildRequires:  systemd-rpm-macros
BuildRequires:  zstd

%description
Matinee is a self-hosted, private media server for movies, series, music and
audiobooks. Built as the matinee-server and matinee-web packages.

%package server
Summary:        Matinee API server with bundled FFmpeg
License:        AGPL-3.0-or-later AND GPL-3.0-or-later
Suggests:       postgresql-server >= 15
%{?sysusers_requires_compat}
%{?systemd_requires}

%description server
The Matinee backend. It serves the REST API and handles transcoding, library
scanning and metadata.
Bundles Matinee's patched FFmpeg with pause support, NVDEC/NVENC, CUDA filters,
VAAPI, tone mapping under %{libdir_matinee}/ffmpeg, off the system PATH,
so it never conflicts with a distro ffmpeg. Uses an embedded SQLite
database at /var/lib/matinee/matinee.db by default. Set DATABASE_URL to
use PostgreSQL 15 or newer instead. matinee-db-setup provisions a local
one.

%package web
Summary:        Matinee web interface
Requires:       matinee-server = %{version}-%{release}
%{?systemd_requires}

%description web
The Matinee web interface, served by a bundled Node.js runtime on port 3000.

%prep
%setup -q

%build
cd matinee-server
CGO_ENABLED=0 go build -trimpath -buildvcs=false -o matinee-server ./cmd/server
cd ..

tar --no-same-owner -xf %{SOURCE1}
export PATH="$PWD/$(basename %{SOURCE1} .tar.xz)/bin:$PATH"
cd matinee-web
export NEXT_TELEMETRY_DISABLED=1
npm ci
npm run build

%install
# Entrypoints live under /usr/libexec for the bin_t label, since a lib_t one keeps the service in init_t, which cannot create the database
install -D -m 0755 matinee-server/matinee-server %{buildroot}%{_libexecdir}/matinee/matinee-server

sh matinee-web/scripts/install-standalone.sh %{buildroot}%{libdir_matinee}/web

# Next traces every sharp variant, and the musl ones cannot load against glibc and confuse the dependency generator
rm -rf %{buildroot}%{libdir_matinee}/web/node_modules/@img/*musl*

install -D -m 0755 "$(basename %{SOURCE1} .tar.xz)/bin/node" \
    %{buildroot}%{_libexecdir}/matinee/node

install -d %{buildroot}%{libdir_matinee}/ffmpeg
tar --no-same-owner --zstd -xf %{SOURCE2} -C %{buildroot}%{libdir_matinee}/ffmpeg

install -D -m 0640 %{SOURCE12} %{buildroot}%{_sysconfdir}/matinee/matinee.conf
install -D -m 0644 %{SOURCE10} %{buildroot}%{_unitdir}/matinee-server.service
install -D -m 0644 %{SOURCE11} %{buildroot}%{_unitdir}/matinee-web.service
install -D -m 0644 %{SOURCE13} %{buildroot}%{_sysusersdir}/matinee.conf
install -D -m 0644 %{SOURCE14} %{buildroot}%{_tmpfilesdir}/matinee.conf
install -D -m 0755 %{SOURCE15} %{buildroot}%{_bindir}/matinee-db-setup

%pre server
%sysusers_create_compat %{SOURCE13}

%post server
%systemd_post matinee-server.service
%tmpfiles_create %{_tmpfilesdir}/matinee.conf
if grep -q '^JWT_SECRET=$' %{_sysconfdir}/matinee/matinee.conf 2>/dev/null; then
    secret="$(tr -dc 'a-f0-9' < /dev/urandom | head -c 64)"
    sed -i "s|^JWT_SECRET=$|JWT_SECRET=$secret|" %{_sysconfdir}/matinee/matinee.conf
fi

%preun server
%systemd_preun matinee-server.service

%postun server
%systemd_postun_with_restart matinee-server.service

%post web
%systemd_post matinee-web.service

%preun web
%systemd_preun matinee-web.service

%postun web
%systemd_postun_with_restart matinee-web.service

%files server
%license LICENSE
%dir %{_libexecdir}/matinee
%{_libexecdir}/matinee/matinee-server
%dir %{libdir_matinee}
%{libdir_matinee}/ffmpeg
%dir %attr(0750,root,matinee) %{_sysconfdir}/matinee
%config(noreplace) %attr(0640,root,matinee) %{_sysconfdir}/matinee/matinee.conf
%{_unitdir}/matinee-server.service
%{_sysusersdir}/matinee.conf
%{_tmpfilesdir}/matinee.conf
%{_bindir}/matinee-db-setup

%files web
%license LICENSE
%dir %{_libexecdir}/matinee
%{_libexecdir}/matinee/node
%dir %{libdir_matinee}
%{libdir_matinee}/web
%{_unitdir}/matinee-web.service

%changelog
* Mon Nov 09 2026 Michael André Reber <feedback@get-matinee.com> - 2.3.0-1
- Initial native packaging
