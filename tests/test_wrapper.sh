#!/bin/sh
# Unit tests for borg-serve-wrapper.sh
set -eu

REPO_ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
SRC_WRAPPER="$REPO_ROOT/borg-serve-wrapper.sh"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

# Create a fake `borg` binary in TMP_DIR/bin so we can inspect exact argv.
mkdir -p "$TMP_DIR/bin" "$TMP_DIR/backup/client1"
cat > "$TMP_DIR/bin/borg" <<'EOF'
#!/bin/sh
printf 'BORG_CALLED:'
for a in "$@"; do
	printf ' [%s]' "$a"
done
printf '\n'
EOF
chmod +x "$TMP_DIR/bin/borg"

# Build a test copy of borg-serve-wrapper.sh with hard-coded paths redirected to TMP_DIR,
# keeping production borg-serve-wrapper.sh free of environment-variable test hooks.
WRAPPER="$TMP_DIR/borg-serve-wrapper.sh"
sed \
	-e "s|PATH=/usr/local/bin:/usr/bin:/bin|PATH=$TMP_DIR/bin:/usr/bin:/bin|" \
	-e "s|BACKUP_ROOT=/backup|BACKUP_ROOT=$TMP_DIR/backup|" \
	-e "s|ENV_FILE=/run/borg-ssh.env|ENV_FILE=$TMP_DIR/borg-ssh.env|" \
	-e "s|LOG_SOCK=/run/borg-wrapper.sock|LOG_SOCK=$TMP_DIR/borg-wrapper.sock|" \
	"$SRC_WRAPPER" > "$WRAPPER"
chmod +x "$WRAPPER"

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

run_wrapper() {
	: > "$TMP_DIR/stdout"
	: > "$TMP_DIR/stderr"
	set +e
	SSH_ORIGINAL_COMMAND="${TEST_SSH_CMD-}" \
	sh "$WRAPPER" "$@" >"$TMP_DIR/stdout" 2>"$TMP_DIR/stderr"
	RC=$?
	set -e
	STDOUT="$(cat "$TMP_DIR/stdout")"
	STDERR="$(cat "$TMP_DIR/stderr")"
}

# 1. Interactive session rejected
TEST_SSH_CMD=""
run_wrapper
assert_eq "interactive session exits 1" "1" "$RC"
assert_contains "interactive session stderr" "refusing interactive session" "$STDERR"

# 2. Arbitrary command rejected
TEST_SSH_CMD="rm -rf /backup"
run_wrapper
assert_eq "arbitrary command exits 1" "1" "$RC"
assert_contains "arbitrary command stderr" "refusing command" "$STDERR"

# 3. Non-serve borg subcommand rejected
TEST_SSH_CMD="borg list /backup/repo"
run_wrapper
assert_eq "borg list exits 1" "1" "$RC"

# 4. Newline bypass attempt rejected (Finding #4)
TEST_SSH_CMD="$(printf 'borg\nserve\n')"
run_wrapper
assert_eq "newline bypass exits 1" "1" "$RC"
assert_contains "newline bypass stderr" "non-printable characters" "$STDERR"

# 5. Tab / CR rejected
TEST_SSH_CMD="$(printf 'borg\tserve')"
run_wrapper
assert_eq "tab char exits 1" "1" "$RC"

# 6. Disallowed flags rejected
for bad in \
	"borg serve --restrict-to-path /" \
	"borg serve --append-only" \
	"borg serve --storage-quota=1G" \
	"borg serve --umask=000"
do
	TEST_SSH_CMD="$bad"
	run_wrapper
	assert_eq "disallowed flag ($bad) exits 1" "1" "$RC"
done

# 7. Glob / special chars in --debug-topic rejected (Finding #5)
for bad_topic in \
	"borg serve --debug-topic=*" \
	"borg serve --debug-topic=a?b" \
	"borg serve --debug-topic=[a]" \
	"borg serve --debug-topic=foo;bar"
do
	TEST_SSH_CMD="$bad_topic"
	run_wrapper
	assert_eq "bad debug-topic ($bad_topic) exits 1" "1" "$RC"
done

# 8. Valid plain borg serve succeeds with silent stderr (Finding #8)
TEST_SSH_CMD="borg serve"
run_wrapper
assert_eq "valid borg serve exits 0" "0" "$RC"
assert_eq "valid borg serve silent stderr" "" "$STDERR"
assert_eq "valid borg serve args" "BORG_CALLED: [serve] [--restrict-to-path] [$TMP_DIR/backup]" "$STDOUT"

# 9. Valid logging flags and --umask=077 preserved
TEST_SSH_CMD="borg serve --info --umask=077 --debug-topic=borg.remote_1-2"
run_wrapper
assert_eq "valid logging flags exits 0" "0" "$RC"
assert_eq "valid logging flags args" "BORG_CALLED: [serve] [--restrict-to-path] [$TMP_DIR/backup] [--info] [--umask=077] [--debug-topic=borg.remote_1-2]" "$STDOUT"

# 10. Env file propagation (KEY=VALUE format) and boolean parsing
cat > "$TMP_DIR/borg-ssh.env" <<EOF
BORG_APPEND_ONLY=1
BORG_RESTRICT_TO_PATH=$TMP_DIR/backup/client1
EOF
TEST_SSH_CMD="borg serve"
run_wrapper
assert_eq "env file append-only exits 0" "0" "$RC"
assert_eq "env file args" "BORG_CALLED: [serve] [--restrict-to-path] [$TMP_DIR/backup/client1] [--append-only]" "$STDOUT"

