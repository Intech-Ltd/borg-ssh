# BackupBorg with SSH

This is a build for a custom container containing BackupBorg with SSH support.

Hard-coded for our environment:

- DSM user ID 1027 (intech-backup)/group ID 100 (users)
- SSH server port 2222
- Synology backups location `/volume1/backups`
- SSH configuration: `/volume1/backups/.ssh-server`
