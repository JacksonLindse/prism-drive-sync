# Windows installation and operations

Prism Drive Sync supports Windows 10 22H2 and Windows 11 on x64 and ARM64.
Install Python 3.12 or newer with Tkinter. The progress window prefers
`pythonw.exe` and falls back to the selected Python interpreter. Use Windows
PowerShell 5.1 or newer.
Install Prism Launcher separately. The setup searches standard locations and
lets you select a portable/custom Prism instance. It does not require a
particular Minecraft or loader version.

Close Prism and Minecraft for setup, update, recovery and uninstall.
Unrelated Java applications may stay open if Windows exposes their command
lines. The engine checks Minecraft's world lock before starting work.

Use local NTFS storage. If the world is on a different drive from the state
directory, incoming saves and rollback copies use a .prism-drive-sync folder
next to the saves directory. Allow room for both on the game drive, and
room for the initial backup and verification download on the state drive.
Avoid junctions, symlinks and other tools syncing the same save.

## First PC (authoritative world)

1. Make an independent backup. Download/extract the project into a private,
   writable folder. Do not run files from an untrusted handoff.
2. Close Prism and Minecraft. Run `Install-Desktop.cmd`.
3. Select the Prism instance, then the existing Java world folder. For a
   custom install, enter the instance directory (the one containing
   `instance.cfg`) or its Prism data directory.
4. At Google sign-in, enter your own Google Desktop OAuth client JSON path
   (recommended), or press Enter to try rclone's shared client. Follow the
   authorization prompt and wait for token validation.
5. Keep Prism closed while setup seeds and verifies the initial snapshot and
   full test download. Do not switch devices until setup reports completion.
6. Transfer the generated `Laptop-Handoff.zip` privately to the second PC.
   It contains world/vault identifiers and setup scripts, not world data or
   OAuth tokens. Anyone with it can identify the linked private Drive items.
   Never commit, publish, or post this file.

You can automate selection with explicit values:

```powershell
.\Setup.ps1 -Mode Desktop `
  -Instance 'D:\Prism\instances\Survival' `
  -WorldName 'My World'
```

## Second PC

1. Install the same Java world version/mods as appropriate. Make an
   independent backup of any local save. Close Prism and Minecraft.
2. Extract the trusted private handoff and run `Install-Laptop.cmd` from its
   folder. Choose an instance with no conflicting save. The installer refuses
   to overwrite an existing destination without a verified local baseline.
3. Sign in independently with the same Google account. Use the same OAuth
   client as the first PC if you chose a personal client; transfer that
   client JSON privately and never put it in the handoff.
4. Wait for the download and full verification to finish before launching.

The handoff's world name is suggested; the script can use another empty
destination name. Custom instance selection is also supported:

```powershell
.\Setup.ps1 -Mode Laptop -Instance 'D:\Prism\instances\Survival'
```

## Updates

For installations with a custom state directory, pass -StateDirectory with
that same directory for update, recovery and uninstall. Never point the state
directory at a general documents folder or a Minecraft world.

Download a trusted newer copy of the project and run `Update.cmd`, or:

```powershell
.\Setup.ps1 -Mode Update
```

Update refuses to proceed while Prism/Minecraft is running or the saved world path
is missing. It verifies the pinned rclone archive and executable, atomically
replaces the installed engine, keeps a previous engine copy, and refreshes
only this tool's Prism hooks. It does not alter the world, Drive token,
baseline, or recovery state.

## Recovery

If a launch or upload stops, do not use the other PC. Keep the current world
and state directory intact, make a copy of the world, then inspect
`%LOCALAPPDATA%\PrismDriveSync\sync.log`. Close Prism and Minecraft and run
`Recover.cmd` only on the last active PC. Recovery may publish verified
pending local changes; it does not merge saves. If the save is unexpected,
preserve both local and cloud versions and investigate before continuing.

## Disconnect and uninstall

Run `Uninstall.cmd`. Type `YES` to remove the tool's managed Prism hooks and
installed `sync.py`/`rclone.exe`. The world, Drive credentials, snapshots,
baseline, logs, and recovery files are kept by default. Do not delete the
state directory until you have verified backups and no recovery is needed.

To remove known private settings as well, run:

```powershell
.\Setup.ps1 -Mode Uninstall -PurgePrivateState
```

After a second confirmation (DELETE), this removes only named state files.
Review backups, staging folders and other remaining files separately.
The installer never recursively deletes the state folder. If the instance config
was moved or edited, uninstall only removes commands that match this tool;
resolve any remaining Prism settings manually rather than restoring a stale
whole-file backup over newer settings.

## OAuth and private state

For a personal Google Desktop OAuth client, setup prints a sign-in link
using an available loopback port. Open it on the same PC within five minutes.
Setup uses PKCE, checks the callback state, and validates the new credentials
with rclone before replacing the configuration. Updates keep the existing login.

The optional shared rclone client still uses 127.0.0.1:53682. If the port is
reserved, use a personal Desktop client on both PCs for a new pairing.
For an existing pairing, keep the same client. Switching clients can prevent
access to existing files under the drive.file permission.

The private state directory contains OAuth credentials and recovery data.
Restrict access to your Windows account. Do not share `drive.conf`, a Google
client secret, `vault.json`, `device.json`, logs, or handoff archives.

## Troubleshooting

| Problem | Safe action |
| --- | --- |
| Python/Tkinter not found | Install Python 3.12+ with Tcl/Tk, then rerun setup. Avoid Microsoft Store aliases if they do not resolve to the installed runtime. |
| No Prism instance found | Use the custom path prompt, or pass the instance root with `-Instance`. It must contain `instance.cfg` and `mmc-pack.json`. |
| OAuth callback port unavailable | Use the personal client flow above for a new pairing. |
| Another device holds the lock | Finish or recover on the last active device. Never delete the lock or session files manually. |
| Local changes conflict with baseline | Preserve a copy; do not launch the other PC or force a download. Compare against the last verified snapshot before choosing a version. |
| No hook messages | Confirm the correct Prism instance and managed `PreLaunchCommand`/`PostExitCommand` settings under `[General]`; check that installed Python and `sync.py` paths exist. |
| Authorization expired | Preserve private state and reconnect the same account/client. Never post credentials or private IDs. |

## Verification coverage

The offline fixture suites cover PowerShell discovery/hook/lifecycle behavior,
Python sync/recovery logic, and simulated Drive API behavior. They do not run
real OAuth, touch live Minecraft/Drive data, or prove a fresh two-PC setup.
GitHub-hosted Windows CI is x64; ARM64 release selection is tested through
fixtures, but native ARM64 Windows and every Prism release are not currently
covered by hosted CI.
