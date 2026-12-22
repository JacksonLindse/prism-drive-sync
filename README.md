# Prism Drive Sync

Play one Minecraft Java world locally on two Windows PCs. Prism Launcher pulls the latest verified save from Google Drive before Minecraft starts and publishes changes when Minecraft exits. Once the upload finishes, the first PC can be turned off.

**Experimental. Back up the world independently and test with a copy first.** The lock works only on devices using the paired Prism hooks. Launching another way can bypass it. This project is independent of Mojang, Prism Launcher and Google.

## Daily use

1. Launch the configured instance in Prism. Stay online while the script checks the lock and downloads changes. If it stops, investigate before launching again.
2. Play normally. The session covers the entire Minecraft process, including time in menus and other worlds in that instance.
3. Quit Minecraft completely and leave Prism running. Returning to the title screen does not trigger the upload.
4. Wait for **Google Drive verified. Safe to switch devices.** The progress window counts verified upload batches. Hiding it does not cancel the upload. Check the last entry in `%LOCALAPPDATA%\PrismDriveSync\sync.log` if in doubt.

## Requirements

- Windows x64, PowerShell 5.1, Windows tar, [Prism Launcher](https://prismlauncher.org/) and [Python 3.13 or newer](https://www.python.org/downloads/windows/) with Tkinter and pythonw. The Python engine uses only the standard library.
- Matching Minecraft Java **26.4.1 Fabric** instances with compatible mods and data packs. The installer checks Minecraft and loader type. Compare the mod lists yourself.
- One world per Windows user profile. Use a local NTFS volume shared by the instance and LocalAppData. Allow room for the live world, an initial backup, a previous copy and a staged restore. Avoid junctions, symlinks and folders managed by other sync clients.
- One Google account on both machines, enough Drive space for snapshots and an internet connection at launch and exit. History grows with changed data. There is no automatic cloud pruning.
- Disable other world sync tools. Check Prism global commands first. Enabling per-instance commands overrides inherited global commands. The installer refuses unrelated commands already present in the instance.

## First PC (authoritative save)

1. Download and extract this repository. Keep an independent backup outside the instance. Exit Prism and all Java processes.
2. Run `Install-Desktop.cmd`. Select the source instance and the world **folder**. The script downloads a pinned [rclone](https://rclone.org/drive/) build and checks its archive and executable hashes.
3. At the sign-in prompt enter the path to your private Google Desktop OAuth client JSON, or press Enter for the shared rclone client. Open the displayed loopback link on that PC and authorize access.
4. Keep Prism closed through the initial upload, lock check and full test download. Wait for **Setup complete**.
5. Transfer the generated **Laptop-Handoff.zip** privately to the second PC. It includes executable scripts, your world folder name and Drive file IDs. It excludes tokens, client secrets and save data. Only run a handoff you generated and trust.

For a nonstandard instance directory, run from the extracted folder in PowerShell. Substitute the actual instance root containing instance.cfg and the save folder name.

```powershell
.\Setup.ps1 -Mode Desktop -Instance 'D:\Prism\instances\Survival' -WorldName 'My World'
```

## Second PC

1. Prepare a matching instance without a save of the same name. Close Prism and Java.
2. Extract your private handoff. Run `Install-Laptop.cmd` from that folder. The public source alone cannot identify your vault.
3. Use the **same Google account and OAuth client** as the first PC. If you used a personal client, securely transfer its JSON separately. Each PC signs in independently.
4. Wait for setup to download and verify the save. For a custom path, use `.\Setup.ps1 -Mode Laptop -Instance 'D:\Prism\instances\Survival'` inside the extracted handoff.
5. First test each PC by launching to the title screen and quitting. Verify the pre-launch and post-exit messages in the log. Then test an actual change on a disposable world before relying on the setup.

## Google sign-in

rclone handles OAuth and token refresh. The Python engine uses the Drive v3 API to manage snapshots and locks. Access uses the [drive.file scope](https://developers.google.com/workspace/drive/api/guides/api-specific-auth), which covers files created by or made available to the OAuth app.

If Google blocks the shared login with a sign-in rate limit, retry later or set up a personal client before initializing the first PC.

1. Create a [Google Cloud project](https://console.cloud.google.com/projectcreate) and enable the [Drive API](https://console.cloud.google.com/apis/library/drive.googleapis.com).
2. Configure [Google Auth Platform](https://console.cloud.google.com/auth/overview) with your email, External audience and your own account as a test user.
3. Create a **Desktop app** OAuth client and save its JSON privately. Test-mode authorizations may expire after seven days. Reauthorize with the same client if necessary.

The installer uses rclone's default loopback port. A reserved or occupied port can block sign-in. This package targets x64 and does not include an ARM64-specific OAuth workaround.

## What the hooks do

- **Setup** writes the Python commands under `[General]` in instance.cfg and saves a backup. Close Prism before changing that file. The installed code, credentials, state and logs live in `%LOCALAPPDATA%\PrismDriveSync`. Keep that directory private. The OAuth configuration contains credentials. Cloud data is compressed and is not independently encrypted by this tool.
- **Launch** checks local SHA-256 hashes against the last verified baseline. It refuses unknown changes. Each Drive head points to a manifest and a single [pre-generated file ID](https://developers.google.com/workspace/drive/api/guides/manage-uploads#id). Devices contend to create that same ID and check ownership before proceeding. Locks have no automatic timeout.
- **Incoming changes** are assembled in a staging folder using unchanged local files and downloaded packs. The script verifies file hashes before swapping folders. It retains one previous local rollback. Distant Horizons SQLite caches stay local and can be hard-linked between copies. Minecraft's session.lock is excluded.
- **Exit** scans the save, compresses changed files into batches, checks Drive checksums and publishes a new manifest when necessary. Advancing the shared head supplies a fresh lock ID. The local session record is removed after verification. No world changes means no new world snapshot.
- **Limits** include no conflict merging, no offline handoff and no guarantee of Minecraft-level integrity. Hashes detect mismatched bytes. They cannot establish that a world is playable. Cloud packs and manifests depend on one another. Do not manually remove them.

## Troubleshooting and recovery

| Symptom | Action |
| --- | --- |
| Another device holds the lock | Finish syncing on the device that last played. Do not delete session records. |
| Crash or failed upload | Keep the other PC closed. Back up the current world and inspect the log on the last active PC. If that save is sound, close Prism and Java there and run `Recover.cmd`. It can publish pending changes. |
| Unexpected local changes | Preserve both versions. Check the baseline and latest Drive snapshot before deciding which progress to keep. Recovery does not merge saves. |
| No pre or post messages | Verify the correct instance, the three command settings under `[General]`, and that the Python and sync.py paths still exist. |
| Authorization expired | Close Prism, preserve your private state and reconnect the same account and client. Never post drive.conf, a token, client JSON or a handoff in an issue. |

To disable sync, finish the last upload, close Prism and restore the previous instance command settings from `instance.cfg.before`. Keep unrelated recent settings intact. The world remains a normal Java save.

## Offline tests

Run these from the repository root on Windows. They use temporary worlds, a simulated Drive API and a throwaway INI file. They do not sign in or launch Minecraft.

```powershell
python -I tests/test_sync.py
python -I tests/test_drive.py
powershell.exe -NoProfile -File tests/hooks.ps1
```

The original desktop installation was tested with a real incoming save, a competing lock claim and a title-screen exit. The public installer adds world selection and a separate storage directory. The offline tests do not cover a fresh two-PC installation.
