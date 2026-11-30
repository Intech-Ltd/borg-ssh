
FROM python:3.12-slim-trixie

RUN apt-get update && apt-get install -y --no-install-recommends \
    openssh-server \
    build-essential \
    python3-dev \
    pkg-config \
    libssl-dev \
    libacl1-dev \
    liblz4-dev \
    libzstd-dev \
    libxxhash-dev \
    libb2-dev \
    && pip install --no-cache-dir borgbackup==1.4.5 \
    && rm -rf /var/lib/apt/lists/*

# Give the account a non-hash password field. Without this the account is
# "locked" (!) and sshd refuses key auth with "account is locked".
# '*' can never match a password, so password login stays impossible.
RUN getent group 100 >/dev/null || groupadd --gid 100 borg \
    && useradd --create-home \
       --uid 1027 \
       --gid 100 \
       --shell /bin/sh borg \
    && usermod -p '*' borg \
    && mkdir -p /home/borg/.ssh /run/sshd /config \
    && chown borg:100 /home/borg/.ssh \
    && chmod 700 /home/borg/.ssh

COPY entrypoint.sh /entrypoint.sh
COPY borg-serve-wrapper.sh /usr/local/bin/borg-serve-wrapper
RUN chmod 755 /entrypoint.sh /usr/local/bin/borg-serve-wrapper

EXPOSE 2222

ENTRYPOINT ["/entrypoint.sh"]
