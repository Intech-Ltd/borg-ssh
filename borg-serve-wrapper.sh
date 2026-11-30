#!/bin/sh
#
# borg-serve-wrapper
#
# ForceCommand target for the `borg` SSH account.
#
# The client-supplied command arrives in SSH_ORIGINAL_COMMAND. We refuse
# anything that is not a plain `borg serve` invocation, then re-exec
# `borg serve` with server-side restrictions that the client cannot override.
#
# Rationale: without this, every holder of an authorized key gets an arbitrary
# `/bin/sh -c <command>` execution path (e.g. `rm -rf /backup/other-repo`).
#
set -eu

PATH=/usr/local/bin:/usr/bin:/bin
export PATH
umask 0077

RESTRICT_TO_PATH="${BORG_RESTRICT_TO_PATH:-/backup}"

log() {
    echo "borg-serve-wrapper: $*" >&2
}

case "$RESTRICT_TO_PATH" in
    /*) ;;
    *)
        log "BORG_RESTRICT_TO_PATH must be an absolute path"
        exit 1
        ;;
esac

# No interactive shell, no bare `ssh host`.
if [ -z "${SSH_ORIGINAL_COMMAND:-}" ]; then
    log "refusing interactive session"
    exit 1
fi

# Reject control characters (newlines, tabs, ...) so the parsing below is safe.
if [ -n "$(printf '%s' "$SSH_ORIGINAL_COMMAND" | tr -d '[:print:]')" ]; then
    log "refusing command containing non-printable characters"
    exit 1
fi

# Split into words. The borg client never quotes its remote command, so plain
# word splitting is sufficient. Disable globbing while doing it.
set -f
# shellcheck disable=SC2086
set -- $SSH_ORIGINAL_COMMAND
set +f

if [ "$#" -lt 2 ] || [ "$1" != "borg" ] || [ "$2" != "serve" ]; then
    log "refusing command: $SSH_ORIGINAL_COMMAND"
    exit 1
fi
shift 2

# Only allow the flags the borg client adds on its own. Everything else is
# rejected -- notably --restrict-to-path, --append-only and --storage-quota,
# which a client could otherwise use to widen the restrictions applied below.
extra_args=""
for arg in "$@"; do
    case "$arg" in
        --info|--debug)
            extra_args="$extra_args $arg"
            ;;
        *)
            log "refusing unsupported argument: $arg"
            exit 1
            ;;
    esac
done

log "exec: borg serve --restrict-to-path $RESTRICT_TO_PATH${BORG_APPEND_ONLY:+ --append-only}$extra_args"

# shellcheck disable=SC2086
exec borg serve \
    --restrict-to-path "$RESTRICT_TO_PATH" \
    ${BORG_APPEND_ONLY:+--append-only} \
    $extra_args
