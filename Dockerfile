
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

RUN groupadd --gid 100 borg \
    && useradd --create-home \
       --uid 1027 \
       --gid 100 \
       --shell /bin/sh borg
    && mkdir -p /home/borg/.ssh /run/sshd /config \
    && chown borg:borg /home/borg/.ssh \
    && chmod 700 /home/borg/.ssh

COPY entrypoint.sh /entrypoint.sh
RUN chmod 755 /entrypoint.sh

EXPOSE 2222

ENTRYPOINT ["/entrypoint.sh"]
