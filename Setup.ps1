param([ValidateSet('Desktop','Laptop','Recover','Connect','Check')][string]$Mode='Desktop',[string]$Instance,[string]$ClientJson,[string]$WorldName)
$ErrorActionPreference='Stop'
$homeDir=Join-Path $env:LOCALAPPDATA 'PrismDriveSync'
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
    if(Get-Process -Name prismlauncher,javaw,java -ErrorAction SilentlyContinue){throw 'Fully exit Prism Launcher and Minecraft, then rerun setup.'}
}
function Get-PythonPath {
    $candidates=@("$env:LOCALAPPDATA\Programs\Python\Python313\python.exe","$env:LOCALAPPDATA\Programs\Python\Python314\python.exe")
    $candidates+=@(Get-ChildItem "$env:LOCALAPPDATA\Programs\Python\Python*\python.exe" -ErrorAction SilentlyContinue | ForEach-Object FullName)
    if(Get-Command py.exe -ErrorAction SilentlyContinue){
        $candidates+=(& py.exe -3 -I -c "import sys; print(sys.executable)")
    }
    $candidates+=@(Get-Command python.exe -ErrorAction SilentlyContinue | Where-Object {$_.Source -notlike '*WindowsApps*'} | ForEach-Object {$_.Source})
    foreach($item in $candidates){
        if($item -and (Test-Path -LiteralPath $item) -and (Test-Path -LiteralPath (Join-Path (Split-Path -Parent $item) 'pythonw.exe'))){
            & $item -I -c 'import sys,tkinter;sys.exit(int(sys.version_info < (3,13)))'
            if($LASTEXITCODE -eq 0){return $item}
        }
    }
    throw 'Install Python 3.13 or newer, then run setup again. Command: winget install -e --id Python.Python.3.13 --scope user'
}
function Install-Rclone {
    if(!(Test-Path -LiteralPath $rclone)){
        $zip=Join-Path $homeDir 'rclone.zip'
        Invoke-WebRequest -UseBasicParsing 'https://downloads.rclone.org/v1.76.1/rclone-v1.76.1-windows-amd64.zip' -OutFile $zip
        if((Get-FileHash $zip).Hash -ne 'DD427474E0CDB8BF1461C742340C893F153EC7BEDE92E5C1C80659248EC1DFA8'){throw 'rclone download checksum failed'}
        & tar.exe -xf $zip -C $homeDir --strip-components 1 'rclone-v1.76.1-windows-amd64/rclone.exe'
        if($LASTEXITCODE -ne 0){throw 'Could not extract rclone'}
    }
    if((Get-FileHash $rclone).Hash -ne 'A85E45EA173C71FBA29698C784A2AF6173A3BAAFC522E67B409C3DE6C4AD80C7'){throw 'Unexpected rclone version'}
}
function Connect-Drive {
    if((Test-Path $conf) -and (Select-String -LiteralPath $conf -Pattern '^token = .+')){
        & $rclone about vault: --config $conf --json --retries 1 | Out-Null
        if($LASTEXITCODE -eq 0){return}
        throw 'Existing Drive authorization failed. Check your connection. For expired authorization follow README.md.'
    }
    if(!$ClientJson){
        Write-Host 'For your own Google Desktop app, enter its downloaded client JSON path. On both PCs use the same app.'
        $ClientJson=(Read-Host 'JSON path, or Enter to use shared rclone login').Trim().Trim('"')
    }
    if($ClientJson){
        $client=(Get-Content -Raw -LiteralPath $ClientJson | ConvertFrom-Json).installed
        if($client.client_id -notmatch '^[a-z0-9-]+\.apps\.googleusercontent\.com$' -or $client.client_secret -notmatch '^[a-zA-Z0-9_-]+$'){throw 'Expected a Google Desktop OAuth client JSON'}
        $lines=@('[vault]','type = drive','scope = drive.file',('client_id = '+$client.client_id),('client_secret = '+$client.client_secret))
        Write-LocalText $conf (($lines -join [Environment]::NewLine)+[Environment]::NewLine)
        & $rclone config update vault config_auth_no_browser true --config $conf --no-output
    } else {
        & $rclone config create vault drive scope drive.file config_auth_no_browser true --config $conf --no-output
    }
    if($LASTEXITCODE -ne 0 -or !(Select-String -LiteralPath $conf '^token = .+')){throw 'Sign-in incomplete. Run setup again.'}
}
function Set-Hooks([string]$path,[switch]$CheckOnly) {
    $cfg=Join-Path $path 'instance.cfg'
    $old=[IO.File]::ReadAllText($cfg)
    $newline=if($old.Contains("`r`n")){"`r`n"}else{"`n"}
    $parts=@($python,$engine) | ForEach-Object {
        $part=$_.Replace('\','/')
        if($part -match '\s'){ '\"'+$part+'\"' }else{ $part }
    }
    $cmd=$parts[0]+' -I '+$parts[1]+' '
    $section=''
    $count=0
    $lines=New-Object 'System.Collections.Generic.List[string]'
    foreach($line in [regex]::Split($old,'\r?\n')){
        if($line -match '^\s*\[([^\]]+)\]'){
            $section=$Matches[1]
            $lines.Add($line)
            if($section -eq 'General'){
                $count++
                $lines.Add('OverrideCommands=true')
                $lines.Add('PreLaunchCommand='+$cmd+'pre')
                $lines.Add('PostExitCommand='+$cmd+'post')
                $lines.Add('WrapperCommand=')
            }
            continue
        }
        if($section -in 'General','UI' -and $line -match '^(OverrideCommands|PreLaunchCommand|PostExitCommand|WrapperCommand)=(.*)$'){
            $key=$Matches[1]
            $value=$Matches[2].Replace('\"','').Replace('"','').Trim()
            if($key -eq 'OverrideCommands'){continue}
            $plain=$cmd.Replace('\"','')
            if($value -and !(($key -eq 'PreLaunchCommand' -and $value -eq ($plain+'pre')) -or ($key -eq 'PostExitCommand' -and $value -eq ($plain+'post')))){
                throw "Unrelated $key detected. No edit made."
            }
            continue
        }
        $lines.Add($line)
    }
    if($count -ne 1){throw 'Expected one [General] section'}
    $new=$lines -join $newline
    if($CheckOnly -or $new -eq $old){return}
    $backup=Join-Path $homeDir 'instance.cfg.before'
    if(!(Test-Path $backup)){Copy-Item -LiteralPath $cfg -Destination $backup}
    $tmp=$cfg+'.'+[guid]::NewGuid().ToString('N')
    Write-LocalText $tmp $new
    [IO.File]::Replace($tmp,$cfg,($tmp+'.before'))
}
$python=Get-PythonPath
if($Mode -eq 'Check'){Write-Host $python; return}
New-Item -Path $homeDir -ItemType Directory -Force | Out-Null
Install-Rclone
if($Mode -eq 'Connect'){Connect-Drive;return}
Check-Closed
if($Mode -eq 'Recover'){Invoke-WorldSync recover;return}
if(!$Instance){
        $opts=@(Get-ChildItem "$env:APPDATA\PrismLauncher\instances" -Directory | Where-Object {Test-Path -LiteralPath (Join-Path $_.FullName 'mmc-pack.json')})
        for($i=0;$i -lt $opts.Count;$i++){Write-Host "[$i] $($opts[$i].Name)"}
        $num=Read-Host 'Choose the matching 26.4.1 Fabric instance number'
        if($num -notmatch '^\d+$' -or [int]$num -ge $opts.Count){throw 'Invalid instance'}
        $Instance=$opts[[int]$num].FullName
}
$Instance=(Resolve-Path -LiteralPath $Instance).Path
Set-Hooks $Instance -CheckOnly
$components=(Get-Content -Raw -LiteralPath "$Instance\mmc-pack.json" | ConvertFrom-Json).components
if(!($components | Where-Object {$_.uid -eq 'net.minecraft' -and $_.version -eq '26.4.1'}) -or !($components | Where-Object {$_.uid -eq 'net.fabricmc.fabric-loader'})){throw 'Use a Minecraft 26.4.1 Fabric instance with matching mods.'}
$game=Join-Path $Instance 'minecraft'
if(!(Test-Path -LiteralPath $game)){$game=Join-Path $Instance '.minecraft'}
if(!(Test-Path -LiteralPath $game)){throw 'Missing Minecraft directory'}
if(Get-ChildItem -LiteralPath "$game\mods" -Filter '*minegit*.jar' -ErrorAction SilentlyContinue){throw 'Disable MineGIT first'}
$saves=Join-Path $game 'saves'
if($Mode -eq 'Laptop'){
    if(!(Test-Path "$PSScriptRoot\world.json")){throw 'Extract the private Laptop-Handoff.zip on this PC first.'}
    $WorldName=(Get-Content -Encoding UTF8 -Raw -LiteralPath "$PSScriptRoot\world.json" | ConvertFrom-Json).name
} elseif(!$WorldName){
    $worlds=@(Get-ChildItem -Directory -LiteralPath $saves | Where-Object {Test-Path -LiteralPath (Join-Path $_.FullName 'level.dat')})
    if(!$worlds.Count){throw 'No Java worlds found in this instance.'}
    for($j=0;$j -lt $worlds.Count;$j++){Write-Host "[$j] $($worlds[$j].Name)"}
    $selection=Read-Host 'Select the source world folder number'
    if($selection -notmatch '^\d+$' -or [int]$selection -ge $worlds.Count){throw 'Invalid world selection'}
    $WorldName=$worlds[[int]$selection].Name
}
if($WorldName -isnot [string] -or !$WorldName -or $WorldName -match '[. ]$' -or $WorldName.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0 -or $WorldName -match '^(CON|AUX|PRN|NUL|COM[0-9]|LPT[0-9])(\.|$)'){throw 'Invalid world folder name'}
$world=Join-Path $saves $WorldName
if([IO.Path]::GetPathRoot($world) -ne [IO.Path]::GetPathRoot($homeDir)){throw 'Prism must be on the same volume as LocalAppData'}
if((Test-Path $device) -and (Get-Content -Encoding UTF8 -Raw $device | ConvertFrom-Json).world -ne $world){throw 'This PC is already bound to a different instance.'}
if($Mode -eq 'Laptop'){
    if(!(Test-Path "$PSScriptRoot\vault.json")){throw 'Use Laptop-Handoff.zip generated on the desktop.'}
    if((Test-Path -LiteralPath $world) -and !(Test-Path "$homeDir\baseline.json")){throw 'Existing world found. Choose an instance without that save.'}
    if((Test-Path $link) -and (Get-FileHash $link).Hash -ne (Get-FileHash "$PSScriptRoot\vault.json").Hash){throw 'Different vault already connected'}
    if(!(Test-Path $link)){Copy-Item "$PSScriptRoot\vault.json" $link}
    New-Item -ItemType Directory -Path "$game\saves" -Force | Out-Null
} elseif(!(Test-Path "$world\level.dat")){throw 'Missing desktop save'}
Write-LocalText $device (@{world=$world}|ConvertTo-Json -Compress)
Copy-Item -LiteralPath "$PSScriptRoot\sync.py" -Destination $engine -Force
Connect-Drive
Check-Closed
if($Mode -eq 'Desktop' -and !(Test-Path $link)){Invoke-WorldSync seed}
if(Test-Path "$homeDir\session.json"){throw 'An unfinished session exists. See README.md.'}
Invoke-WorldSync test
if($Mode -eq 'Desktop' -and !(Test-Path "$homeDir\verified.flag")){
    Invoke-WorldSync verify
    Write-LocalText "$homeDir\verified.flag" 'verified'
}
Check-Closed
Set-Hooks $Instance
if($Mode -eq 'Desktop'){
    $worldInfo=Join-Path $homeDir 'world.json'
    Write-LocalText $worldInfo (@{name=$WorldName}|ConvertTo-Json -Compress)
    $parts=@($link,$worldInfo,"$PSScriptRoot\sync.py","$PSScriptRoot\Setup.ps1","$PSScriptRoot\Install-Laptop.cmd","$PSScriptRoot\Recover.cmd","$PSScriptRoot\README.md")
    Compress-Archive -LiteralPath $parts -DestinationPath "$PSScriptRoot\Laptop-Handoff.zip" -Force
    Write-Host "Transfer Laptop-Handoff.zip to the other PC. No Google tokens included."
}
Write-Host 'Setup complete. Launch this instance normally. Wait for Drive verified before switching.'
