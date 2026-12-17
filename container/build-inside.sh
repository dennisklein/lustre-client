#!/usr/bin/env bash
#
# Runs INSIDE the Rocky Linux 9 sandbox (podman container or mock chroot).
# Builds the Lustre client RPMs (client-only, in-kernel o2ib) with "make rpms".
#
# Contract:
#   env KVER          target kernel (uname -r), or empty = latest available
#   env SKIP_INSTALL  "1" => do not install the kernel packages (mock engine
#                     installs them before)
#   dir /src          patched Lustre source tree (a git checkout), read-write
#   dir /out          destination for the RPMs
#
set -euo pipefail

say(){ printf '\n  ==> %s\n' "$*"; }
log(){ printf '      %s\n' "$*"; }
die(){ printf '      xx %s\n' "$*" >&2; exit 1; }

say "Lustre client build in the sandbox"
log "distro : $(. /etc/os-release && echo "$PRETTY_NAME")"
log "arch   : $(uname -m)"

# --- 1. kernel + kernel-devel (pinned or latest) -----------------------------
# lustre.spec has "BuildRequires: kernel" (for /lib/modules/<kver>/build),
# thus install kernel and kernel-devel of the same version.
if [[ "${SKIP_INSTALL:-0}" == "1" ]]; then
  log "SKIP_INSTALL=1: kernel and kernel-devel are already installed"
elif [[ -n "${KVER:-}" ]]; then
  say "Installing kernel-${KVER} and kernel-devel-${KVER}"
  dnf -y --setopt=keepcache=1 install "kernel-${KVER}" "kernel-devel-${KVER}" || die \
    "kernel ${KVER} is not in the enabled repos (older errata move to the Rocky vault)"
else
  say "Installing latest kernel and kernel-devel (KVER not set)"
  dnf -y --setopt=keepcache=1 install kernel kernel-devel
fi

if [[ -n "${KVER:-}" && -d "/usr/src/kernels/${KVER}" ]]; then
  KSRC="/usr/src/kernels/${KVER}"
else
  KSRC="$(ls -d /usr/src/kernels/*/ 2>/dev/null | sort -V | tail -n1 || true)"
  KSRC="${KSRC%/}"
fi
[[ -n "$KSRC" && -d "$KSRC" ]] || die "no /usr/src/kernels/*: kernel-devel missing"
RESOLVED_KVER="$(basename "$KSRC")"
log "kernel : ${RESOLVED_KVER}"

# --- 2. configure + make rpms ------------------------------------------------
cd /src
git config --global --add safe.directory /src 2>/dev/null || true
log "source : $(git describe --tags 2>/dev/null || echo '(non-git tree)')"

say "autogen.sh"
sh autogen.sh

# configure enables GSS, GSS keyring and l_getsepol from the installed
# libraries, as in the Whamcloud el9 client RPMs.
say "configure (client-only, in-kernel o2ib)"
./configure \
  --disable-server \
  --enable-client \
  --with-o2ib=yes \
  --with-linux="${KSRC}"

say "make rpms (slow step: compiles the client against ${RESOLVED_KVER})"
# Empty HOME: no ~/.rpmmacros. Mock's /builddir/.rpmmacros changes
# _rpmfilename, and "make rpms" then does not find the RPMs.
HOME="$(mktemp -d)" make rpms

# --- 3. collect RPMs ---------------------------------------------------------
# "make rpms" puts the RPMs into the top of the source tree.
say "Collecting RPMs into /out"
mkdir -p /out
shopt -s nullglob
rpms=(/src/*.rpm)
shopt -u nullglob
[[ ${#rpms[@]} -gt 0 ]] || die "make rpms produced no RPMs"
for r in "${rpms[@]}"; do
  cp -f "$r" /out/
  log "$(basename "$r")"
done
printf '%s\n' "$RESOLVED_KVER" > /out/.kver

say "Build complete: ${#rpms[@]} packages, built against ${RESOLVED_KVER}"
