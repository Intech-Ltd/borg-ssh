# BorgBackup with SSH

This is a build for a custom container containing BorgBackup with SSH support.

Hard-coded for our environment:

- DSM user ID 1027 (intech-backup)/group ID 100 (users)
- SSH server port 2222
- Synology backups location `/volume1/backups`
- SSH configuration: `/volume1/borg-ssh-config`

## Security model

The `borg` account is **not** a general-purpose shell account. Every SSH key in
`authorized_keys` must specify `restrict` and
`command="/usr/local/bin/borg-serve-wrapper ..."` (validated at container
startup by `entrypoint.sh`), which:

1. Rejects interactive sessions (no `SSH_ORIGINAL_COMMAND`).
2. Rejects any command that is not `borg serve`, as well as any non-printable
   characters.
3. Rejects any client-supplied `borg serve` flag other than the supported
   logging flags (`--info`, `--debug`, `--error`, `--critical`, and
   `--debug-topic=...`) and `--umask=077`, so a client cannot widen the
   restrictions below.
4. Executes `borg serve --restrict-to-path /backup/<client>` (and optionally
   `--append-only`), isolating each client key to its own repository subpath.

Without the wrapper, anyone holding an authorised key would get arbitrary
`/bin/sh -c <command>` execution and could read or delete other repositories
under `/backup`.

The SSH host key and `authorized_keys` live in `/volume1/borg-ssh-config`,
deliberately **outside** `/backup`, so `borg serve` cannot reach them.

## First-time setup

The `/config` mount is read-only, so the host key and `authorized_keys` must be
created on the host before the first start.

```sh
mkdir -p /volume1/borg-ssh-config
chmod 700 /volume1/borg-ssh-config

# SSH host key
ssh-keygen -q -t ed25519 -N '' -f /volume1/borg-ssh-config/ssh_host_ed25519_key

# Authorised client keys (one per line, with restrict and per-client path
# isolation). Run `docker compose restart` after changing this file.
cat >> /volume1/borg-ssh-config/authorized_keys <<'EOF'
restrict,command="/usr/local/bin/borg-serve-wrapper --restrict-to-path /backup/myrepo" <ssh-ed25519 AAAA... client1>
EOF
chmod 600 /volume1/borg-ssh-config/authorized_keys
sudo chown -R root:root /volume1/borg-ssh-config
```

By default, `compose.yaml` binds port `2222` to `127.0.0.1`. Set `BIND_IP` to
your NAS LAN IP before starting the container:

```sh
BIND_IP=192.168.1.10 docker compose up -d --build
```

## Client usage

Initialise the repo, e.g.:

```sh
export BORG_REPO="ssh://borg@nas:2222/backup/myrepo"
export BORG_RSH="ssh -i ~/.ssh/borg_key -o IdentitiesOnly=yes"

borg init --encryption=repokey
```

`IdentitiesOnly=yes` is recommended: if the local agent holds many keys, `sshd`
may exhaust its authentication attempts before offering the right one.

Set a passphrase, make a note of it (e.g. in a password manager) and save it to a file (e.g. `~/.borg_passphrase`, mode `0600`).

Run a backup and list available backups, e.g.:

```sh
export BORG_PASSCOMMAND="cat ~/.borg_passphrase"
borg create ::{now} /path/to/data
borg list
```

## Optional hardening

- `BORG_APPEND_ONLY=1` (or `true`/`yes`) in the container environment enforces
  `--append-only` for all clients, preventing existing repository data segments
  from being deleted or overwritten (even if a client runs `borg delete` or
  `borg prune`, data remains recoverable server-side via the transaction log).
  Set to `0`/`false`/`no` (or unset) when running `borg compact` to reclaim space.
- `BORG_RESTRICT_TO_PATH=/backup/myrepo` restricts the global root path
  (must be an absolute path under `/backup`). Per-key `--restrict-to-path`
  options in `authorized_keys` must remain within this path.
- `BORG_MEM_LIMIT=512m` adjusts the container memory limit in `compose.yaml`
  (useful when running `borg check` or `borg compact` on large repositories).

`BORG_APPEND_ONLY` and `BORG_RESTRICT_TO_PATH` are validated at startup by
`entrypoint.sh` and written to `/run/borg-ssh.env` for `borg-serve-wrapper`.

## Testing and linting

Run the shell linter and unit test suite locally:

```sh
shellcheck entrypoint.sh borg-serve-wrapper.sh tests/*.sh
sh tests/run_tests.sh
```
