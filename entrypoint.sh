#!/bin/sh
set -eu

# Generate a persistent SSH host key.
if [ ! -f /config/ssh_host_ed25519_key ]; then
    ssh-keygen -q -t ed25519 -N "" \
        -f /config/ssh_host_ed25519_key
fi

chmod 600 /config/ssh_host_ed25519_key
chmod 644 /config/ssh_host_ed25519_key.pub

# Configure OpenSSH.
cat > /etc/ssh/sshd_config <<'EOF'
Port 2222
ListenAddress 0.0.0.0

HostKey /config/ssh_host_ed25519_key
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

PermitTTY no
AllowTcpForwarding no
X11Forwarding no
PermitTunnel no
PermitUserRC no

ClientAliveInterval 10
ClientAliveCountMax 30

LogLevel VERBOSE
EOF

/usr/sbin/sshd -t

echo "Starting Borg SSH server..."
exec /usr/sbin/sshd -D -e
