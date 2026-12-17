#!/usr/bin/env bash
#
# build.sh: build pre-built Lustre client RPMs (kmod-lustre-client,
# lustre-client) for Rocky Linux 9 from a Lustre git ref plus patches/.
#
# The build runs in a Rocky 9 sandbox: a mock chroot (default) or a podman
# container. Both run the same recipe, container/build-inside.sh.
#
# Caches:
#   * Lustre clone  -> .cache/lustre-release (full clone, fetched each run)
#   * builder image -> content-addressed tag (podman)
#   * dnf packages  -> .cache/dnf (podman) / mock root cache (mock)
#   * RPM build     -> skipped when output/ matches engine+source+patches+kernel
#
# Usage:  ./build.sh [options] [command]
#
# Commands: all (default) | image | source | build | repo | shell | env |
#           clean | distclean
# Options:  --engine mock|podman  --kver KVER  --ref REF  --base-image IMAGE
#           --force  --rebuild-image
#
# Settings also come from ./build.conf and the environment, see
# build.conf.example.
set -euo pipefail

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cd "$REPO_ROOT"

# ------------------------------------------------------------------ settings
[[ -f "$REPO_ROOT/build.conf" ]] && source "$REPO_ROOT/build.conf"

LUSTRE_GIT="${LUSTRE_GIT:-https://github.com/lustre/lustre-release.git}"
LUSTRE_REF="${LUSTRE_REF:-2.15.8}"                # tag, branch or commit
PATCH_DIR="${PATCH_DIR-$REPO_ROOT/patches}"       # empty = apply no patches
ENGINE="${ENGINE:-mock}"                          # mock | podman
KVER="${KVER-5.14.0-741.36.1.el9_9.x86_64}"       # empty = latest in the repos
MOCK_CONFIG="${MOCK_CONFIG:-rocky-9-x86_64}"
BASE_IMAGE="${BASE_IMAGE:-docker.io/rockylinux/rockylinux:9.9}"
OUTPUT_DIR="${OUTPUT_DIR:-$REPO_ROOT/output}"
CACHE_DIR="${CACHE_DIR:-$REPO_ROOT/.cache}"
FORCE=0
REBUILD_IMAGE=0

# Keep in sync with container/Containerfile (used by the mock engine).
DEPS=(rpm-build make gcc libtool automake autoconf pkgconf-pkg-config
      git flex bison patch which perl bc
      kernel-rpm-macros kernel-abi-stablelists createrepo_c
      libyaml-devel libnl3-devel libmount-devel libselinux-devel
      elfutils-libelf-devel python3-devel systemd-devel
      keyutils-libs-devel krb5-devel openssl-devel zlib-devel)

CLONE_DIR="$CACHE_DIR/lustre-release"   # git clone, patched
SRC_DIR="$CACHE_DIR/src"                # exported tree that the sandbox builds

# ------------------------------------------------------------------ output
if [[ -t 1 ]]; then B=$'\e[1m'; G=$'\e[32m'; Y=$'\e[33m'; R=$'\e[31m'; DIM=$'\e[2m'; N=$'\e[0m'
else B= G= Y= R= DIM= N=; fi
say(){  printf '\n%s==>%s %s%s%s\n' "$G" "$N" "$B" "$*" "$N"; }
log(){  printf '    %s\n' "$*"; }
skip(){ printf '    %s✓ %s (cached)%s\n' "$DIM" "$*" "$N"; }
warn(){ printf '%s!!  %s%s\n' "$Y" "$*" "$N" >&2; }
die(){  printf '%sxx  %s%s\n' "$R" "$*" "$N" >&2; exit 1; }
run(){  printf '    %s$ %s%s\n' "$DIM" "$*" "$N"; "$@"; }

need(){ command -v "$1" >/dev/null 2>&1 || die "command not found on host: $1"; }

# ------------------------------------------------------------------ helpers
# git for the throw-away clone: independent of the user's identity, signing
# and hook settings. Fixed committer and dates give reproducible commits.
lgit(){
  GIT_COMMITTER_NAME="lustre-client build" GIT_COMMITTER_EMAIL="build@localhost" \
  git -C "$CLONE_DIR" \
    -c user.name="lustre-client build" -c user.email="build@localhost" \
    -c commit.gpgsign=false -c core.hooksPath=/dev/null \
    -c advice.detachedHead=false "$@"
}

