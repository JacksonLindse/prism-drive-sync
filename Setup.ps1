param(
    [ValidateSet('Desktop','Laptop','Recover','Connect','Check','Update','Uninstall')]
    [string]$Mode='Desktop',
    [string]$Instance,
    [string]$ClientJson,
    [string]$WorldName,
    [string]$StateDirectory,
    [switch]$PurgePrivateState
)
$ErrorActionPreference='Stop'
Import-Module -Name (Join-Path $PSScriptRoot 'Setup.Core.psm1') -Force
$homeDir=if($StateDirectory){[IO.Path]::GetFullPath($StateDirectory)}else{Join-Path $env:LOCALAPPDATA 'PrismDriveSync'}
$rclone=Join-Path $homeDir 'rclone.exe'
$conf=Join-Path $homeDir 'drive.conf'
$engine=Join-Path $homeDir 'sync.py'
$device=Join-Path $homeDir 'device.json'
$link=Join-Path $homeDir 'vault.json'
$utf8=New-Object System.Text.UTF8Encoding($false)
function Write-LocalText([string]$path,[string]$value){[IO.File]::WriteAllText($path,$value,$utf8)}
function Invoke-WorldSync([string]$operation) {
    & $python -I $engine $operation
    if($LASTEXITCODE -ne 0){throw "Sync stopped. See $homeDir\sync.log. Do not play on another computer."}
}
function Check-Closed {
    if(Get-Process -Name prismlauncher -ErrorAction SilentlyContinue){throw 'Fully exit Prism Launcher first.'}
    if(Get-Process -Name javaw,java -ErrorAction SilentlyContinue){
        $clients=Get-CimInstance Win32_Process -Filter "Name='java.exe' OR Name='javaw.exe'"
        foreach($client in $clients){
            if(!$client.CommandLine -or $client.CommandLine -match '(?i)net\.minecraft\.client|KnotClient|PrismLauncher|--gameDir\b|--launchTarget\s+\S*client'){
                throw 'Close Minecraft or any unidentifiable Java processes before setup.'
            }
        }
    }
}
function Install-Rclone {
    $architecture=Get-OperatingSystemArchitecture
    $asset=Get-RcloneAsset -Architecture $architecture -Version '1.76.1'
    if(Install-RcloneBinary -InstallDirectory $homeDir -Asset $asset){
        Write-Host "rclone $($asset.Version) verified and installed for $architecture."
    } else {Write-Host "rclone $($asset.Version) is already installed and verified."}
}
function Connect-Drive {
    if((Test-Path -LiteralPath $conf) -and (Select-String -LiteralPath $conf -Pattern '^token = .+')){
        & $rclone about vault: --config $conf --json --retries 1 | Out-Null
        if($LASTEXITCODE -eq 0){return}
        throw 'Existing Drive authorization failed. Check your connection. For expired authorization follow README.md.'
    }
    if(!$ClientJson){
        Write-Host 'For your own Google Desktop app, enter its downloaded client JSON path. On both PCs use the same app.'
        $ClientJson=(Read-Host 'JSON path (recommended), or Enter to try the shared rclone client').Trim().Trim('"')
    }
    if($ClientJson){
        & $python -B -I (Join-Path $PSScriptRoot 'drive_auth.py') $homeDir $ClientJson
        if($LASTEXITCODE -ne 0){throw 'Personal Google sign-in was not completed.'}
        return
    } else {
        Assert-RcloneOAuthPortAvailable
        & $rclone config create vault drive scope drive.file config_auth_no_browser true --config $conf --no-output
    }
    if($LASTEXITCODE -ne 0 -or !(Select-String -LiteralPath $conf '^token = .+')){
        try {Assert-RcloneOAuthPortAvailable} catch {throw $_.Exception.Message}
        throw 'Sign-in did not finish. Check the rclone message above, then run setup again. The token was not verified.'
    }
}
if($Mode -in 'Update','Uninstall','Desktop','Laptop' -and (Test-Path -LiteralPath "$homeDir\session.json")){
    throw 'Unfinished session. Inspect sync.log and recover on the last active computer first.'
}
if($Mode -eq 'Uninstall'){
    Check-Closed
    if(!(Test-Path -LiteralPath $device)){throw "No Prism Drive Sync install was found in '$homeDir'."}
    $world=(Get-Content -Encoding UTF8 -Raw -LiteralPath $device | ConvertFrom-Json).world
    if(!$world){throw 'The saved device configuration is invalid; no files were removed.'}
    $instance=Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $world))
    $uninstallPlan=Get-PrismUninstallPlan -StateDirectory $homeDir -PurgePrivateState:$PurgePrivateState
    $answer=Read-Host 'Remove the Prism sync hooks and program files? Your world and private recovery/Drive state will be kept. Type YES to continue'
    if($answer -cne 'YES'){Write-Host 'Uninstall cancelled. Nothing was removed.'; return}
    if($uninstallPlan.RemovePrivateState){
        $purge=Read-Host "This permanently removes known Drive settings, indexes, and logs from '$homeDir'. Type DELETE to confirm"
        if($purge -cne 'DELETE'){Write-Host 'Uninstall cancelled. No hooks, program files, or private state were changed.'; return}
    }
    if(Test-Path -LiteralPath (Join-Path $instance 'instance.cfg')){
        Remove-PrismHooks -InstancePath $instance -ExpectedEngine $engine -BackupPath (Join-Path $homeDir 'instance.cfg.before') | Out-Null
    }
    foreach($program in $uninstallPlan.ProgramFiles){Remove-Item -LiteralPath $program -Force -ErrorAction SilentlyContinue}
    if($uninstallPlan.RemovePrivateState){
        # Only remove known files. Never recursively remove a user-specified directory.
        foreach($name in 'drive.conf','drive.conf.old','device.json','world.json','vault.json','initializing.json','initial-head.json','initial-snapshot.json','baseline.json','running.lock','verified.flag','sync.log'){
            $item=Join-Path $homeDir $name
            if(Test-Path -LiteralPath $item -PathType Leaf){Remove-Item -LiteralPath $item -Force}
        }
        if(!(Get-ChildItem -LiteralPath $homeDir -Force | Select-Object -First 1)){
            [IO.Directory]::Delete($homeDir,$false)
        }
        Write-Host 'Known private settings removed. Review remaining local backups and files separately.'
    } else {Write-Host "Uninstall complete. Recovery data and credentials remain in '$homeDir'."}
    return
}
$pythonInfo=Get-CompatiblePython
$python=$pythonInfo.Python
if($Mode -eq 'Check'){Write-Host $python; return}
if($Mode -eq 'Update'){
    Check-Closed
    if(!(Test-Path -LiteralPath $device)){throw "No existing install was found in '$homeDir'. Run first-device or second-device setup before updating."}
    $saved=(Get-Content -Encoding UTF8 -Raw -LiteralPath $device | ConvertFrom-Json)
    if(!$saved.world -or !(Test-Path -LiteralPath (Join-Path $saved.world 'level.dat'))){throw 'The saved world path is missing. Keep private state and resolve the path before updating.'}
    New-Item -Path $homeDir -ItemType Directory -Force | Out-Null
    $instance=Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $saved.world))
    Set-PrismHooks -InstancePath $instance -Python $python -Engine $engine -CheckOnly | Out-Null
    Install-Rclone
    if(Update-InstalledEngine -SourcePath (Join-Path $PSScriptRoot 'sync.py') -TargetPath $engine){
        Write-Host 'Sync engine updated; a recoverable previous copy was retained.'
    } else {Write-Host 'Sync engine is already up to date.'}
    $instanceConfigBackup=Join-Path $homeDir 'instance.cfg.before'
    Set-PrismHooks -InstancePath $instance -Python $python -Engine $engine -BackupPath $instanceConfigBackup | Out-Null
    Write-Host 'Update complete. Your world, Drive state, and credentials were not changed.'
    return
}
New-Item -Path $homeDir -ItemType Directory -Force | Out-Null
Install-Rclone
if($Mode -eq 'Connect'){Connect-Drive;return}
Check-Closed
if($Mode -eq 'Recover'){Invoke-WorldSync recover;return}
if(!$Instance){
        $roots=@(
            (Join-Path $env:APPDATA 'PrismLauncher'),
            (Join-Path $env:LOCALAPPDATA 'PrismLauncher'),
            (Join-Path $env:APPDATA 'PrismLauncher-Portable'),
            (Join-Path $env:ProgramFiles 'PrismLauncher'),
            $PSScriptRoot
        )
        $launcher=Get-Command prismlauncher.exe -ErrorAction SilentlyContinue | Select-Object -First 1
        if($launcher){$roots+=Split-Path -Parent $launcher.Source}
        $opts=@(Get-PrismInstances -Roots $roots)
        if(!$opts.Count){Write-Host 'No standard Prism instances were found.'}
        else {Write-Host 'Found Prism instances:'}
        for($i=0;$i -lt $opts.Count;$i++){Write-Host "[$i] $($opts[$i].Name) — $($opts[$i].Path)"}
        $selection=Read-Host 'Select an instance number, or enter C to locate a portable/custom Prism folder'
        if($selection -match '^\d+$' -and [int]$selection -lt $opts.Count){
            $Instance=(Select-PrismInstance -Instances $opts -Selection $selection).Path
        } elseif($selection -match '^[cC]$'){
            $custom=(Read-Host 'Enter the Prism instance folder or Prism data folder').Trim().Trim('"')
            $customOptions=@(Get-PrismInstances -Roots @($custom))
            if(!$customOptions.Count){throw 'No instance.cfg and mmc-pack.json were found in that folder. Select the instance or Prism data folder.'}
            for($i=0;$i -lt $customOptions.Count;$i++){Write-Host "[$i] $($customOptions[$i].Name) — $($customOptions[$i].Path)"}
            if($customOptions.Count -eq 1){$Instance=$customOptions[0].Path}
            else {
                $customNumber=Read-Host 'Select the Prism instance number'
                if($customNumber -notmatch '^\d+$' -or [int]$customNumber -ge $customOptions.Count){throw 'Invalid instance'}
                $Instance=(Select-PrismInstance -Instances $customOptions -Selection $customNumber).Path
            }
        } else {throw 'Invalid instance selection'}
} else {
        $opts=@(Get-PrismInstances -Roots @($Instance))
        if($opts.Count -ne 1){throw 'The selected folder is not a supported Prism instance.'}
        $Instance=$opts[0].Path
}
$Instance=(Resolve-Path -LiteralPath $Instance).Path
$instanceConfigBackup=Join-Path $homeDir 'instance.cfg.before'
Set-PrismHooks -InstancePath $Instance -Python $python -Engine $engine -BackupPath $instanceConfigBackup -CheckOnly | Out-Null
$instanceInfo=@(Get-PrismInstances -Roots @($Instance))[0]
$game=$instanceInfo.GameDirectory
$saves=$instanceInfo.SavesDirectory
if($Mode -eq 'Laptop'){
    $handoff=Read-PrismHandoff -Directory $PSScriptRoot
    $linkedWorldName=$handoff.WorldName
    if(!$WorldName){
        Write-Host "The linked world folder is '$linkedWorldName'."
        $destinationName=(Read-Host 'Press Enter to use it, or enter a different empty destination folder name').Trim()
        $WorldName=if($destinationName){$destinationName}else{$linkedWorldName}
    }
} elseif(!$WorldName){
    $worlds=@(Get-WorldCandidates -SavesDirectory $saves)
    if(!$worlds.Count){throw 'No Java worlds found in this instance.'}
    for($j=0;$j -lt $worlds.Count;$j++){Write-Host "[$j] $($worlds[$j].Name)"}
    $selection=Read-Host 'Select the source world folder number'
    $WorldName=(Select-PrismWorld -Worlds $worlds -Selection $selection).Name
}
if($WorldName -isnot [string] -or !$WorldName -or $WorldName -match '[. ]$' -or $WorldName.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0 -or $WorldName -match '^(CON|AUX|PRN|NUL|COM[0-9]|LPT[0-9])(\.|$)'){throw 'Invalid world folder name'}
$world=Join-Path $saves $WorldName
if((Test-Path -LiteralPath $device) -and (Get-Content -Encoding UTF8 -Raw -LiteralPath $device | ConvertFrom-Json).world -ne $world){throw 'This PC is already bound to a different instance.'}
if($Mode -eq 'Laptop'){
    Assert-WorldDestination -WorldPath $world -Mode Laptop -HasBaseline:(Test-Path -LiteralPath "$homeDir\baseline.json")
    $handoffLink=Join-Path $PSScriptRoot 'vault.json'
    if((Test-Path -LiteralPath $link) -and (Get-FileHash -LiteralPath $link).Hash -ne (Get-FileHash -LiteralPath $handoffLink).Hash){throw 'Different vault already connected'}
    if(!(Test-Path -LiteralPath $link)){Copy-Item -LiteralPath $handoffLink -Destination $link}
    New-Item -ItemType Directory -Path "$game\saves" -Force | Out-Null
} else {Assert-WorldDestination -WorldPath $world -Mode Desktop}
Write-LocalText $device (@{world=$world}|ConvertTo-Json -Compress)
Update-InstalledEngine -SourcePath (Join-Path $PSScriptRoot 'sync.py') -TargetPath $engine | Out-Null
Connect-Drive
Check-Closed
if($Mode -eq 'Desktop' -and !(Test-Path -LiteralPath $link)){Invoke-WorldSync seed}
if(Test-Path -LiteralPath "$homeDir\session.json"){throw 'An unfinished session exists. See README.md.'}
Invoke-WorldSync test
if($Mode -eq 'Desktop' -and !(Test-Path -LiteralPath "$homeDir\verified.flag")){
    Invoke-WorldSync verify
    Write-LocalText "$homeDir\verified.flag" 'verified'
}
Check-Closed
Set-PrismHooks -InstancePath $Instance -Python $python -Engine $engine -BackupPath $instanceConfigBackup | Out-Null
if($Mode -eq 'Desktop'){
    $worldInfo=Join-Path $homeDir 'world.json'
    Write-LocalText $worldInfo (@{name=$WorldName}|ConvertTo-Json -Compress)
    New-PrismHandoff -SourceDirectory $PSScriptRoot -StateDirectory $homeDir -Destination "$PSScriptRoot\Laptop-Handoff.zip"
    Write-Host "Transfer Laptop-Handoff.zip to the other PC. No Google tokens included."
}
Write-Host 'Setup complete. Launch this instance normally. Wait for Drive verified before switching.'
