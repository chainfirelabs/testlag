# syntax=docker/dockerfile:1
#
# Headless TestLag for containers and CI.
#
#   docker build -t testlag .
#   docker run --rm --cap-add NET_ADMIN --network container:<target> \
#       testlag run --iface eth0 --latency 200
#
# Stage 1 builds `testlag-cli` (GLib only, no GTK) and gathers it, iproute2's
# `tc` and `ip`, and every shared library they need that the distroless base
# lacks. Stage 2 is gcr.io/distroless/cc: glibc and nothing else -- no shell,
# no package manager. The builder and the runtime must be the same Debian
# release so that the copied libraries match the base image's glibc.

ARG DEBIAN_RELEASE=trixie
ARG DISTROLESS_IMAGE=gcr.io/distroless/cc-debian13

FROM debian:${DEBIAN_RELEASE}-slim AS build
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
        gcc libc6-dev make pkg-config libglib2.0-dev iproute2 \
 && rm -rf /var/lib/apt/lists/*

WORKDIR /src
COPY Makefile ./
COPY src/ src/
RUN make testlag-cli && strip testlag-cli

# Assemble the runtime file tree in /rootfs. Libraries go to the multiarch
# directory under their soname; glibc itself comes from the distroless base.
RUN set -eu; \
    arch="$(gcc -print-multiarch)"; \
    libdir="/rootfs/usr/lib/${arch}"; \
    mkdir -p /rootfs/usr/local/bin /rootfs/usr/sbin "${libdir}"; \
    install -m 0755 testlag-cli /rootfs/usr/local/bin/testlag; \
    for prog in tc ip; do \
        cp -L "$(command -v "$prog")" /rootfs/usr/sbin/; \
    done; \
    for bin in /rootfs/usr/local/bin/testlag /rootfs/usr/sbin/tc /rootfs/usr/sbin/ip; do \
        ldd "$bin" | awk '/=> \// { print $3 }'; \
    done | sort -u | while read -r lib; do \
        case "$(basename "$lib")" in \
            libc.so.*|libm.so.*|libdl.so.*|libpthread.so.*|librt.so.*|ld-linux*) ;; \
            *) cp -L "$lib" "${libdir}/$(basename "$lib")" ;; \
        esac; \
    done; \
    for dir in /usr/lib/tc /usr/share/iproute2 /etc/iproute2; do \
        if [ -d "$dir" ]; then mkdir -p "/rootfs$(dirname "$dir")"; cp -a "$dir" "/rootfs$dir"; fi; \
    done; \
    # Fail the build, not the container, if anything is unresolved.
    for bin in /rootfs/usr/local/bin/testlag /rootfs/usr/sbin/tc /rootfs/usr/sbin/ip; do \
        LD_LIBRARY_PATH="${libdir}" ldd "$bin" | grep -q 'not found' && exit 1; \
    done; \
    true

FROM ${DISTROLESS_IMAGE}
LABEL org.opencontainers.image.title="testlag" \
      org.opencontainers.image.description="Per-flow latency, jitter, loss and bandwidth shaping (tc/netem), headless" \
      org.opencontainers.image.licenses="MIT"
COPY --from=build /rootfs/ /
# Root inside the container is required: shaping needs CAP_NET_ADMIN, which
# `docker run --cap-add NET_ADMIN` grants to root. There is no sudo here.
USER 0:0
ENTRYPOINT ["/usr/local/bin/testlag", "--no-sudo"]
CMD ["help"]