patch_files(){
  [[ -n "$PATCH_DIR" ]] || return 0
  shopt -s nullglob
  local f=("$PATCH_DIR"/*.patch)
  shopt -u nullglob
  ((${#f[@]})) && printf '%s\n' "${f[@]}"
  return 0
}
patch_hash(){
  local f; mapfile -t f < <(patch_files)
  if ((${#f[@]})); then cat "${f[@]}" | sha256sum | cut -c1-12; else echo none; fi
}
src_sha(){ git -C "$CLONE_DIR" rev-parse HEAD 2>/dev/null || echo none; }
stamp_value(){ printf '%s|%s|%s|%s\n' "$ENGINE" "$(src_sha)" "${KVER:-latest}" "$(patch_hash)"; }

image_tag(){
  local h
  h="$(cat container/Containerfile container/build-inside.sh <(printf '%s' "$BASE_IMAGE") \
        | sha256sum | cut -c1-12)"
  echo "lustre-client-builder:${h}"
}

# ------------------------------------------------------------------ source
ensure_clone(){
  mkdir -p "$CACHE_DIR"
  if [[ -d "$CLONE_DIR/.git" ]]; then
    skip "clone $CLONE_DIR"
  else
    need git
    run git clone --quiet --no-checkout "$LUSTRE_GIT" "$CLONE_DIR"
  fi
}

resolve_ref(){            # LUSTRE_REF -> commit: tag, then branch, then commit
  local c
  for c in "refs/tags/$LUSTRE_REF" "refs/remotes/origin/$LUSTRE_REF" "$LUSTRE_REF"; do
    lgit rev-parse --verify --quiet "$c^{commit}" && return 0
  done
  return 1
}

cmd_source(){
  ensure_clone
  say "Lustre source: $LUSTRE_REF"
  run lgit remote set-url origin "$LUSTRE_GIT"
  run lgit fetch --quiet --tags --force origin \
    || warn "git fetch failed (offline?): using the cached refs"
  local commit
  commit="$(resolve_ref)" || die "ref $LUSTRE_REF not found in $LUSTRE_GIT"
  run lgit checkout --quiet --force --detach "$commit"
  run lgit clean -fdxq

  local patches; mapfile -t patches < <(patch_files)
  if ((${#patches[@]})); then
    say "Applying patches"
    local p
    for p in "${patches[@]}"; do
      log "$(basename "$p")"
      lgit am --quiet --committer-date-is-author-date "$p" \
        || { lgit am --abort 2>/dev/null || true; die "patch $(basename "$p") does not apply onto $LUSTRE_REF"; }
    done
  else
    log "no patches"
  fi

  # Export a tree without .git for the sandbox. LUSTRE-VERSION-FILE keeps
  # the version that LUSTRE-VERSION-GEN would compute from git, e.g.
  # 2.15.8_1_gabcdef0 for tag 2.15.8 plus one patch.
  local version
  version="$(lgit describe --match '[0-9]*' --abbrev=7 HEAD 2>/dev/null | tr - _)" || true
  rm -rf "$SRC_DIR"
  mkdir -p "$SRC_DIR"
  lgit archive --format=tar HEAD | tar -x -C "$SRC_DIR"
  [[ -n "$version" ]] && echo "LUSTRE_VERSION = $version" > "$SRC_DIR/LUSTRE-VERSION-FILE"
  log "HEAD    : $(lgit log --oneline -1)"
  log "version : ${version:-<release default>}"
}

# ------------------------------------------------------------------ build
up_to_date(){
  [[ $FORCE -eq 0 ]] || return 1
  [[ -f "$OUTPUT_DIR/.build-stamp" ]] || return 1
  [[ "$(cat "$OUTPUT_DIR/.build-stamp")" == "$(stamp_value)" ]] || return 1
  compgen -G "$OUTPUT_DIR/kmod-lustre-client-*.rpm" >/dev/null || return 1
}

cmd_build(){
  cmd_source
  if up_to_date; then
    say "Build up to date"
    skip "$(basename "$OUTPUT_DIR")/ matches the stamp: use --force to build again"
    return 0
  fi
  rm -rf "$OUTPUT_DIR"
  mkdir -p "$OUTPUT_DIR"
  case "$ENGINE" in
    mock)   build_mock ;;
    podman) build_podman ;;
    *)      die "unknown engine: $ENGINE (use mock or podman)" ;;
  esac
  stamp_value > "$OUTPUT_DIR/.build-stamp"
}

build_mock(){
  need mock
  local mock=(mock --root "$MOCK_CONFIG")
  say "Building in a mock chroot ($MOCK_CONFIG)"
  log "kernel : ${KVER:-<latest available>}"
  run "${mock[@]}" --init
  local kpkgs=(kernel kernel-devel)
  [[ -n "$KVER" ]] && kpkgs=("kernel-$KVER" "kernel-devel-$KVER")
  run "${mock[@]}" --install "${DEPS[@]}" "${kpkgs[@]}"
  run "${mock[@]}" --chroot -- rm -rf /src /out
  run "${mock[@]}" --copyin "$SRC_DIR" /src
  run "${mock[@]}" --copyin container/build-inside.sh /usr/local/bin/build-inside
  run "${mock[@]}" --chroot -- env "KVER=$KVER" SKIP_INSTALL=1 bash /usr/local/bin/build-inside
  local tmp; tmp="$(mktemp -d)"
  run "${mock[@]}" --copyout /out "$tmp/out"
  cp -f "$tmp"/out/*.rpm "$tmp/out/.kver" "$OUTPUT_DIR/"
  rm -rf "$tmp"
}

cmd_image(){
  [[ "$ENGINE" == podman ]] || { log "the image is only for the podman engine"; return 0; }
  need podman
  local tag; tag="$(image_tag)"
  say "Builder image $tag"
  if [[ $REBUILD_IMAGE -eq 0 ]] && podman image exists "$tag"; then
    skip "image"
  else
    run podman build --build-arg "BASE_IMAGE=$BASE_IMAGE" -t "$tag" \
        -f container/Containerfile container/
  fi
}

build_podman(){
  need podman
  cmd_image
  mkdir -p "$CACHE_DIR/dnf"
  say "Building in a Rocky 9 container (podman)"
  log "kernel : ${KVER:-<latest available>}"
  # :Z relabels the bind mounts for SELinux. With rootless podman the files
  # in output/ belong to you.
  run podman run --rm \
    -v "$SRC_DIR:/src:Z" \
    -v "$OUTPUT_DIR:/out:Z" \
    -v "$CACHE_DIR/dnf:/var/cache/dnf:Z" \
    -e "KVER=$KVER" \
    "$(image_tag)"
}

# ------------------------------------------------------------------ repo
cmd_repo(){
  compgen -G "$OUTPUT_DIR/*.rpm" >/dev/null || die "no RPMs in $OUTPUT_DIR: run '$0 build' first"
  say "Creating dnf repository metadata in $OUTPUT_DIR"
  if [[ "$ENGINE" == podman ]]; then
    cmd_image
    run podman run --rm -v "$OUTPUT_DIR:/out:Z" --entrypoint createrepo_c "$(image_tag)" --update /out
  else
    need createrepo_c
    run createrepo_c --update "$OUTPUT_DIR"
  fi
}

# ------------------------------------------------------------------ misc
cmd_shell(){
  case "$ENGINE" in
    podman)
      cmd_image
      mkdir -p "$SRC_DIR" "$OUTPUT_DIR" "$CACHE_DIR/dnf"
      run podman run --rm -it \
        -v "$SRC_DIR:/src:Z" -v "$OUTPUT_DIR:/out:Z" -v "$CACHE_DIR/dnf:/var/cache/dnf:Z" \
        -e "KVER=$KVER" --entrypoint /bin/bash "$(image_tag)" ;;
    mock)
      run mock --root "$MOCK_CONFIG" --shell ;;
  esac
}

cmd_env(){
  say "Settings"
  printf '    %-12s %s\n' \
    LUSTRE_GIT  "$LUSTRE_GIT" \
    LUSTRE_REF  "$LUSTRE_REF" \
    PATCH_DIR   "${PATCH_DIR:-<none>}" \
    ENGINE      "$ENGINE" \
    KVER        "${KVER:-<latest available>}" \
    MOCK_CONFIG "$MOCK_CONFIG" \
    BASE_IMAGE  "$BASE_IMAGE" \
    OUTPUT_DIR  "$OUTPUT_DIR" \
    CACHE_DIR   "$CACHE_DIR"
  local p
  while read -r p; do [[ -n "$p" ]] && log "patch       $(basename "$p")"; done < <(patch_files)
  if [[ "$ENGINE" == podman ]]; then log "image       $(image_tag)"; fi
}

cmd_clean(){ say "Removing output and exported source"; run rm -rf "$OUTPUT_DIR" "$SRC_DIR"; }
cmd_distclean(){
  cmd_clean
  say "Removing caches and builder image"
  run rm -rf "$CACHE_DIR"
  if command -v podman >/dev/null 2>&1 && podman image exists "$(image_tag)"; then
    run podman rmi "$(image_tag)"
  fi
}

cmd_all(){
  cmd_build
  cmd_repo
  say "Summary"
  log "kernel: $(cat "$OUTPUT_DIR/.kver" 2>/dev/null || echo '?')"
  local r
  for r in "$OUTPUT_DIR"/*.rpm; do log "  $(basename "$r")"; done
  printf '\n    %sInstall on a client:%s\n' "$B" "$N"
  log "  dnf config-manager --add-repo file://$OUTPUT_DIR   # or serve it over HTTP"
  log "  dnf install kmod-lustre-client lustre-client"
  log "  modprobe lustre && lctl list_nids"
}

usage(){ sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//'; }

# ------------------------------------------------------------------ arguments
CMD=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --engine)        ENGINE="$2"; shift 2 ;;
    --kver)          KVER="$2"; shift 2 ;;
    --ref)           LUSTRE_REF="$2"; shift 2 ;;
    --base-image)    BASE_IMAGE="$2"; shift 2 ;;
    --force)         FORCE=1; shift ;;
    --rebuild-image) REBUILD_IMAGE=1; shift ;;
    -h|--help)       usage; exit 0 ;;
    all|image|source|build|repo|shell|env|clean|distclean) CMD="$1"; shift ;;
    *) die "unknown argument: $1 (try --help)" ;;
  esac
done

"cmd_${CMD:-all}"
