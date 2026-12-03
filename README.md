# BorgBackup with SSH

This is a build for a custom container containing BorgBackup with SSH support.

Hard-coded for our environment:

- DSM user ID 1027 (intech-backup)/group ID 100 (users)
- SSH server port 2222
- Synology backups location `/volume1/backups`
- SSH configuration: `/volume1/borg-ssh-config`

## Security model

The `borg` account is **not** a general-purpose shell account. Every SSH
connection is forced through `/usr/local/bin/borg-serve-wrapper`, which:

1. Rejects interactive sessions (no `SSH_ORIGINAL_COMMAND`).
2. Rejects any command that is not `borg serve`.
3. Rejects any client-supplied `borg serve` flag other than the supported
   logging flags (`--info`, `--debug`, `--error`, `--critical`, and
   `--debug-topic=...`), so a client cannot widen the restrictions below.
4. Executes `borg serve --restrict-to-path /backup`, which confines all
   repository access to `/backup`.

Without the wrapper, anyone holding an authorized key would get arbitrary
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

# Authorized client keys (one per line)
cp /path/to/client_key.pub /volume1/borg-ssh-config/authorized_keys
chmod 600 /volume1/borg-ssh-config/authorized_keys
```

Then start the container:

```sh
docker compose up -d --build
```

## Client usage

```sh
export BORG_REPO="ssh://borg@nas:2222/backup/myrepo"
export BORG_RSH="ssh -i ~/.ssh/borg_key -o IdentitiesOnly=yes"

borg init --encryption=repokey
borg create ::{now} /path/to/data
borg list
```

`IdentitiesOnly=yes` is recommended: if the local agent holds many keys, sshd
may exhaust its authentication attempts before offering the right one.

## Optional hardening

Set `BORG_APPEND_ONLY=1` in the container environment to make `borg serve`
append-only, so clients cannot delete archives or prune.

To restrict all clients to a single repository, set
`BORG_RESTRICT_TO_PATH=/backup/myrepo` (must be an absolute path).
