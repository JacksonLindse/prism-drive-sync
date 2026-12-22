# Prism Drive Sync

Synchronize one Minecraft Java world between two Windows PCs through Google
Drive. Prism Launcher downloads the latest verified save before launch and
uploads changes after Minecraft exits.

**Experimental:** keep independent backups and test with a disposable world
first. The lock only protects launches that use the configured Prism hooks.
Never launch the same world through another launcher or directly while sync is
active. This project is independent of Mojang, Prism Launcher, Google, and
rclone.

## Start here

Read **[Windows installation and operations](docs/INSTALLATION.md)** for
requirements, first-PC setup, private second-PC pairing, updates, recovery,
uninstall, and OAuth troubleshooting.

Daily use:

1. Launch the configured instance and wait for the pre-launch download and
   lock check to finish.
2. After playing, quit Minecraft completely and leave Prism open.
3. Wait for **Google Drive verified. Safe to switch devices.** before using
   the other PC. A hidden progress window does not cancel an upload.
4. If setup or sync stops, do not launch the other PC. Inspect
   `%LOCALAPPDATA%\PrismDriveSync\sync.log` and follow the recovery guide.

## Safety and limits

- The tool keeps SHA-256 verification, incremental snapshots, a cross-device
  lock, staging and rollback copies, and interrupted-session recovery.
- Distant Horizons SQLite caches and Minecraft's `session.lock` are excluded.
- It does not merge conflicting saves, guarantee Minecraft-level integrity,
  or prune Drive history. Do not manually delete cloud files.
- `drive.conf`, tokens, `vault.json`, and handoff files are private. Do not
  publish or send them to support. Cloud data is compressed, not encrypted by
  this tool.
- Back up worlds independently. Keep both PCs closed if a lock or upload is
  unresolved.

## Offline tests

On Windows with Python 3.12 or newer and PowerShell:

```powershell
python -B -I tests/test_sync.py
python -B -I tests/test_drive.py
python -B -I tests/test_auth.py
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/test_setup.ps1
```

Tests use temporary worlds and simulated Drive responses; they do not perform
OAuth, contact real Drive, or launch Minecraft. GitHub Actions currently runs
on x64 Windows. ARM64 binary selection is fixture-tested, but native ARM64
execution is not covered by hosted CI.
