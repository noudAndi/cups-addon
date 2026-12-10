# Supervisor >= 2026.04 no longer injects BUILD_FROM (build.yaml is deprecated).
# Default to the multi-arch HA base image; an injected value still takes precedence.
ARG BUILD_FROM=ghcr.io/home-assistant/base:3.24
# hadolint ignore=DL3006
FROM $BUILD_FROM

# Add env
ENV LANG=C.UTF-8
# Set CUPS environment variables for data persistence
ENV CUPS_DATADIR=/data/cups
ENV CUPS_CACHEDIR=/data/cups/cache
ENV CUPS_LOGDIR=/data/cups/logs
ENV CUPS_STATEDIR=/data/cups/state
ENV CUPS_SERVERROOT=/data/cups/config

# Setup base
RUN \
    ALPINE_BRANCH="$(cut -d'.' -f1,2 /etc/alpine-release)" && \
    echo "https://dl-cdn.alpinelinux.org/alpine/v${ALPINE_BRANCH}/main" > /etc/apk/repositories && \
    echo "https://dl-cdn.alpinelinux.org/alpine/v${ALPINE_BRANCH}/community" >> /etc/apk/repositories && \
    apk update && \
    apk add --no-cache \
        cups \
        cups-filters \
        inotify-tools \
        avahi \
        dbus \
        avahi-tools \
        ghostscript \
        libjpeg-turbo \
        net-snmp \
        epson-inkjet-printer-escpr

RUN apk add --no-cache \
    --repository=https://dl-cdn.alpinelinux.org/alpine/edge/main \
    --repository=https://dl-cdn.alpinelinux.org/alpine/edge/community \
    hplip

# Drop Avahi's bundled example services (ssh/sftp-ssh); only printers
# should be announced.
RUN rm -f /etc/avahi/services/ssh.service /etc/avahi/services/sftp-ssh.service

# Copy data
COPY rootfs /

# Fix permissions for s6-overlay service scripts
RUN chmod -R +x /etc/cont-init.d /etc/services.d

HEALTHCHECK \
    CMD lpstat -r || exit 1
