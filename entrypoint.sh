#!/bin/sh
set -eu

CONFIG_DIR="${CONFIG_DIR:-/config}"
RUN_DIR="${RUN_DIR:-/run}"
BACKUP_DIR="${BACKUP_DIR:-/backup}"
SSHD_BIN="${SSHD_BIN:-/usr/sbin/sshd}"
BORG_USER="${BORG_USER:-borg}"

IS_ROOT=0
if [ "$(id -u)" -eq 0 ]; then
	IS_ROOT=1
fi

BORG_UID="$(id -u "$BORG_USER")"
BORG_GID="$(id -g "$BORG_USER")"

install_file() {
	mode="$1"
	owner="$2"
	group="$3"
	src="$4"
	dst="$5"
	if [ "$IS_ROOT" -eq 1 ]; then
		install -o "$owner" -g "$group" -m "$mode" "$src" "$dst"
	else
		install -m "$mode" "$src" "$dst"
	fi
}

mkdir -p "$RUN_DIR/sshd" "$RUN_DIR/ssh"
if [ "$IS_ROOT" -eq 1 ]; then
	chown root:root "$RUN_DIR" "$RUN_DIR/ssh"
	chmod 755 "$RUN_DIR" "$RUN_DIR/ssh"
fi

# Verify /backup exists and is writable by the borg user.
if [ ! -d "$BACKUP_DIR" ]; then
	echo "ERROR: $BACKUP_DIR is missing or not writable by $BORG_USER." >&2
	exit 1
fi
if [ "$IS_ROOT" -eq 1 ]; then
	if ! python3 -c 'import os, sys; os.setgroups([]); os.setgid(int(sys.argv[1])); os.setuid(int(sys.argv[2])); sys.exit(0 if os.access(sys.argv[3], os.W_OK) else 1)' "$BORG_GID" "$BORG_UID" "$BACKUP_DIR"; then
		echo "ERROR: $BACKUP_DIR is missing or not writable by $BORG_USER." >&2
		exit 1
	fi
elif [ ! -w "$BACKUP_DIR" ]; then
	echo "ERROR: $BACKUP_DIR is missing or not writable by $BORG_USER." >&2
	exit 1
fi

# Validate and persist BORG_APPEND_ONLY and BORG_RESTRICT_TO_PATH so
# borg-serve-wrapper receives them even though sshd sanitises the environment.
APPEND_ONLY_VAL="${BORG_APPEND_ONLY:-}"
case "$APPEND_ONLY_VAL" in
"" | 0 | false | FALSE | no | NO | 1 | true | TRUE | yes | YES) ;;
*)
	echo "ERROR: invalid BORG_APPEND_ONLY value: $APPEND_ONLY_VAL" >&2
	exit 1
	;;
esac

