# Windows installation and operations

Prism Drive Sync supports Windows 10 22H2 and Windows 11 on x64 and ARM64.
The supported runtime is Python 3.12 or newer with Tkinter and a matching
`pythonw.exe`; PowerShell 5.1 is included with supported Windows releases.
Install Prism Launcher separately. The setup searches standard locations and
lets you select a portable/custom Prism instance. It does not require a
particular Minecraft or loader version.

Keep Prism Launcher and all Java/Minecraft processes closed during setup,
updates, recovery, and uninstall. Use a local NTFS volume; the world and
`%LOCALAPPDATA%\PrismDriveSync` must be on the same volume so verified staging
and atomic swaps work. Avoid junctions, symlinks, and other sync clients
inside the world folder.

## First PC (authoritative world)

1. Make an independent backup. Download/extract the project into a private,
   writable folder. Do not run files from an untrusted handoff.
2. Close Prism and Minecraft. Run `Install-Desktop.cmd`.
3. Select the Prism instance, then the existing Java world folder. For a
   custom install, enter the instance directory (the one containing
   `instance.cfg`) or its Prism data directory.
4. At Google sign-in, enter your own Google Desktop OAuth client JSON path
   (recommended), or press Enter to try rclone's shared client. Follow the
   rclone authorization prompt and wait for token validation.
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
   independent backup of any local save. Close Prism and Java.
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

Download a trusted newer copy of the project and run `Update.cmd`, or:

```powershell
.\Setup.ps1 -Mode Update
```

Update refuses to proceed while Prism/Java is running or the saved world path
is missing. It verifies the pinned rclone archive and executable, atomically
replaces the installed engine, keeps a previous engine copy, and refreshes
only this tool's Prism hooks. It does not alter the world, Drive token,
baseline, or recovery state.

## Recovery

If a launch or upload stops, do not use the other PC. Keep the current world
and state directory intact, make a copy of the world, then inspect
`%LOCALAPPDATA%\PrismDriveSync\sync.log`. Close Prism and Java and run
`Recover.cmd` only on the last active PC. Recovery may publish verified
pending local changes; it does not merge saves. If the save is unexpected,
preserve both local and cloud versions and investigate before continuing.

## Disconnect and uninstall

Run `Uninstall.cmd`. Type `YES` to remove the tool's managed Prism hooks and
installed `sync.py`/`rclone.exe`. The world, Drive credentials, snapshots,
baseline, logs, and recovery files are kept by default. Do not delete the
state directory until you have verified backups and no recovery is needed.

For explicit full cleanup, run:

```powershell
.\Setup.ps1 -Mode Uninstall -PurgePrivateState
```

This asks for a second confirmation (`DELETE`) before removing the private
state directory. It still does not delete world data. If the instance config
was moved or edited, uninstall only removes commands that match this tool;
resolve any remaining Prism settings manually rather than restoring a stale
whole-file backup over newer settings.

## OAuth and private state

rclone 1.76.1 uses the fixed callback `127.0.0.1:53682`; it does not support
choosing another local port. Setup checks whether the port is available before
starting a new authorization. If it is occupied or reserved, close the
process using it and retry. If Windows reserves it, authorize on another
trusted machine using the same rclone release, answer **No** to browser
authentication on the target PC, and follow
[rclone's remote setup instructions](https://rclone.org/remote_setup/) to
generate a config token. Transfer the resulting private `drive.conf` securely
to `%LOCALAPPDATA%\PrismDriveSync\drive.conf`; never put it in the project or
handoff. Do not paste tokens into chat, logs, issues, or command history.

The private state directory contains OAuth credentials and recovery data.
Restrict access to your Windows account. Do not share `drive.conf`, a Google
client secret, `vault.json`, `device.json`, logs, or handoff archives.

## Troubleshooting

| Problem | Safe action |
| --- | --- |
| Python/Tkinter not found | Install Python 3.12+ with Tcl/Tk and `pythonw.exe`, then rerun setup. Avoid Microsoft Store aliases if they do not resolve to the installed runtime. |
| No Prism instance found | Use the custom path prompt, or pass the instance root with `-Instance`. It must contain `instance.cfg` and `mmc-pack.json`. |
| OAuth callback port unavailable | Free port 53682 and retry; if Windows reserves it, use rclone's remote setup flow above. |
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
