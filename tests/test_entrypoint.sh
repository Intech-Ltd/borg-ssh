#!/bin/sh
# Unit tests for entrypoint.sh
set -eu

REPO_ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
ENTRYPOINT="$REPO_ROOT/entrypoint.sh"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

PASS=0
FAIL=0

assert_eq() {
	name="$1"
	expected="$2"
	actual="$3"
	if [ "$expected" = "$actual" ]; then
		PASS=$((PASS + 1))
	else
		FAIL=$((FAIL + 1))
		printf 'FAIL: %s\n  expected: %s\n  actual:   %s\n' "$name" "$expected" "$actual" >&2
	fi
}

assert_contains() {
	name="$1"
	needle="$2"
	haystack="$3"
	case "$haystack" in
	*"$needle"*)
		PASS=$((PASS + 1))
		;;
	*)
		FAIL=$((FAIL + 1))
		printf 'FAIL: %s\n  expected to contain: %s\n  actual: %s\n' "$name" "$needle" "$haystack" >&2
		;;
	esac
}

setup_env() {
	rm -rf "$TMP_DIR/case"
	mkdir -p "$TMP_DIR/case/config" "$TMP_DIR/case/run" "$TMP_DIR/case/backup" "$TMP_DIR/case/bin"
	cat > "$TMP_DIR/case/bin/sshd" <<'EOF'
#!/bin/sh
printf 'SSHD_CALLED:'
for a in "$@"; do
	printf ' [%s]' "$a"
done
printf '\n'
EOF
	chmod +x "$TMP_DIR/case/bin/sshd"
	printf 'PRIVATE_KEY\n' > "$TMP_DIR/case/config/ssh_host_ed25519_key"
	printf 'restrict,command="/usr/local/bin/borg-serve-wrapper --restrict-to-path %s/case/backup/client1" ssh-ed25519 AAAA client1\n' "$TMP_DIR" > "$TMP_DIR/case/config/authorized_keys"
}

run_entrypoint() {
	: > "$TMP_DIR/stdout"
	: > "$TMP_DIR/stderr"
	set +e
	CONFIG_DIR="$TMP_DIR/case/config" \
	RUN_DIR="$TMP_DIR/case/run" \
	BACKUP_DIR="$TMP_DIR/case/backup" \
	SSHD_BIN="$TMP_DIR/case/bin/sshd" \
	BORG_USER="$(id -un)" \
	BORG_SKIP_LOG_READER=1 \
	sh "$ENTRYPOINT" >"$TMP_DIR/stdout" 2>"$TMP_DIR/stderr"
	RC=$?
	set -e
	STDOUT="$(cat "$TMP_DIR/stdout")"
	STDERR="$(cat "$TMP_DIR/stderr")"
}

# 1. Missing host key -> fails
setup_env
rm -f "$TMP_DIR/case/config/ssh_host_ed25519_key"
run_entrypoint
assert_eq "missing host key exits 1" "1" "$RC"
assert_contains "missing host key msg" "ssh_host_ed25519_key is missing" "$STDERR"

# 1b. Unreadable config dir -> actionable permission error (Finding #2)
setup_env
chmod 000 "$TMP_DIR/case/config"
run_entrypoint
chmod 755 "$TMP_DIR/case/config"
assert_eq "unreadable config dir exits 1" "1" "$RC"
assert_contains "unreadable config dir msg" "not readable by root" "$STDERR"

# 2. Missing .pub host key -> succeeds
setup_env
run_entrypoint
assert_eq "missing .pub key exits 0" "0" "$RC"
assert_eq "sshd called with -f" "SSHD_CALLED: [-t] [-f] [$TMP_DIR/case/run/ssh/sshd_config]
Starting Borg SSH server...
SSHD_CALLED: [-D] [-e] [-f] [$TMP_DIR/case/run/ssh/sshd_config]" "$STDOUT"

# 3. Missing / empty authorized_keys -> fails
setup_env
: > "$TMP_DIR/case/config/authorized_keys"
run_entrypoint
assert_eq "empty authorized_keys exits 1" "1" "$RC"

# 4. authorized_keys bypass / injection attempts must fail
setup_env
printf 'ssh-ed25519 AAAA rawkey\n' > "$TMP_DIR/case/config/authorized_keys"
run_entrypoint
assert_eq "raw authorized_keys exits 1" "1" "$RC"

setup_env
printf 'restrict ssh-ed25519 AAAA norestrictcmd\n' > "$TMP_DIR/case/config/authorized_keys"
run_entrypoint
assert_eq "authorized_keys missing command= exits 1" "1" "$RC"

setup_env
printf 'restrict ssh-ed25519 AAAA command="/usr/local/bin/borg-serve-wrapper"\n' > "$TMP_DIR/case/config/authorized_keys"
run_entrypoint
assert_eq "authorized_keys comment bypass exits 1" "1" "$RC"

setup_env
printf 'restrict,command="/usr/local/bin/borg-serve-wrapper; /bin/sh" ssh-ed25519 AAAA inj\n' > "$TMP_DIR/case/config/authorized_keys"
run_entrypoint
assert_eq "authorized_keys shell injection exits 1" "1" "$RC"

