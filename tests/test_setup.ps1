$ErrorActionPreference = 'Stop'
$modulePath = Join-Path $PSScriptRoot '..\Setup.Core.psm1'
if (!(Test-Path -LiteralPath $modulePath)) {
    throw 'RED: Setup.Core.psm1 is missing; discovery behavior is not implemented.'
}
Import-Module -Name $modulePath -Force

function Assert-True([bool]$condition, [string]$message) {
    if (!$condition) { throw $message }
}

function Assert-Equal($actual, $expected, [string]$message) {
    if ($actual -cne $expected) { throw "$message (expected '$expected', got '$actual')" }
}

function Assert-Throws([scriptblock]$action, [string]$message) {
    $threw = $false
    try { & $action } catch { $threw = $true }
    if (!$threw) { throw $message }
}

$root = Join-Path ([IO.Path]::GetTempPath()) ("Prism Drive Tests " + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $root | Out-Null
try {
    # Exercise native argument passing in Windows PowerShell, including python -c.
    $native = Get-Command python.exe -ErrorAction SilentlyContinue | Where-Object Source -NotLike '*\WindowsApps\*' | Select-Object -First 1
    if ($native -and (Test-Path -LiteralPath (Join-Path (Split-Path -Parent $native.Source) 'pythonw.exe'))) {
        & $native.Source -B -I -c 'import tkinter,sys; sys.exit(int(sys.version_info < (3,12)))'
        if ($LASTEXITCODE -eq 0) {
            $real = Get-CompatiblePython -Candidates @($native.Source)
            Assert-Equal $real.Python $native.Source 'The native Python capability probe failed'
            Write-Host "Verified native Python $($real.Version)"
        }
    }

    # Inject additional runtimes to test configurations absent on this host.
    $probe = {
        param($path)
        if ($path -eq 'C:\No Tk\python.exe') {
            return [pscustomobject]@{
                Version = '3.14.0'; Tkinter = $false; PythonW = 'C:\No Tk\pythonw.exe'; Architecture = 'x64'
            }
        }
        if ($path -eq 'C:\Usable Python\python.exe') {
            return [pscustomobject]@{
                Version = '3.14.0'; Tkinter = $true; PythonW = 'C:\Usable Python\pythonw.exe'; Architecture = 'arm64'
            }
        }
        return $null
    }
    $python = Get-CompatiblePython -Candidates @(
        'C:\No Tk\python.exe', 'C:\Usable Python\python.exe'
    ) -Probe $probe
    Assert-Equal $python.Python 'C:\Usable Python\python.exe' 'Python probe should skip a runtime without Tkinter'
    Assert-Equal $python.PythonW 'C:\Usable Python\pythonw.exe' 'Python probe should return pythonw.exe'
    Assert-Equal $python.Architecture 'arm64' 'Python probe should report its architecture'
    Assert-Throws {
        Get-CompatiblePython -Candidates @('C:\No Tk\python.exe') -Probe $probe
    } 'Python probe should reject a runtime without Tkinter'

    # Roots can be a standard Prism data root, an instance directory, or a
    # selected portable/custom data root.
    $standardRoot = Join-Path $root 'Prism Config'
    $instanceRoot = Join-Path $standardRoot 'instances'
    $unicodeName = ([char]0x4e16) + ([char]0x754c) + ' & Survival'
    $unicodeInstance = Join-Path $instanceRoot $unicodeName
    $customInstance = Join-Path $root 'Portable Prism\instances\A Modpack'
    foreach ($instance in @($unicodeInstance, $customInstance)) {
        New-Item -ItemType Directory -Path $instance -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $instance 'instance.cfg') -Value '[General]' -Encoding UTF8
        Set-Content -LiteralPath (Join-Path $instance 'mmc-pack.json') -Value '{"components":[{"uid":"net.minecraft","version":"1.20.1"},{"uid":"loader.any","version":"9"}]}' -Encoding UTF8
        New-Item -ItemType Directory -Path (Join-Path $instance 'minecraft\saves') -Force | Out-Null
    }
    $discovered = @(Get-PrismInstances -Roots @($standardRoot, (Split-Path -Parent (Split-Path -Parent $customInstance))))
    Assert-Equal $discovered.Count 2 'Prism discovery should find both standard and custom instances'
    $foundUnicode = @($discovered | Where-Object { $_.Name -eq $unicodeName })[0]
    Assert-True ($null -ne $foundUnicode) 'Prism discovery should preserve Unicode instance names'
    Assert-Equal $foundUnicode.GameDirectory (Join-Path $unicodeInstance 'minecraft') 'Prism discovery should find the game directory'
    Assert-Equal $foundUnicode.SavesDirectory (Join-Path $unicodeInstance 'minecraft\saves') 'Prism discovery should find saves'
    Assert-Equal @(Get-PrismInstances -Roots @((Join-Path $root 'empty'))).Count 0 'Empty Prism roots should return no instances'

    $saves = Join-Path $unicodeInstance 'minecraft\saves'
    $worldName = 'A World [' + [char]0x2728 + ']'
    $validWorld = Join-Path $saves $worldName
    New-Item -ItemType Directory -Path $validWorld -Force | Out-Null
    [IO.File]::WriteAllBytes((Join-Path $validWorld 'level.dat'), [byte[]]@(1, 2, 3))
    New-Item -ItemType Directory -Path (Join-Path $saves 'Not a World') | Out-Null
    $worlds = @(Get-WorldCandidates -SavesDirectory $saves)
    Assert-Equal $worlds.Count 1 'World discovery should only include folders with level.dat'
    Assert-Equal $worlds[0].Name $worldName 'World discovery should preserve Unicode and special characters'

    Assert-Equal (Get-OperatingSystemArchitecture -NativeArchitecture 'ARM64' -ProcessArchitecture 'AMD64') 'arm64' 'Architecture detection should prefer ARM64 OS architecture over x64 process emulation'
    Assert-Equal (Get-OperatingSystemArchitecture -NativeArchitecture '' -ProcessArchitecture 'AMD64') 'x64' 'Architecture detection should support x64'
    $x64 = Get-RcloneAsset -Architecture x64 -Version '1.76.1'
    $arm64 = Get-RcloneAsset -Architecture arm64 -Version '1.76.1'
    Assert-Equal $x64.ArchiveName 'rclone-v1.76.1-windows-amd64.zip' 'x64 should use the amd64 rclone asset'
    Assert-Equal $x64.ArchiveSha256 'DD427474E0CDB8BF1461C742340C893F153EC7BEDE92E5C1C80659248EC1DFA8' 'x64 archive hash should match upstream'
    Assert-Equal $arm64.ArchiveName 'rclone-v1.76.1-windows-arm64.zip' 'ARM64 should use the arm64 rclone asset'
    Assert-Equal $arm64.ArchiveSha256 '66B5F01604AA913284689A6B0C1111523C4D8317D47650232CF995A9FE50F805' 'ARM64 archive hash should match upstream'
    Assert-Equal $arm64.ExecutableSha256 '1DE2DD43C0345BCB279917AF88FF54BC3A00FE178433D0F490F0348F8CB89028' 'ARM64 executable hash should match the verified upstream archive'
    Assert-Throws { Get-RcloneAsset -Architecture x86 -Version '1.76.1' } 'Unsupported rclone architectures should be rejected'
    $selectedInstance = Select-PrismInstance -Instances $discovered -Selection '0'
    Assert-True ($null -ne $selectedInstance.Path) 'A valid instance number should select an instance'
    Assert-Throws { Select-PrismInstance -Instances $discovered -Selection '99' } 'Invalid instance selections should be rejected'
    $selectedWorld = Select-PrismWorld -Worlds $worlds -Selection '0'
    Assert-Equal $selectedWorld.Name $worldName 'A valid world number should select a discovered world'
    Assert-Throws { Select-PrismWorld -Worlds $worlds -Selection '99' } 'Invalid world selections should be rejected'
    Assert-RcloneOAuthPortAvailable -Port 53682 -Probe { return $true }
    $portError = $null
    try { Assert-RcloneOAuthPortAvailable -Port 53682 -Probe { return $false } } catch { $portError = $_.Exception.Message }
    Assert-True ($portError -match '53682' -and $portError -match 'cannot choose another port') 'Unavailable OAuth ports should explain the rclone limitation and safe fallback'
    Assert-WorldDestination -WorldPath $validWorld -Mode Desktop
    Assert-Throws { Assert-WorldDestination -WorldPath $validWorld -Mode Laptop } 'Laptop setup should refuse an existing destination without a verified baseline'
    Assert-WorldDestination -WorldPath $validWorld -Mode Laptop -HasBaseline
    $uninstallPlan = Get-PrismUninstallPlan -StateDirectory (Join-Path $root 'private state')
    Assert-True (!$uninstallPlan.RemovePrivateState) 'Default uninstall should retain private state'
    Assert-Equal $uninstallPlan.ProgramFiles.Count 2 'Default uninstall should remove only the two installed program files'
    $purgePlan = Get-PrismUninstallPlan -StateDirectory (Join-Path $root 'private state') -PurgePrivateState
    Assert-True $purgePlan.RemovePrivateState 'Explicit full cleanup should remove private state'

    $handoffDirectory = Join-Path $root 'legacy handoff'
    New-Item -ItemType Directory -Path $handoffDirectory | Out-Null
    [IO.File]::WriteAllText((Join-Path $handoffDirectory 'world.json'), (@{name=$worldName} | ConvertTo-Json -Compress))
    [IO.File]::WriteAllText((Join-Path $handoffDirectory 'vault.json'), (@{folder='fixture-folder-id';head='fixture-head-id'} | ConvertTo-Json -Compress))
    $archive=Join-Path $root 'Laptop-Handoff.zip'
    $extracted=Join-Path $root 'Second PC'
    New-PrismHandoff -SourceDirectory (Split-Path -Parent $PSScriptRoot) -StateDirectory $handoffDirectory -Destination $archive
    Expand-Archive -LiteralPath $archive -DestinationPath $extracted
    foreach($part in 'Setup.Core.psm1','Setup.ps1','drive_auth.py','Install-Laptop.cmd','sync.py','world.json','vault.json'){
        Assert-True (Test-Path -LiteralPath (Join-Path $extracted $part)) "Handoff missing $part"
    }
    Assert-True (!(Test-Path -LiteralPath (Join-Path $extracted 'drive.conf'))) 'Never package credentials'
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $extracted 'Setup.ps1') -Mode Check
    Assert-Equal $LASTEXITCODE 0 'Extracted laptop setup must load its module and detect Python'
    $handoff = Read-PrismHandoff -Directory $handoffDirectory
    Assert-Equal $handoff.WorldName $worldName 'Legacy handoffs should preserve the linked world name'
    Assert-Equal $handoff.Link.folder 'fixture-folder-id' 'Legacy handoffs should preserve the vault identifier'

    $special = ([char]0x4e16) + ([char]0x754c) + ' & (Save)'
    $hookPython = "C:\Player Path\$special\python.exe"
    $hookEngine = "C:\Player Path\$special\sync.py"
    $expectedHook = '\"C:/Player Path/' + $special + '/python.exe\" -I \"C:/Player Path/' + $special + '/sync.py\" pre'
    Assert-Equal (Format-PrismCommand -Python $hookPython -Engine $hookEngine -Operation pre) $expectedHook 'Prism command should quote and escape paths with spaces, Unicode, and shell characters'

    $hookInstance = Join-Path $root 'Hooks'
    New-Item -ItemType Directory -Path $hookInstance | Out-Null
    $hookConfig = Join-Path $hookInstance 'instance.cfg'
    $hookNewline = "`r`n"
    $postHook = Format-PrismCommand -Python $hookPython -Engine $hookEngine -Operation post
    $fixture = '[General]' + $hookNewline +
        'name=Preserve this name' + $hookNewline +
        'OverrideCommands=false' + $hookNewline +
        'PreLaunchCommand=' + $expectedHook + $hookNewline +
        'PostExitCommand=' + $postHook + $hookNewline +
        'WrapperCommand=' + $hookNewline +
        '[UI]' + $hookNewline + 'keep=yes' + $hookNewline +
        'PreLaunchCommand=' + $expectedHook + $hookNewline +
        'PostExitCommand=' + $postHook + $hookNewline
    [IO.File]::WriteAllText($hookConfig, $fixture, (New-Object System.Text.UTF8Encoding($false)))
    $checkOnlyResult = Set-PrismHooks -InstancePath $hookInstance -Python $hookPython -Engine $hookEngine -CheckOnly
    Assert-True (!$checkOnlyResult) 'Check-only should report that it did not write'
    Assert-Equal ([IO.File]::ReadAllText($hookConfig)) $fixture 'Hook preflight must not write the config'
    $installResult = Set-PrismHooks -InstancePath $hookInstance -Python $hookPython -Engine $hookEngine
    Assert-True $installResult 'First install should report that it changed the config'
    $installedHooks = [IO.File]::ReadAllText($hookConfig)
    Assert-True ($installedHooks.Contains('OverrideCommands=true')) 'Hooks should enable per-instance commands'
    Assert-True ($installedHooks.Contains('keep=yes')) 'Hooks should preserve unrelated UI settings'
    Assert-True ($installedHooks.Contains('name=Preserve this name')) 'Hooks should preserve unrelated General settings'
    $generalPart = ($installedHooks -split '\[UI\]')[0]
    Assert-True ($generalPart.Contains('PreLaunchCommand=' + $expectedHook)) 'Pre-launch hook should be in General'
    Assert-True ($generalPart.Contains('PostExitCommand=' + $postHook)) 'Post-exit hook should be in General'
    Assert-True (!($installedHooks.Replace($hookNewline, '')).Contains("`n")) 'Hook editing should preserve CRLF line endings'
    $uiPart = ($installedHooks -split '\[UI\]')[1]
    Assert-True (!$uiPart.Contains('PreLaunchCommand=')) 'Managed pre-launch hooks should be removed from UI'
    Assert-True (!$uiPart.Contains('PostExitCommand=')) 'Managed post-exit hooks should be removed from UI'
    $repeatResult = Set-PrismHooks -InstancePath $hookInstance -Python $hookPython -Engine $hookEngine
    Assert-True (!$repeatResult) 'Repeated install should report no change'
    Assert-Equal ([IO.File]::ReadAllText($hookConfig)) $installedHooks 'Repeated hook installation should be byte-stable'
    $removeResult = Remove-PrismHooks -InstancePath $hookInstance -ExpectedPython $hookPython -ExpectedEngine $hookEngine
    Assert-True $removeResult 'Uninstall should report removed managed hooks'
    $uninstalled = [IO.File]::ReadAllText($hookConfig)
    Assert-True (!$uninstalled.Contains('PreLaunchCommand=')) 'Uninstall should remove the managed pre-launch hook'
    Assert-True (!$uninstalled.Contains('PostExitCommand=')) 'Uninstall should remove the managed post-exit hook'
    Assert-True ($uninstalled.Contains('OverrideCommands=false')) 'Uninstall should restore the previous OverrideCommands setting'
    Assert-True ($uninstalled.Contains('name=Preserve this name')) 'Uninstall should preserve unrelated settings'

    $wrapperInstance = Join-Path $root 'Wrapper'
    New-Item -ItemType Directory -Path $wrapperInstance | Out-Null
    [IO.File]::WriteAllText((Join-Path $wrapperInstance 'instance.cfg'), '[General]' + $hookNewline +
        'WrapperCommand=custom-wrapper' + $hookNewline + '[UI]' + $hookNewline +
        'PreLaunchCommand=unrelated-ui-command' + $hookNewline, (New-Object System.Text.UTF8Encoding($false)))
    Set-PrismHooks -InstancePath $wrapperInstance -Python $hookPython -Engine $hookEngine | Out-Null
    $wrapperConfig = [IO.File]::ReadAllText((Join-Path $wrapperInstance 'instance.cfg'))
    Assert-True ($wrapperConfig.Contains('WrapperCommand=custom-wrapper')) 'Installing hooks should preserve an unrelated wrapper'
    Assert-True ($wrapperConfig.Contains('PreLaunchCommand=unrelated-ui-command')) 'Installing hooks should preserve unrelated UI commands'
    $legacyUiInstance = Join-Path $root 'Legacy UI hooks'
    New-Item -ItemType Directory -Path $legacyUiInstance | Out-Null
    [IO.File]::WriteAllText((Join-Path $legacyUiInstance 'instance.cfg'), '[General]' + $hookNewline +
        'name=Keep' + $hookNewline + '[UI]' + $hookNewline +
        'PreLaunchCommand=' + $expectedHook + $hookNewline +
        'PostExitCommand=' + $postHook + $hookNewline + 'keep=yes' + $hookNewline,
        (New-Object System.Text.UTF8Encoding($false)))
    Remove-PrismHooks -InstancePath $legacyUiInstance -ExpectedPython $hookPython -ExpectedEngine $hookEngine | Out-Null
    $legacyUiConfig = [IO.File]::ReadAllText((Join-Path $legacyUiInstance 'instance.cfg'))
    Assert-True (!$legacyUiConfig.Contains('PreLaunchCommand=')) 'Uninstall should remove legacy managed hooks from UI'
    Assert-True (!$legacyUiConfig.Contains('PostExitCommand=')) 'Uninstall should remove legacy managed hooks from UI'
    Assert-True ($legacyUiConfig.Contains('keep=yes')) 'Uninstall should preserve unrelated UI settings'

    $conflict = Join-Path $hookInstance 'conflict.cfg'
    $conflictFixture = '[General]' + $hookNewline + 'PreLaunchCommand=custom-command' + $hookNewline
    [IO.File]::WriteAllText($conflict, $conflictFixture, (New-Object System.Text.UTF8Encoding($false)))
    Copy-Item -LiteralPath $conflict -Destination (Join-Path $hookInstance 'instance.cfg')
    Assert-Throws {
        Set-PrismHooks -InstancePath $hookInstance -Python $hookPython -Engine $hookEngine
    } 'Unrelated hook commands should be rejected'
    Assert-Equal ([IO.File]::ReadAllText((Join-Path $hookInstance 'instance.cfg'))) $conflictFixture 'A conflict should leave the config untouched'

    $duplicateFixture = '[General]' + $hookNewline + 'PreLaunchCommand=' + $hookNewline +
        'PreLaunchCommand=' + $hookNewline
    [IO.File]::WriteAllText((Join-Path $hookInstance 'instance.cfg'), $duplicateFixture, (New-Object System.Text.UTF8Encoding($false)))
    Assert-Throws {
        Set-PrismHooks -InstancePath $hookInstance -Python $hookPython -Engine $hookEngine
    } 'Duplicate hook keys should be rejected'

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $payloadRoot = Join-Path $root 'rclone payload'
    $payloadFolder = Join-Path $payloadRoot 'rclone-vfixture-windows-amd64'
    New-Item -ItemType Directory -Path $payloadFolder -Force | Out-Null
    $firstExe = Join-Path $payloadFolder 'rclone.exe'
    [IO.File]::WriteAllBytes($firstExe, [byte[]]@(10, 20, 30, 40))
    $fixtureZip = Join-Path $root 'fixture.zip'
    [IO.Compression.ZipFile]::CreateFromDirectory($payloadRoot, $fixtureZip)
    $firstAsset = [pscustomobject]@{
        Version = 'fixture'; Architecture = 'x64'; ArchiveName = 'rclone-vfixture-windows-amd64.zip'
        Url = 'fixture://first'; ArchiveSha256 = (Get-FileHash -Algorithm SHA256 -LiteralPath $fixtureZip).Hash
        ExecutableSha256 = (Get-FileHash -Algorithm SHA256 -LiteralPath $firstExe).Hash
    }
    $installer = Join-Path $root 'rclone install'
    $downloadFixture = { param($url, $destination) Copy-Item -LiteralPath $fixtureZip -Destination $destination }.GetNewClosure()
    $installed = Install-RcloneBinary -InstallDirectory $installer -Asset $firstAsset -Downloader $downloadFixture
    Assert-True $installed 'A verified rclone fixture should install'
    $installedExe = Join-Path $installer 'rclone.exe'
    $firstInstalledHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $installedExe).Hash
    $badAsset = [pscustomobject]@{
        Version = 'fixture-2'; Architecture = 'x64'; ArchiveName = 'rclone-vfixture-windows-amd64.zip'
        Url = 'fixture://bad'; ArchiveSha256 = ('E' * 64); ExecutableSha256 = ('F' * 64)
    }
    $badDownload = { param($url, $destination) [IO.File]::WriteAllText($destination, 'corrupt archive') }
    Assert-Throws { Install-RcloneBinary -InstallDirectory $installer -Asset $badAsset -Downloader $badDownload } 'A corrupt rclone update should be rejected'
    Assert-Equal (Get-FileHash -Algorithm SHA256 -LiteralPath $installedExe).Hash $firstInstalledHash 'A failed rclone update must retain the previous executable'

    $engineSource = Join-Path $root 'new sync.py'
    $engineTarget = Join-Path $root 'state\sync.py'
    New-Item -ItemType Directory -Path (Split-Path -Parent $engineTarget) -Force | Out-Null
    [IO.File]::WriteAllText($engineSource, 'new verified engine')
    Assert-True (Update-InstalledEngine -SourcePath $engineSource -TargetPath $engineTarget) 'An engine should install atomically'
    $engineHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $engineTarget).Hash
    Assert-Throws { Update-InstalledEngine -SourcePath (Join-Path $root 'missing.py') -TargetPath $engineTarget } 'A missing update source should be rejected'
    Assert-Equal (Get-FileHash -Algorithm SHA256 -LiteralPath $engineTarget).Hash $engineHash 'A failed engine update must retain the previous engine'
    $newerEngine = Join-Path $root 'newer sync.py'
    [IO.File]::WriteAllText($newerEngine, 'newer verified engine')
    Assert-True (Update-InstalledEngine -SourcePath $newerEngine -TargetPath $engineTarget) 'A verified engine update should replace the installed version'
    Assert-Equal ([IO.File]::ReadAllText($engineTarget)) 'newer verified engine' 'Engine update should install the verified content'
    Assert-True (@(Get-ChildItem -LiteralPath (Split-Path -Parent $engineTarget) -Filter 'sync.py.previous-*').Count -eq 1) 'Engine update should retain a recoverable previous version'

    $setupScriptPath = Join-Path $PSScriptRoot '..\Setup.ps1'
    $uninstallState = Join-Path $root 'uninstall state'
    $uninstallInstance = Join-Path $root 'uninstall instance'
    $uninstallWorld = Join-Path $uninstallInstance 'minecraft\saves\World'
    New-Item -ItemType Directory -Path $uninstallWorld -Force | Out-Null
    [IO.File]::WriteAllBytes((Join-Path $uninstallWorld 'level.dat'), [byte[]]@(1))
    $uninstallEngine = Join-Path $uninstallState 'sync.py'
    $uninstallPython = 'C:\Python Test\python.exe'
    New-Item -ItemType Directory -Path $uninstallState -Force | Out-Null
    [IO.File]::WriteAllText($uninstallEngine, 'test engine')
    [IO.File]::WriteAllText((Join-Path $uninstallState 'rclone.exe'), 'test executable')
    [IO.File]::WriteAllText((Join-Path $uninstallState 'drive.conf'), '[vault]' + $hookNewline + 'token = fake-test-value')
    [IO.File]::WriteAllText((Join-Path $uninstallState 'device.json'), (@{world=$uninstallWorld} | ConvertTo-Json -Compress))
    [IO.File]::WriteAllText((Join-Path $uninstallState 'instance.cfg.before'), '[General]' + $hookNewline + 'OverrideCommands=false' + $hookNewline)
    [IO.File]::WriteAllText((Join-Path $uninstallInstance 'instance.cfg'), '[General]' + $hookNewline +
        'OverrideCommands=true' + $hookNewline +
        'PreLaunchCommand=' + (Format-PrismCommand -Python $uninstallPython -Engine $uninstallEngine -Operation pre) + $hookNewline +
        'PostExitCommand=' + (Format-PrismCommand -Python $uninstallPython -Engine $uninstallEngine -Operation post) + $hookNewline)
    $uninstallAnswers = New-Object 'System.Collections.Generic.Queue[string]'
    $uninstallAnswers.Enqueue('YES')
    & {
        param($answers, $scriptPath, $statePath)
        function Read-Host { param([string]$Prompt) return $answers.Dequeue() }
        . $scriptPath -Mode Uninstall -StateDirectory $statePath
    } $uninstallAnswers $setupScriptPath $uninstallState
    Assert-True (!(Test-Path -LiteralPath $uninstallEngine)) 'Default uninstall should remove the installed engine'
    Assert-True (!(Test-Path -LiteralPath (Join-Path $uninstallState 'rclone.exe'))) 'Default uninstall should remove the installed rclone binary'
    Assert-True (Test-Path -LiteralPath (Join-Path $uninstallState 'drive.conf')) 'Default uninstall should retain credentials'
    Assert-True (Test-Path -LiteralPath (Join-Path $uninstallWorld 'level.dat')) 'Uninstall should never remove world data'
    $uninstalledInstanceCfg = [IO.File]::ReadAllText((Join-Path $uninstallInstance 'instance.cfg'))
    Assert-True (!$uninstalledInstanceCfg.Contains('PreLaunchCommand=')) 'Uninstall should remove the managed Prism pre-launch hook'
    Assert-True ($uninstalledInstanceCfg.Contains('OverrideCommands=false')) 'Uninstall should restore the previous Prism command setting'

    $purgeState = Join-Path $root 'purge state'
    New-Item -ItemType Directory -Path $purgeState | Out-Null
    [IO.File]::WriteAllText((Join-Path $purgeState 'device.json'), (@{world=$uninstallWorld} | ConvertTo-Json -Compress))
    [IO.File]::WriteAllText((Join-Path $purgeState 'sync.py'), 'test engine')
    $unrelated=Join-Path $purgeState 'unrelated.txt'
    [IO.File]::WriteAllText($unrelated,'keep me')
    $purgeAnswers = New-Object 'System.Collections.Generic.Queue[string]'
    $purgeAnswers.Enqueue('YES')
    $purgeAnswers.Enqueue('DELETE')
    & {
        param($answers, $scriptPath, $statePath)
        function Read-Host { param([string]$Prompt) return $answers.Dequeue() }
        . $scriptPath -Mode Uninstall -StateDirectory $statePath -PurgePrivateState
    } $purgeAnswers $setupScriptPath $purgeState
    Assert-True (Test-Path -LiteralPath $unrelated) 'Purge must preserve unrelated files'
    Assert-True (!(Test-Path -LiteralPath (Join-Path $purgeState 'device.json'))) 'Purge should remove known private state'
    Assert-True (Test-Path -LiteralPath (Join-Path $uninstallWorld 'level.dat')) 'Full uninstall should still preserve world data'
    Write-Host 'Setup discovery tests passed'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force
}
