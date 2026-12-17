# lustre-client

Pre-built Lustre client RPMs (`kmod-lustre-client`, `lustre-client`) for
Rocky Linux 9. Clients install a compiled module: they do not compile it.

| Setting | Default |
|---|---|
| Lustre | tag `2.15.8` + [`patches/`](patches) |
| Target kernel | `5.14.0-741.36.1.el9_9.x86_64` (Rocky Linux 9.9) |
| Sandbox | mock `rocky-9-x86_64` (default) or podman |
| Result | `output/`: RPMs and dnf repository metadata |

The RPM version is `2.15.8_1_g<sha>`: 2.15.8 plus one patch. Thus the RPMs do
not collide with the Whamcloud `2.15.8-1` RPMs.

## Why patches

Lustre 2.15.8 does not compile against RHEL/Rocky 9.8 and later kernels:
these kernels rename `from_timer()` to `timer_container_of()`. The patch in
`patches/` is the libcfs part of the upstream `b2_15` fix
([LU-20071](https://jira.whamcloud.com/browse/LU-20071)).

Branch `b2_15` has the fix. To build it, set `LUSTRE_REF=b2_15` and
`PATCH_DIR=` (no patches).

## Quick start

On Fedora with mock:

```sh
sudo dnf install -y mock git-core createrepo_c
sudo usermod -aG mock "$USER"   # then log in again
git clone https://github.com/dennisklein/lustre-client
cd lustre-client
./build.sh env                  # show the settings
./build.sh all                  # source -> build -> repo
```

On any Linux host with podman (rootless is recommended):

```sh
./build.sh --engine podman all
```

## Commands

| `./build.sh <cmd>` | Make | Does |
|---|---|---|
| `all` (default) | `make all` | source, build, repo, summary |
| `image` | `make image` | build the Rocky 9 builder image (podman) |
| `source` | `make source` | fetch `LUSTRE_REF`, apply `patches/`, export the tree |
| `build` | `make build` | build the RPMs in the sandbox |
| `repo` | `make repo` | `createrepo_c` on `output/` |
| `shell` | `make shell` | shell in the sandbox |
| `env` | `make env` | show the settings |
| `clean` / `distclean` | same | remove output / also caches and image |

Options: `--engine mock|podman`, `--kver KVER`, `--ref REF`,
`--base-image IMAGE`, `--force`, `--rebuild-image`.
Make: `ENGINE=`, `KVER=`, `REF=`, `FORCE=1`.

Settings come from `build.conf` (see [`build.conf.example`](build.conf.example)),
the environment and the options.

## How it works

`build.sh` runs on the host. It fetches the Lustre source into
`.cache/lustre-release`, applies `patches/` and exports the tree to
`.cache/src`. Then it runs [`container/build-inside.sh`](container/build-inside.sh)
in the sandbox:

- **mock:** `mock --install` of the dependencies and the pinned kernel, then
  `build-inside.sh` in the chroot.
- **podman:** `build-inside.sh` is the entrypoint of the builder image from
  [`container/Containerfile`](container/Containerfile). It installs the pinned
  kernel.

`build-inside.sh` runs `autogen.sh`, `configure --disable-server
--enable-client` and `make rpms`, the upstream way. GSS, GSS keyring and
`l_getsepol` are on, as in the Whamcloud el9 client RPMs.

Caches: the builder image has a content-addressed tag. The dnf packages stay in
`.cache/dnf` (podman) or in the mock root cache. A build is skipped when
`output/` has the same engine, source, patches and kernel. Use `--force` to
build again.

## Install on a Rocky 9 client

```sh
sudo dnf config-manager --add-repo file:///path/to/output   # or serve it over HTTP
sudo dnf install kmod-lustre-client lustre-client
sudo modprobe lustre
lctl get_param -n version
```

The kmod package uses weak-modules: other kernels with the same kABI
(5.14.0-741.*) get links in `/lib/modules/<kver>/weak-updates/`. For a new
minor release, set `KVER` and build again.
