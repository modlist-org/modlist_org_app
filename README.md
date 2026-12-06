# modlist.org App -> NeoUMM Auto-Migrator (v0.9.0)

`modlist.org app` has been superseded by **NeoUMM** ([neoumm.modlist.org](https://neoumm.modlist.org)).

This v0.9.0 release is a minimal auto-migrator that:
1. Fetches the latest release from [`modlist-org/NeoUMM`](https://github.com/modlist-org/NeoUMM/releases/latest).
2. Downloads the installer matching the current OS and architecture with SHA-256 verification.
3. Saves it to a permanent user-writable directory and launches NeoUMM detached.
4. On Windows Inno Setup installs, triggers silent cleanup of the old `modlist.org` install and exits.
