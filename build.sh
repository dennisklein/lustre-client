#!/usr/bin/env bash
#
# Build Lustre client RPMs for Rocky Linux 9 in a mock chroot.
#
# Run as a user in the "mock" group on a Fedora host (or in the container
# from Containerfile). The result goes to $OUTDIR.
#
# Settings (environment variables):
#   LUSTRE_GIT      Lustre git repository
#   LUSTRE_REF      Git tag or branch to build
#   KERNEL_VERSION  Target kernel (uname -r of the Rocky 9 clients)
#   MOCK_CONFIG     Mock config name or path to a .cfg file
#   OUTDIR          Output directory for the RPMs and logs
#
set -euo pipefail

topdir=$(cd "$(dirname "$0")" && pwd)

: "${LUSTRE_GIT:=https://github.com/lustre/lustre-release.git}"
: "${LUSTRE_REF:=v2_15_8}"
: "${KERNEL_VERSION:=5.14.0-741.36.1.el9_9.x86_64}"
: "${MOCK_CONFIG:=rocky-9-x86_64}"
: "${OUTDIR:=$topdir/out}"

kdir=/usr/src/kernels/$KERNEL_VERSION
mock=(mock --root "$MOCK_CONFIG")

# Build dependencies of a client-only build that lustre.spec does not list.
extra_deps=(keyutils-libs-devel libmount-devel)

workdir=$(mktemp -d)
trap 'rm -rf "$workdir"' EXIT

log() { printf '\n==> %s\n' "$*"; }

log "Fetch Lustre $LUSTRE_REF and apply patches"
# fetch + checkout instead of "clone --branch": works for tags and branches
# without warnings about annotated tags.
git init --quiet "$workdir/src"
git -C "$workdir/src" fetch --quiet --depth 1 "$LUSTRE_GIT" "$LUSTRE_REF"
git -C "$workdir/src" -c advice.detachedHead=false checkout --quiet FETCH_HEAD
shopt -s nullglob
patches=("$topdir"/patches/*.patch)
shopt -u nullglob
if ((${#patches[@]})); then
	# Throw-away commits: ignore the user's signing and hook settings.
	git -C "$workdir/src" \
		-c user.name=lustre-client-build -c user.email=build@localhost \
		-c commit.gpgsign=false -c core.hooksPath=/dev/null \
		am --quiet "${patches[@]}"
fi
git -C "$workdir/src" log --oneline -n $((${#patches[@]} + 1))
# Export without .git: LUSTRE-VERSION-GEN then uses the release version.
git -C "$workdir/src" archive --format=tar.gz --prefix=lustre-release/ \
	--output="$workdir/lustre-release.tar.gz" HEAD

log "Build the source RPM"
# configure generates lustre.spec, thus "make srpm" runs in the chroot.
# Lustre 2.15 configure runs the kernel checks also with --disable-modules,
# thus it needs the kernel headers here too.
"${mock[@]}" --init
"${mock[@]}" --install autoconf automake libtool make gcc flex bison \
	libyaml-devel libnl3-devel zlib-devel krb5-devel openssl-devel \
	libselinux-devel "kernel-devel-$KERNEL_VERSION" "${extra_deps[@]}"
"${mock[@]}" --copyin "$workdir/lustre-release.tar.gz" /builddir/
"${mock[@]}" --unpriv --chroot -- bash -euc '
	kdir=$1
	cd /builddir
	rm -rf lustre-release srpm
	tar -xzf lustre-release.tar.gz
	cd lustre-release
	sh autogen.sh
	./configure --enable-client --disable-server --with-linux="$kdir"
	make srpm
	mkdir ../srpm
	mv lustre-*.src.rpm ../srpm/lustre.src.rpm
' srpm "$kdir"
"${mock[@]}" --copyout /builddir/srpm/lustre.src.rpm "$workdir/"

log "Build the client RPMs for kernel $KERNEL_VERSION"
# lustre.spec finds the kernel headers via /lib/modules/<kver>/build, which
# the kernel package provides. Thus install kernel and kernel-devel of the
# same version and give kver explicitly: else kmodtool uses "uname -r".
mkdir -p "$OUTDIR"
"${mock[@]}" --rebuild "$workdir/lustre.src.rpm" \
	--resultdir "$OUTDIR" \
	--additional-package "kernel-$KERNEL_VERSION" \
	--additional-package "kernel-devel-$KERNEL_VERSION" \
	"${extra_deps[@]/#/--additional-package=}" \
	--define "kver $KERNEL_VERSION" \
	--without servers \
	--without ldiskfs \
	--without zfs \
	--without mpi \
	--without snmp \
	--with gss \
	--with gss_keyring

log "Result in $OUTDIR"
ls -1 "$OUTDIR"/*.rpm