setup_env
# shellcheck disable=SC2016
printf 'restrict,command="/usr/local/bin/borg-serve-wrapper $(id)" ssh-ed25519 AAAA sub\n' > "$TMP_DIR/case/config/authorized_keys"
run_entrypoint
assert_eq "authorized_keys command sub exits 1" "1" "$RC"

setup_env
printf 'restrict,pty,command="/usr/local/bin/borg-serve-wrapper" ssh-ed25519 AAAA opt\n' > "$TMP_DIR/case/config/authorized_keys"
run_entrypoint
assert_eq "authorized_keys option override exits 1" "1" "$RC"

setup_env
printf 'restrict,command="/usr/local/bin/borg-serve-wrapper --restrict-to-path /etc" ssh-ed25519 AAAA esc\n' > "$TMP_DIR/case/config/authorized_keys"
run_entrypoint
assert_eq "authorized_keys out-of-scope path exits 1" "1" "$RC"

setup_env
printf 'restrict,command="/usr/local/bin/borg-serve-wrapper --restrict-to-path %s/case/backup/client1 --restrict-to-path %s/case/backup" ssh-ed25519 AAAA dup\n' "$TMP_DIR" "$TMP_DIR" > "$TMP_DIR/case/config/authorized_keys"
run_entrypoint
assert_eq "authorized_keys duplicate --restrict-to-path exits 1" "1" "$RC"

setup_env
printf 'restrict,command="/usr/local/bin/borg-serve-wrapper" ssh-ed25519 AAAA pathless\n' > "$TMP_DIR/case/config/authorized_keys"
run_entrypoint
assert_eq "pathless key without narrowed global root exits 1" "1" "$RC"

setup_env
printf 'restrict,command="/usr/local/bin/borg-serve-wrapper" ssh-ed25519 AAAA pathless\n' > "$TMP_DIR/case/config/authorized_keys"
BORG_RESTRICT_TO_PATH="$TMP_DIR/case/backup/client1" run_entrypoint
assert_eq "pathless key with narrowed global root exits 0" "0" "$RC"

setup_env
printf 'restrict,command="/usr/local/bin/borg-serve-wrapper --restrict-to-path %s/case/backup" ssh-ed25519 AAAA rootpath\n' "$TMP_DIR" > "$TMP_DIR/case/config/authorized_keys"
run_entrypoint
assert_eq "authorized_keys --restrict-to-path equal to backup root exits 1" "1" "$RC"

setup_env
printf 'restrict,command="/usr/local/bin/borg-serve-wrapper --restrict-to-path %s/case/backup/client1/.." ssh-ed25519 AAAA dotdot\n' "$TMP_DIR" > "$TMP_DIR/case/config/authorized_keys"
run_entrypoint
assert_eq "authorized_keys --restrict-to-path resolving to backup root exits 1" "1" "$RC"

setup_env
printf 'restrict,command="/usr/local/bin/borg-serve-wrapper --append-only --restrict-to-path=%s/case/backup/client1" ssh-ed25519 AAAA eq\n' "$TMP_DIR" > "$TMP_DIR/case/config/authorized_keys"
run_entrypoint
assert_eq "authorized_keys --append-only and = syntax exits 0" "0" "$RC"

# 5. Missing /backup -> fails (Finding #13)
setup_env
rmdir "$TMP_DIR/case/backup"
run_entrypoint
assert_eq "missing backup dir exits 1" "1" "$RC"
assert_contains "missing backup dir msg" "is missing or not writable" "$STDERR"

# 6. Invalid BORG_APPEND_ONLY / BORG_RESTRICT_TO_PATH -> fails
setup_env
BORG_APPEND_ONLY=invalid run_entrypoint
assert_eq "invalid BORG_APPEND_ONLY exits 1" "1" "$RC"

setup_env
BORG_RESTRICT_TO_PATH=/etc run_entrypoint
assert_eq "invalid BORG_RESTRICT_TO_PATH exits 1" "1" "$RC"

# 7. Valid env vars persisted to borg-ssh.env (Finding #1)
setup_env
BORG_APPEND_ONLY=1 BORG_RESTRICT_TO_PATH="$TMP_DIR/case/backup" run_entrypoint
assert_eq "valid env exits 0" "0" "$RC"
assert_contains "env file has BORG_APPEND_ONLY" "BORG_APPEND_ONLY=1" "$(cat "$TMP_DIR/case/run/borg-ssh.env")"
assert_contains "sshd_config has DisableForwarding" "DisableForwarding yes" "$(cat "$TMP_DIR/case/run/ssh/sshd_config")"
assert_contains "sshd_config has MaxStartups" "MaxStartups 5:50:10" "$(cat "$TMP_DIR/case/run/ssh/sshd_config")"
assert_contains "sshd_config has MaxAuthTries" "MaxAuthTries 3" "$(cat "$TMP_DIR/case/run/ssh/sshd_config")"

printf 'Entrypoint tests: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
