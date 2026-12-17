# lustre-client

Lustre client RPMs for Rocky Linux 9, built in a mock chroot on Fedora.

| Setting | Default |
|---|---|
| Lustre | `v2_15_8` + [`patches/`](patches) |
| Target | Rocky Linux 9.9, kernel `5.14.0-741.36.1.el9_9.x86_64` |
| Build host | Fedora 44/45 with mock (`rocky-9-x86_64` config) |

## Why patches

Lustre 2.15.8 does not compile against RHEL/Rocky 9.8 and later kernels:
these kernels rename `from_timer()` to `timer_container_of()`. The patch in
`patches/` is the libcfs part of the upstream `b2_15` fix ([LU-20071](https://jira.whamcloud.com/browse/LU-20071)).

## Build on a Fedora host

```sh
sudo dnf install -y mock git-core
sudo usermod -aG mock "$USER"   # then log in again
git clone https://github.com/dennisklein/lustre-client
cd lustre-client
./build.sh
ls out/
```

Change the defaults with environment variables, for example:

```sh
KERNEL_VERSION=5.14.0-741.35.1.el9_9.x86_64 OUTDIR=$PWD/out-741.35 ./build.sh
```

| Variable | Default |
|---|---|
| `LUSTRE_GIT` | `https://git.whamcloud.com/fs/lustre-release.git` |
| `LUSTRE_REF` | `v2_15_8` |
| `KERNEL_VERSION` | `5.14.0-741.36.1.el9_9.x86_64` |
| `MOCK_CONFIG` | `rocky-9-x86_64` |
| `OUTDIR` | `./out` |

The kernel must be available in the Rocky 9 repositories of the mock config.

## Build in a container

On a host without Fedora, use the Fedora 45 image from `Containerfile`. Mock
needs a privileged container.

```sh
sudo podman build -t lustre-client-mock -f Containerfile .
mkdir -p out && chmod 0777 out
sudo podman run --rm --privileged \
  -v "$PWD:/src:ro,z" -v "$PWD/out:/out:z" -e OUTDIR=/out \
  lustre-client-mock /src/build.sh
```

## Install on a Rocky 9 client

```sh
sudo dnf install -y ./kmod-lustre-client-2.15.8-1.el9.x86_64.rpm \
                    ./lustre-client-2.15.8-1.el9.x86_64.rpm
sudo modprobe lustre
lctl get_param -n version
```

The kmod package uses weak-modules: other kernels of the same kABI
(5.14.0-741.*) get links in `/lib/modules/<kver>/weak-updates/`.