RESTRICT_VAL="${BORG_RESTRICT_TO_PATH:-$BACKUP_DIR}"
case "$RESTRICT_VAL" in
/*) ;;
*)
	echo "ERROR: BORG_RESTRICT_TO_PATH must be an absolute path: $RESTRICT_VAL" >&2
	exit 1
	;;
esac
nl_check="$(printf '%s' "$RESTRICT_VAL" | LC_ALL=C tr -d '[:print:]'; printf x)"
if [ "$nl_check" != "x" ]; then
	echo "ERROR: BORG_RESTRICT_TO_PATH contains non-printable characters." >&2
	exit 1
fi
CANON_BACKUP="$(realpath -m -- "$BACKUP_DIR")"
CANON_RESTRICT="$(realpath -m -- "$RESTRICT_VAL")"
if [ "$CANON_RESTRICT" != "$CANON_BACKUP" ]; then
	case "$CANON_RESTRICT" in
	"$CANON_BACKUP"/*) ;;
	*)
		echo "ERROR: BORG_RESTRICT_TO_PATH ($RESTRICT_VAL) must be within $BACKUP_DIR." >&2
		exit 1
		;;
	esac
fi

umask 022
cat > "$RUN_DIR/borg-ssh.env" <<EOF
BORG_APPEND_ONLY=$APPEND_ONLY_VAL
BORG_RESTRICT_TO_PATH=$CANON_RESTRICT
EOF
chmod 644 "$RUN_DIR/borg-ssh.env"

# Generate a persistent SSH host key.
# /config is mounted read-only, so the key must be generated once on the host
# before the first start (see README).
if [ ! -d "$CONFIG_DIR" ] || [ ! -r "$CONFIG_DIR" ] || [ ! -x "$CONFIG_DIR" ]; then
	echo "ERROR: $CONFIG_DIR is missing or not readable by root (run: sudo chown -R root:root /volume1/borg-ssh-config)." >&2
	exit 1
fi
if [ ! -e "$CONFIG_DIR/ssh_host_ed25519_key" ]; then
	echo "ERROR: $CONFIG_DIR/ssh_host_ed25519_key is missing." >&2
	echo "Generate it once on the host:" >&2
	echo "  ssh-keygen -q -t ed25519 -N '' -f /volume1/borg-ssh-config/ssh_host_ed25519_key" >&2
	exit 1
fi
if [ ! -r "$CONFIG_DIR/ssh_host_ed25519_key" ]; then
	echo "ERROR: $CONFIG_DIR/ssh_host_ed25519_key is not readable by root (run: sudo chown -R root:root /volume1/borg-ssh-config)." >&2
	exit 1
fi

# StrictModes requires the host key to be private and owned by root.
install_file 600 root root "$CONFIG_DIR/ssh_host_ed25519_key" "$RUN_DIR/ssh/ssh_host_ed25519_key"
if [ -f "$CONFIG_DIR/ssh_host_ed25519_key.pub" ]; then
	install_file 644 root root "$CONFIG_DIR/ssh_host_ed25519_key.pub" "$RUN_DIR/ssh/ssh_host_ed25519_key.pub"
fi

# authorized_keys is supplied read-only via /config and staged at /run/ssh/authorized_keys.
# Every key line must strictly match `restrict,command="/usr/local/bin/borg-serve-wrapper..."`
# to enforce per-client repository isolation and prevent shell injection or option overrides.
if [ ! -e "$CONFIG_DIR/authorized_keys" ]; then
	echo "ERROR: $CONFIG_DIR/authorized_keys is missing." >&2
	exit 1
fi
if [ ! -r "$CONFIG_DIR/authorized_keys" ]; then
	echo "ERROR: $CONFIG_DIR/authorized_keys is not readable by root (run: sudo chown -R root:root /volume1/borg-ssh-config)." >&2
	exit 1
fi
if [ ! -s "$CONFIG_DIR/authorized_keys" ]; then
	echo "ERROR: $CONFIG_DIR/authorized_keys is empty." >&2
	exit 1
fi

python3 - "$CONFIG_DIR/authorized_keys" "$CANON_RESTRICT" "$CANON_BACKUP" <<'PYEOF'
import os
import re
import shlex
import sys

LINE_RE = re.compile(
    r'^restrict,command="(/usr/local/bin/borg-serve-wrapper(?: [A-Za-z0-9._/=-]+)*)" '
    r'(?:ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(?:256|384|521)|'
    r'sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com) '
    r'[A-Za-z0-9+/=]+(?: .*)?$'
)
PATH_RE = re.compile(r'^/[A-Za-z0-9._/-]+$')

path = sys.argv[1]
canon_root = os.path.realpath(sys.argv[2])
canon_backup = os.path.realpath(sys.argv[3])

def is_under_root(target: str) -> bool:
    if not PATH_RE.match(target):
        return False
    canon_target = os.path.realpath(target)
    if canon_root == canon_backup:
        return canon_target.startswith(canon_root + "/")
    return canon_target == canon_root or canon_target.startswith(canon_root + "/")

valid_keys = 0
with open(path, "r", encoding="utf-8") as fh:
    for line_no, raw in enumerate(fh, 1):
        line = raw.rstrip("\n")
        if not line or line.startswith("#"):
            continue
        m = LINE_RE.match(line) if "\r" not in line else None
        if not m:
            print(
                f"ERROR: {path} line {line_no} must match "
                'restrict,command="/usr/local/bin/borg-serve-wrapper '
                '[--restrict-to-path /path] [--append-only]" <keytype> <key>',
                file=sys.stderr,
            )
            sys.exit(1)

        cmd_args = shlex.split(m.group(1))
        if not cmd_args or cmd_args[0] != "/usr/local/bin/borg-serve-wrapper":
            print(f"ERROR: {path} line {line_no} has invalid wrapper command.", file=sys.stderr)
            sys.exit(1)

        i = 1
        seen_restrict = False
        while i < len(cmd_args):
            arg = cmd_args[i]
            if arg == "--append-only":
                i += 1
            elif arg == "--restrict-to-path":
                if seen_restrict:
                    print(f"ERROR: {path} line {line_no} has duplicate --restrict-to-path.", file=sys.stderr)
                    sys.exit(1)
                if i + 1 >= len(cmd_args) or not is_under_root(cmd_args[i + 1]):
                    print(f"ERROR: {path} line {line_no} has invalid --restrict-to-path.", file=sys.stderr)
                    sys.exit(1)
                seen_restrict = True
                i += 2
            elif arg.startswith("--restrict-to-path="):
                if seen_restrict:
                    print(f"ERROR: {path} line {line_no} has duplicate --restrict-to-path.", file=sys.stderr)
                    sys.exit(1)
                if not is_under_root(arg.split("=", 1)[1]):
                    print(f"ERROR: {path} line {line_no} has invalid --restrict-to-path.", file=sys.stderr)
                    sys.exit(1)
                seen_restrict = True
                i += 1
            else:
                print(f"ERROR: {path} line {line_no} has unsupported wrapper option: {arg}", file=sys.stderr)
                sys.exit(1)

        if not seen_restrict and canon_root == canon_backup:
            print(
                f"ERROR: {path} line {line_no} must specify --restrict-to-path "
                "when BORG_RESTRICT_TO_PATH is not narrowed below /backup.",
                file=sys.stderr,
            )
            sys.exit(1)

        valid_keys += 1

if valid_keys == 0:
    print(f"ERROR: {path} contains no valid key entries.", file=sys.stderr)
    sys.exit(1)
PYEOF

# Root-owned 0640 (group borg) satisfies StrictModes yes, lets sshd read it
# without CAP_DAC_*, and lets borg read it after temporarily_use_uid(borg).
install_file 640 root "$BORG_GID" "$CONFIG_DIR/authorized_keys" "$RUN_DIR/ssh/authorized_keys"

# Set up non-blocking UNIX datagram socket for wrapper audit logs so container
# logs capture wrapper events without risking a FIFO deadlock.
if [ "${BORG_SKIP_LOG_READER:-0}" != "1" ]; then
	rm -f "$RUN_DIR/borg-wrapper.sock"
	python3 -c '
import os, socket, sys
sock_path, gid_str, is_root = sys.argv[1], sys.argv[2], sys.argv[3]
s = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
s.bind(sock_path)
os.chmod(sock_path, 0o620)
if is_root == "1":
    os.chown(sock_path, 0, int(gid_str))
while True:
    try:
        data = s.recv(4096)
        if data:
            sys.stdout.write(data.decode("utf-8", "replace"))
            sys.stdout.flush()
    except OSError:
        continue
' "$RUN_DIR/borg-wrapper.sock" "$BORG_GID" "$IS_ROOT" &
fi

# Configure OpenSSH in /run/ssh so the root filesystem can remain read-only.
cat > "$RUN_DIR/ssh/sshd_config" <<EOF
Port 2222
ListenAddress 0.0.0.0

HostKey $RUN_DIR/ssh/ssh_host_ed25519_key
PidFile $RUN_DIR/sshd.pid

AllowUsers $BORG_USER
PermitRootLogin no

PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitEmptyPasswords no
UsePAM no

AuthorizedKeysFile $RUN_DIR/ssh/authorized_keys
StrictModes yes

DisableForwarding yes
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
MaxAuthTries 3
MaxStartups 5:50:10
LoginGraceTime 30

ClientAliveInterval 10
ClientAliveCountMax 30

LogLevel VERBOSE
EOF

"$SSHD_BIN" -t -f "$RUN_DIR/ssh/sshd_config"

echo "Starting Borg SSH server..."
exec "$SSHD_BIN" -D -e -f "$RUN_DIR/ssh/sshd_config"
