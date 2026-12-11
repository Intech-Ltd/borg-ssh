#!/bin/sh
#
# borg-serve-wrapper
#
# Target for `authorized_keys` `command="..."` for the `borg` SSH account.
#
# The client-supplied command arrives in SSH_ORIGINAL_COMMAND. We refuse
# anything that is not a plain `borg serve` invocation, then re-exec
# `borg serve` with server-side restrictions that the client cannot override.
#
set -eu
set -f

PATH=/usr/local/bin:/usr/bin:/bin
export PATH
umask 0077

BACKUP_ROOT=/backup
ENV_FILE=/run/borg-ssh.env
LOG_SOCK=/run/borg-wrapper.sock

audit_log() {
	if [ -S "$LOG_SOCK" ]; then
		python3 -c '
import socket, sys
s = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
s.setblocking(False)
try:
    s.sendto(("borg-serve-wrapper: " + sys.argv[1] + "\n").encode("utf-8", "replace"), sys.argv[2])
except OSError:
    pass
finally:
    s.close()
' "$*" "$LOG_SOCK" 2>/dev/null || true
	fi
}

reject() {
	audit_log "$*"
	printf 'borg-serve-wrapper: %s\n' "$*" >&2
	exit 1
}

parse_bool() {
	case "$1" in
	1 | true | TRUE | yes | YES)
		printf '1'
		;;
	0 | false | FALSE | no | NO | "")
		printf '0'
		;;
	*)
		reject "invalid BORG_APPEND_ONLY value"
		;;
	esac
}

canonicalise_under() {
	target="$1"
	root="$2"
	case "$target" in
	/*) ;;
	*)
		return 1
		;;
	esac
	canon_target="$(realpath -m -- "$target")"
	canon_root="$(realpath -m -- "$root")"
	if [ "$canon_target" = "$canon_root" ]; then
		printf '%s' "$canon_target"
		return 0
	fi
	case "$canon_target" in
	"$canon_root"/*)
		printf '%s' "$canon_target"
		return 0
		;;
	*)
		return 1
		;;
	esac
}

# Read validated config values as data (never source arbitrary shell code).
BORG_APPEND_ONLY=""
BORG_RESTRICT_TO_PATH=""
if [ -r "$ENV_FILE" ]; then
	while IFS='=' read -r key val || [ -n "$key" ]; do
		case "$key" in
		BORG_APPEND_ONLY)
			BORG_APPEND_ONLY="$val"
			;;
		BORG_RESTRICT_TO_PATH)
			BORG_RESTRICT_TO_PATH="$val"
			;;
		esac
	done < "$ENV_FILE"
fi

CLI_RESTRICT_TO_PATH=""
CLI_APPEND_ONLY="0"

while [ "$#" -gt 0 ]; do
	case "$1" in
	--restrict-to-path)
		if [ -n "$CLI_RESTRICT_TO_PATH" ]; then
			reject "invalid wrapper configuration: duplicate --restrict-to-path"
		fi
		if [ "$#" -lt 2 ]; then
			reject "invalid wrapper configuration: missing --restrict-to-path value"
		fi
		CLI_RESTRICT_TO_PATH="$2"
		shift 2
		;;
	--restrict-to-path=*)
		if [ -n "$CLI_RESTRICT_TO_PATH" ]; then
			reject "invalid wrapper configuration: duplicate --restrict-to-path"
		fi
		CLI_RESTRICT_TO_PATH="${1#--restrict-to-path=}"
		if [ -z "$CLI_RESTRICT_TO_PATH" ]; then
			reject "invalid wrapper configuration: missing --restrict-to-path value"
		fi
		shift
		;;
	--append-only)
		CLI_APPEND_ONLY="1"
		shift
		;;
	*)
		reject "invalid wrapper configuration argument"
		;;
	esac
done

APPEND_ONLY="$(parse_bool "${BORG_APPEND_ONLY:-}")"
if [ "$CLI_APPEND_ONLY" = "1" ]; then
	APPEND_ONLY="1"
fi

BACKUP_CANON="$(realpath -m -- "$BACKUP_ROOT")"
GLOBAL_RESTRICT="${BORG_RESTRICT_TO_PATH:-$BACKUP_ROOT}"
if ! GLOBAL_RESTRICT="$(canonicalise_under "$GLOBAL_RESTRICT" "$BACKUP_ROOT")"; then
	reject "BORG_RESTRICT_TO_PATH must be within $BACKUP_ROOT"
fi

if [ -n "$CLI_RESTRICT_TO_PATH" ]; then
	if ! RESTRICT_TO_PATH="$(canonicalise_under "$CLI_RESTRICT_TO_PATH" "$GLOBAL_RESTRICT")"; then
		reject "per-key --restrict-to-path must be within $GLOBAL_RESTRICT"
	fi
	if [ "$GLOBAL_RESTRICT" = "$BACKUP_CANON" ] && [ "$RESTRICT_TO_PATH" = "$BACKUP_CANON" ]; then
		reject "per-key --restrict-to-path must be a subdirectory of $BACKUP_ROOT"
	fi
else
	RESTRICT_TO_PATH="$GLOBAL_RESTRICT"
fi

# No interactive shell, no bare `ssh host`.
if [ -z "${SSH_ORIGINAL_COMMAND:-}" ]; then
	reject "refusing interactive session"
fi

# Reject control characters (newlines, tabs, ...) so the parsing below is safe.
# Append sentinel 'x' because command substitution strips trailing newlines.
stripped="$(printf '%s' "$SSH_ORIGINAL_COMMAND" | LC_ALL=C tr -d '[:print:]'; printf x)"
if [ "$stripped" != "x" ]; then
	reject "refusing command containing non-printable characters"
fi

# Split into words. The borg client never quotes its remote command, so plain
# word splitting is sufficient. Globbing remains disabled via `set -f`.
# shellcheck disable=SC2086
set -- $SSH_ORIGINAL_COMMAND

if [ "$#" -lt 2 ] || [ "$1" != "borg" ] || [ "$2" != "serve" ]; then
	reject "refusing command"
fi
shift 2

# Only allow the flags the borg client adds on its own. Everything else is
# rejected -- notably --restrict-to-path, --append-only and --storage-quota,
# which a client could otherwise use to widen the restrictions applied below.
count="$#"
i=0
while [ "$i" -lt "$count" ]; do
	arg="$1"
	shift
	case "$arg" in
	--info | --debug | --error | --critical | --umask=077)
		set -- "$@" "$arg"
		;;
	--debug-topic=*)
		topic="${arg#--debug-topic=}"
		case "$topic" in
		"" | *[!A-Za-z0-9._,-]*)
			reject "refusing unsupported argument"
			;;
		*)
			set -- "$@" "$arg"
			;;
		esac
		;;
	*)
		reject "refusing unsupported argument"
		;;
	esac
	i=$((i + 1))
done

if [ "$APPEND_ONLY" = "1" ]; then
	audit_log "exec: borg serve --restrict-to-path $RESTRICT_TO_PATH --append-only"
	exec borg serve --restrict-to-path "$RESTRICT_TO_PATH" --append-only "$@"
else
	audit_log "exec: borg serve --restrict-to-path $RESTRICT_TO_PATH"
	exec borg serve --restrict-to-path "$RESTRICT_TO_PATH" "$@"
fi
