# Fedora build host with mock. The Lustre client RPMs are built in a
# Rocky Linux 9 mock chroot, see build.sh.
ARG BASE_IMAGE=registry.fedoraproject.org/fedora:45
FROM ${BASE_IMAGE}

RUN dnf -y install mock git-core \
 && dnf clean all \
 && useradd --create-home --groups mock builder

USER builder
WORKDIR /home/builder
