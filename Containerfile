# Neptuno: Fedora base-atomic + niri + Triton. See doc/product.md.
#
# Phases run in the order of the RUN blocks below. Packages come before the
# filesystem overlay so editing system_files/ reuses the package layer.

FROM scratch AS ctx
COPY build /build
COPY system_files /system_files
COPY flatpaks /flatpaks

# Triton, the shell: its release as files under /usr (and its PAM and GeoClue
# files in /etc), built by Triton's CI on every commit to its master. Renovate
# keeps the digest current, so each Triton release reaches the image.
FROM ghcr.io/projectsolstice/triton:latest@sha256:165be4fe7ae559f60d77f46aa7e31e3c81d3902b028920be43b607ad2c25d437 AS triton

# Renovate keeps the digest current; the major is bumped by hand.
FROM quay.io/fedora-ostree-desktops/base-atomic:45@sha256:ebdbb2546b1fa9cf47a095085089a185411474501454c6c5883789eaf591ca74

# Identity. CI passes IMAGE_NAME from the repository name, so a copy of this
# repository publishes under its own name with a matching update reference.
ARG IMAGE_NAME="neptuno"
ARG IMAGE_VENDOR="siddhj2206"
ARG BASE_IMAGE_NAME="base-atomic"
ARG VERSION=""

RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=tmpfs,dst=/tmp \
    /ctx/build/00-image-info.sh

RUN dnf5 config-manager setopt keepcache=1 install_weak_deps=0

RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=cache,dst=/var/cache/libdnf5 \
    --mount=type=tmpfs,dst=/boot \
    --mount=type=tmpfs,dst=/tmp \
    /ctx/build/10-packages.sh

# The Triton image is files only (/usr and /etc), made to be copied whole.
# hadolint ignore=DL3067
COPY --from=triton / /

RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=tmpfs,dst=/tmp \
    /ctx/build/20-overlay.sh

RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=tmpfs,dst=/tmp \
    /ctx/build/30-desktop.sh

RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=tmpfs,dst=/tmp \
    /ctx/build/40-services.sh

RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=tmpfs,dst=/tmp \
    /ctx/build/50-initramfs.sh

# /run is not a tmpfs here on purpose: cleanup must remove image-layer files
# such as /run/dnf for bootc lint's nonempty-run-tmp check.
RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=tmpfs,dst=/tmp \
    --mount=type=tmpfs,dst=/boot \
    /ctx/build/90-cleanup.sh

# /opt is writable state on an image-based system.
RUN rm -rf /opt && ln -s /var/opt /opt

# Volatile metadata stays late so a new commit or date only rebuilds labels.
ARG IMAGE_CREATED=""
ARG SHA_HEAD_SHORT=""
LABEL org.opencontainers.image.title="${IMAGE_NAME}" \
      org.opencontainers.image.version="${VERSION}" \
      org.opencontainers.image.revision="${SHA_HEAD_SHORT}" \
      org.opencontainers.image.created="${IMAGE_CREATED}" \
      org.opencontainers.image.description="Neptuno: niri and Triton on Fedora base-atomic" \
      org.opencontainers.image.source="https://github.com/${IMAGE_VENDOR}/${IMAGE_NAME}" \
      org.opencontainers.image.vendor="${IMAGE_VENDOR}" \
      org.opencontainers.image.licenses="Apache-2.0" \
      containers.bootc="1"

CMD ["/sbin/init"]

RUN bootc container lint --fatal-warnings
