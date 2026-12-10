# Pinned to the python:3.12-slim-trixie manifest list digest for reproducible builds.
FROM python:3.12-slim-trixie@sha256:5b5fe805d367f8f5a359ded6ab2652b7f9a206453ee6ee789c0045ba6ec15016 AS builder

# hadolint ignore=DL3008
RUN apt-get update && apt-get upgrade -y --no-install-recommends && apt-get install -y --no-install-recommends \
    build-essential \
    python3-dev \
    pkg-config \
    libssl-dev \
    libacl1-dev \
    liblz4-dev \
    libzstd-dev \
    libxxhash-dev \
    libb2-dev \
    && python3 -m venv /opt/borg-venv \
    && /opt/borg-venv/bin/pip install --no-cache-dir borgbackup==1.4.5 \
    && rm -rf /var/lib/apt/lists/*

FROM python:3.12-slim-trixie@sha256:5b5fe805d367f8f5a359ded6ab2652b7f9a206453ee6ee789c0045ba6ec15016

ARG BORG_UID=1027
ARG BORG_GID=100

# hadolint ignore=DL3008
RUN apt-get update && apt-get upgrade -y --no-install-recommends && apt-get install -y --no-install-recommends \
    openssh-server \
    libacl1 \
    liblz4-1 \
    libzstd1 \
    libxxhash0 \
    libb2-1 \
    && rm -f /etc/ssh/ssh_host_* \
    && rm -rf /var/lib/apt/lists/*

COPY --from=builder /opt/borg-venv /opt/borg-venv
RUN ln -s /opt/borg-venv/bin/borg /usr/local/bin/borg

# Give the account a non-hash password field. Without this the account is
# "locked" (!) and sshd refuses key auth with "account is locked".
# '*' can never match a password, so password login stays impossible.
RUN getent group "${BORG_GID}" >/dev/null || groupadd --gid "${BORG_GID}" borg \
    && useradd --create-home \
       --uid "${BORG_UID}" \
       --gid "${BORG_GID}" \
       --shell /bin/sh borg \
    && usermod -p '*' borg \
    && mkdir -p /home/borg/.ssh /run/sshd /config /backup \
    && chown "borg:${BORG_GID}" /home/borg/.ssh \
    && chmod 700 /home/borg/.ssh

COPY entrypoint.sh /entrypoint.sh
COPY borg-serve-wrapper.sh /usr/local/bin/borg-serve-wrapper
RUN chmod 755 /entrypoint.sh /usr/local/bin/borg-serve-wrapper

EXPOSE 2222

HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
    CMD kill -0 "$(cat /run/sshd.pid)" 2>/dev/null && grep -qiE '^ *[0-9]+: [0-9A-F]+:08AE [0-9A-F]+:0000 0A ' /proc/net/tcp /proc/net/tcp6 2>/dev/null || exit 1

ENTRYPOINT ["/entrypoint.sh"]
