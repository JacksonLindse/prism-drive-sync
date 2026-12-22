# Regression test for misplaced [UI] hooks, quoting, and repeated installation.
$ErrorActionPreference='Stop'
. "$PSScriptRoot\..\Setup.ps1" -Mode Check
$homeDir=Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $homeDir | Out-Null
$python='C:\Test Space\python.exe'
$engine='C:\Test Space\sync.py'
$cfg=Join-Path $homeDir 'instance.cfg'
try {
    $fixture=@(
        '[General]', 'name=Demo', 'OverrideCommands=false', '[UI]', 'keep=yes',
        'PreLaunchCommand="C:/Test Space/python.exe" -I "C:/Test Space/sync.py" pre',
        'PostExitCommand=C:/Test Space/python.exe -I C:/Test Space/sync.py post'
    ) -join [Environment]::NewLine
    Write-LocalText $cfg $fixture
    Set-Hooks $homeDir -CheckOnly
    if([IO.File]::ReadAllText($cfg) -ne $fixture){throw 'Preflight edited the file'}
    Set-Hooks $homeDir
    $first=[IO.File]::ReadAllText($cfg)
    Set-Hooks $homeDir
    if([IO.File]::ReadAllText($cfg) -ne $first){throw 'Second install changed the file'}
    $general,$ui=$first -split '\[UI\]'
    $quoted='\"C:/Test Space/python.exe\" -I \"C:/Test Space/sync.py\" '
    if(!$general.Contains('PreLaunchCommand='+$quoted+'pre') -or
       !$general.Contains('PostExitCommand='+$quoted+'post') -or
       !$general.Contains('OverrideCommands=true') -or $ui.Trim() -ne 'keep=yes'){
        throw 'Incorrect section or quoting'
    }
    Write-LocalText $cfg $first.Replace('WrapperCommand=','WrapperCommand=custom')
    $rejected=$false
    try {Set-Hooks $homeDir} catch {if($_.Exception.Message -notlike 'Unrelated WrapperCommand*'){throw}; $rejected=$true}
    if(!$rejected){throw 'Existing wrapper command would be lost'}
    Write-Host 'Hook tests passed'
} finally {
    if([IO.Path]::GetDirectoryName($homeDir) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and [IO.Path]::GetFileName($homeDir) -match '^[0-9a-f]{32}$'){
        Remove-Item -LiteralPath $homeDir -Force -Recurse
    }
}