# 10b. Env file without trailing newline still parsed (Finding #6)
printf 'BORG_APPEND_ONLY=1' > "$TMP_DIR/borg-ssh.env"
TEST_SSH_CMD="borg serve"
run_wrapper
assert_eq "env file no trailing newline" "BORG_CALLED: [serve] [--restrict-to-path] [$TMP_DIR/backup] [--append-only]" "$STDOUT"

# 11. BORG_APPEND_ONLY=0 / false does NOT enable --append-only
cat > "$TMP_DIR/borg-ssh.env" <<EOF
BORG_APPEND_ONLY=0
BORG_RESTRICT_TO_PATH=$TMP_DIR/backup
EOF
run_wrapper
assert_eq "append-only=0 exits 0" "0" "$RC"
assert_eq "append-only=0 omits flag" "BORG_CALLED: [serve] [--restrict-to-path] [$TMP_DIR/backup]" "$STDOUT"

cat > "$TMP_DIR/borg-ssh.env" <<EOF
BORG_APPEND_ONLY=false
BORG_RESTRICT_TO_PATH=$TMP_DIR/backup
EOF
run_wrapper
assert_eq "append-only=false exits 0" "0" "$RC"
assert_eq "append-only=false omits flag" "BORG_CALLED: [serve] [--restrict-to-path] [$TMP_DIR/backup]" "$STDOUT"

# 12. Invalid BORG_APPEND_ONLY rejected
cat > "$TMP_DIR/borg-ssh.env" <<EOF
BORG_APPEND_ONLY=maybe
EOF
run_wrapper
assert_eq "invalid append-only exits 1" "1" "$RC"

# 13. Path traversal / out-of-scope BORG_RESTRICT_TO_PATH rejected
for bad_path in "/" "/etc" "$TMP_DIR/backup/../etc" "relative/path" "$TMP_DIR/backup_other"
do
	cat > "$TMP_DIR/borg-ssh.env" <<EOF
BORG_RESTRICT_TO_PATH=$bad_path
EOF
	run_wrapper
	assert_eq "bad restrict path ($bad_path) exits 1" "1" "$RC"
done

# 14. Per-client wrapper CLI args
rm -f "$TMP_DIR/borg-ssh.env"
TEST_SSH_CMD="borg serve"
run_wrapper --restrict-to-path "$TMP_DIR/backup/client1" --append-only
assert_eq "per-client args exits 0" "0" "$RC"
assert_eq "per-client args" "BORG_CALLED: [serve] [--restrict-to-path] [$TMP_DIR/backup/client1] [--append-only]" "$STDOUT"

# 15. Per-client path cannot escape global BORG_RESTRICT_TO_PATH
cat > "$TMP_DIR/borg-ssh.env" <<EOF
BORG_RESTRICT_TO_PATH=$TMP_DIR/backup/client1
EOF
run_wrapper --restrict-to-path "$TMP_DIR/backup/client2"
assert_eq "per-client escape global exits 1" "1" "$RC"
rm -f "$TMP_DIR/borg-ssh.env"

# 15b. Duplicate --restrict-to-path rejected
TEST_SSH_CMD="borg serve"
run_wrapper --restrict-to-path "$TMP_DIR/backup/client1" --restrict-to-path "$TMP_DIR/backup"
assert_eq "duplicate --restrict-to-path exits 1" "1" "$RC"

# 15c. Per-key --restrict-to-path equal to /backup (or resolving via ..) rejected
run_wrapper --restrict-to-path "$TMP_DIR/backup"
assert_eq "per-key --restrict-to-path equal to root exits 1" "1" "$RC"

run_wrapper --restrict-to-path "$TMP_DIR/backup/client1/.."
assert_eq "per-key --restrict-to-path resolving to root exits 1" "1" "$RC"

run_wrapper --restrict-to-path=
assert_eq "empty --restrict-to-path= exits 1" "1" "$RC"

# 16. Non-blocking UNIX datagram audit socket (live listener + stale socket with no listener)
python3 - "$TMP_DIR/borg-wrapper.sock" "$TMP_DIR/audit.log" <<'PYEOF' &
import socket, sys
sock_path, out_path = sys.argv[1], sys.argv[2]
s = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
s.bind(sock_path)
s.settimeout(3.0)
data = s.recv(4096)
with open(out_path, "wb") as fh:
    fh.write(data)
s.close()
PYEOF
LISTENER_PID=$!
waited=0
while [ ! -S "$TMP_DIR/borg-wrapper.sock" ]; do
	if [ "$waited" -ge 50 ]; then
		kill "$LISTENER_PID" 2>/dev/null || true
		printf 'FAIL: audit socket did not appear within 2.5s\n' >&2
		exit 1
	fi
	sleep 0.05
	waited=$((waited + 1))
done
TEST_SSH_CMD="borg serve"
run_wrapper
wait "$LISTENER_PID"
assert_eq "sock audit log exits 0" "0" "$RC"
assert_contains "sock audit log records exec" "exec: borg serve" "$(cat "$TMP_DIR/audit.log")"

# Socket file still exists with no listener -> must not block!
run_wrapper
assert_eq "stale sock does not block" "0" "$RC"

printf 'Wrapper tests: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
