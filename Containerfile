# Dev toolchain for number_station on Bazzite and other OSTree systems.
# Fedora 45, system RVM, the current stable Ruby, Ruby 4, and Bundler.
#
# The first build compiles Ruby, so it takes a while. Later builds reuse
# the image. Container root is the right user for rootless Podman: files
# written into the mounted repo stay owned by you.
#
# Host commands are in the Makefile. make image builds this file.
# make test, make shell, and make mcp run it. Podman mounts use :z.
# make mcp publishes 127.0.0.1 only and binds 0.0.0.0 inside the
# container. make mcp-stdio speaks JSON-RPC on standard input.
#
# Ruby 4.0 is the default. Ruby 3.4 is installed beside it. RVM's bare
# name "ruby" is pinned to 3.4.1, which does not compile against Fedora
# 45's OpenSSL 4, so the image asks for 4.0 and 3.4 by number.

FROM registry.fedoraproject.org/fedora:45

LABEL org.opencontainers.image.title="number_station dev" \
      org.opencontainers.image.description="Fedora 45, RVM, stable Ruby, Ruby 4, and Bundler" \
      org.opencontainers.image.source="https://github.com/davidkirwan/number_station"

RUN dnf -y upgrade \
    && dnf -y install --setopt=install_weak_deps=False \
        autoconf \
        automake \
        bison \
        bzip2 \
        ca-certificates \
        cargo \
        curl \
        gcc \
        gcc-c++ \
        gdbm-devel \
        git \
        gnupg2 \
        hostname \
        libffi-devel \
        libtool \
        libyaml-devel \
        make \
        ncurses-devel \
        openssl-devel \
        patch \
        perl \
        perl-File-Compare \
        perl-FindBin \
        procps-ng \
        readline-devel \
        redhat-rpm-config \
        rust \
        tar \
        which \
        zlib-devel \
    && dnf clean all

# RVM checks these signatures before it runs the installer.
# Create the GnuPG home first. On Fedora 39 and newer, GnuPG enables
# keyboxd when it creates that directory itself, and the daemon's lock
# file is left in the image. The next build step then waits on the lock,
# times out, and reports that the signing key is missing.
RUN mkdir -p /root/.gnupg \
    && chmod 700 /root/.gnupg \
    && { gpg2 --batch --keyserver hkps://keyserver.ubuntu.com --recv-keys \
            409B6B1796C275462A1703113804BB82D39DC0E3 \
            7D2BAF1CF37B13E2069D6956105BD0E739499BDB \
        || { \
            curl -fsSL https://rvm.io/mpapis.asc | gpg2 --batch --import - \
            && curl -fsSL https://rvm.io/pkuczynski.asc | gpg2 --batch --import -; \
        }; } \
    && gpgconf --kill all \
    && gpg2 --batch --list-keys \
        409B6B1796C275462A1703113804BB82D39DC0E3 \
        7D2BAF1CF37B13E2069D6956105BD0E739499BDB

# System install into /usr/local/rvm. Root in this container is the
# rootless Podman user on the host. Stop GnuPG again: the installer
# verifies its own tarball and would otherwise leave a lock behind.
RUN curl -fsSL https://get.rvm.io | bash -s stable \
    && gpgconf --kill all \
    && echo 'source /etc/profile.d/rvm.sh' >> /etc/bashrc \
    && echo 'rvm_silence_path_mismatch_check_flag=1' >> /etc/rvmrc

# Podman's default OCI image format ignores a SHELL instruction, so this
# step would otherwise run under /bin/sh and never load RVM. A login Bash
# reads /etc/profile.d/rvm.sh. master knows about Ruby 4.0.10 and 3.4.13;
# the stable installer still calls the bare name "ruby" version 3.4.1.
# That release's openssl extension does not build against OpenSSL 4.
# Build deps are already installed, so RVM must not call dnf again.
RUN /bin/bash -lc 'rvm get master \
    && rvm autolibs disable \
    && rvm install 4.0 --default --disable-binary \
    && rvm install 3.4 --disable-binary \
    && rvm all do gem install bundler --no-document \
    && ruby -v \
    && bundle -v \
    && rvm list \
    && gpgconf --kill all'

# Wrappers set GEM_HOME for whichever Ruby `default` points at, including
# when Podman execs `ruby` or `bundle` without a login shell.
ENV PATH="/usr/local/rvm/wrappers/default:/usr/local/rvm/bin:${PATH}"

WORKDIR /work

CMD ["bash"]
