#!/bin/sh
set -eu

mkdir -p /run/sshd

# Generate a persistent SSH host key.
# /config is mounted read-only, so the key must be generated once on the host
# before the first start (see README).
if [ ! -f /config/ssh_host_ed25519_key ]; then
    echo "ERROR: /config/ssh_host_ed25519_key is missing." >&2
    echo "Generate it once on the host:" >&2
    echo "  ssh-keygen -q -t ed25519 -N '' -f /volume1/borg-ssh-config/ssh_host_ed25519_key" >&2
    exit 1
fi

# StrictModes requires the host key to be private and owned by root. /config is
# read-only, so copy the key into a writable location with the right mode.
install -o root -g root -m 600 /config/ssh_host_ed25519_key /etc/ssh/ssh_host_ed25519_key
install -o root -g root -m 644 /config/ssh_host_ed25519_key.pub /etc/ssh/ssh_host_ed25519_key.pub

# authorized_keys is supplied read-only via /config and copied into place,
# because StrictModes requires it to be owned by borg with mode 600.
if [ ! -s /config/authorized_keys ]; then
    echo "ERROR: /config/authorized_keys is missing or empty." >&2
    exit 1
fi
install -o borg -g 100 -m 600 /config/authorized_keys /home/borg/.ssh/authorized_keys

# Configure OpenSSH.
cat > /etc/ssh/sshd_config <<'EOF'
Port 2222
ListenAddress 0.0.0.0

HostKey /etc/ssh/ssh_host_ed25519_key
PidFile /run/sshd.pid

AllowUsers borg
PermitRootLogin no

PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitEmptyPasswords no
UsePAM no

AuthorizedKeysFile /home/borg/.ssh/authorized_keys
StrictModes yes

# Only ever run the wrapper; the client cannot choose a different command.
ForceCommand /usr/local/bin/borg-serve-wrapper

PermitTTY no
AllowTcpForwarding no
X11Forwarding no
PermitTunnel no
PermitUserRC no
PermitUserEnvironment no
PermitListen none
PermitOpen none
AllowAgentForwarding no
GatewayPorts no
MaxSessions 1
LoginGraceTime 30

ClientAliveInterval 10
ClientAliveCountMax 30

LogLevel VERBOSE
EOF

/usr/sbin/sshd -t

echo "Starting Borg SSH server..."
exec /usr/sbin/sshd -D -e
