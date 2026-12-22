Set-StrictMode -Version 2

function Get-OperatingSystemArchitecture {
    [CmdletBinding()]
    param(
        [string]$NativeArchitecture = $env:PROCESSOR_ARCHITEW6432,
        [string]$ProcessArchitecture = $env:PROCESSOR_ARCHITECTURE
    )

    $architecture = $NativeArchitecture
    if (!$architecture) {
        try {
            $runtimeType = [type]::GetType('System.Runtime.InteropServices.RuntimeInformation')
            if ($runtimeType) {
                $architecture = [string]$runtimeType::OSArchitecture
            }
        } catch {
            $architecture = $null
        }
    }
    if (!$architecture) { $architecture = $ProcessArchitecture }

    switch -Regex ($architecture.ToLowerInvariant()) {
        '^(arm64|aarch64)$' { return 'arm64' }
        '^(amd64|x64|x86_64)$' { return 'x64' }
        default { throw "Unsupported Windows architecture '$architecture'. Supported architectures are x64 and ARM64." }
    }
}

function Get-PythonCandidates {
    $result = New-Object 'System.Collections.Generic.List[string]'
    $py = Get-Command py.exe -ErrorAction SilentlyContinue
    if ($py) {
        try {
            $path = & $py.Source -3 -I -c 'import sys; print(sys.executable)' 2>$null
            if ($LASTEXITCODE -eq 0 -and $path) { $result.Add(([string]$path).Trim()) }
        } catch {}
    }

    foreach ($commandName in @('python.exe')) {
        $command = Get-Command $commandName -ErrorAction SilentlyContinue |
            Where-Object { $_.Source -notlike '*\WindowsApps\*' } |
            Select-Object -First 1
        if ($command) { $result.Add($command.Source) }
    }

    $roots = @(
        (Join-Path $env:LOCALAPPDATA 'Programs\Python'),
        $env:ProgramFiles,
        ${env:ProgramFiles(x86)}
    ) | Where-Object { $_ -and (Test-Path -LiteralPath $_) }
    foreach ($root in $roots) {
        Get-ChildItem -LiteralPath $root -Directory -Filter 'Python*' -ErrorAction SilentlyContinue |
            ForEach-Object {
                $candidate = Join-Path $_.FullName 'python.exe'
                if (Test-Path -LiteralPath $candidate) { $result.Add($candidate) }
            }
    }

    return @($result | Select-Object -Unique)
}

function Test-PythonRuntime {
    param([string]$PythonPath)

    if (!(Test-Path -LiteralPath $PythonPath -PathType Leaf)) { return $null }
    $pythonw = Join-Path (Split-Path -Parent $PythonPath) 'pythonw.exe'
    if (!(Test-Path -LiteralPath $pythonw -PathType Leaf)) { $pythonw = $PythonPath }
    # Windows PowerShell 5.1 strips embedded double quotes from native arguments.
    $script = "import json,platform,sys,tkinter; print(json.dumps(dict(version=platform.python_version(), architecture=platform.machine())))"
    try {
        $output = & $PythonPath -I -c $script 2>$null
        if ($LASTEXITCODE -ne 0) { return $null }
        $runtime = ($output -join "`n") | ConvertFrom-Json
        return [pscustomobject]@{
            Version = [string]$runtime.version
            Tkinter = $true
            PythonW = $pythonw
            Architecture = [string]$runtime.architecture
        }
    } catch {
        return $null
    }
}

function Get-CompatiblePython {
    [CmdletBinding()]
    param(
        [string[]]$Candidates,
        [scriptblock]$Probe,
        [version]$MinimumVersion = [version]'3.12'
    )

    if (!$Candidates) { $Candidates = @(Get-PythonCandidates) }
    if (!$Probe) { $Probe = { param($candidate) Test-PythonRuntime -PythonPath $candidate } }
    foreach ($candidate in $Candidates) {
        try { $runtime = & $Probe $candidate } catch { continue }
        if (!$runtime -or !$runtime.Tkinter -or !$runtime.PythonW) { continue }
        try { $version = [version]$runtime.Version } catch { continue }
        if ($version -lt $MinimumVersion) { continue }

        $architecture = ([string]$runtime.Architecture).ToLowerInvariant()
        if ($architecture -match '^(amd64|x64|x86_64)$') { $architecture = 'x64' }
        elseif ($architecture -match '^(arm64|aarch64)$') { $architecture = 'arm64' }
        else { continue }

        return [pscustomobject]@{
            Python = [string]$candidate
            PythonW = [string]$runtime.PythonW
            Version = $version
            Architecture = $architecture
        }
    }
    throw "A compatible Python $MinimumVersion or newer installation with Tkinter was not found. Install Python from python.org with Tcl/Tk support, then rerun setup."
}

function Get-PrismInstances {
    [CmdletBinding()]
    param([string[]]$Roots)

    $paths = New-Object 'System.Collections.Generic.List[string]'
    foreach ($root in $Roots) {
        if (!(Test-Path -LiteralPath $root -PathType Container)) { continue }
        if ((Test-Path -LiteralPath (Join-Path $root 'instance.cfg')) -and
            (Test-Path -LiteralPath (Join-Path $root 'mmc-pack.json'))) {
            $paths.Add((Get-Item -LiteralPath $root).FullName)
            continue
        }

        $instancesRoot = Join-Path $root 'instances'
        if (Test-Path -LiteralPath $instancesRoot -PathType Container) {
            $searchRoot = $instancesRoot
        } else {
            $searchRoot = $root
        }
        Get-ChildItem -LiteralPath $searchRoot -Directory -ErrorAction SilentlyContinue |
            Where-Object {
                (Test-Path -LiteralPath (Join-Path $_.FullName 'instance.cfg')) -and
                (Test-Path -LiteralPath (Join-Path $_.FullName 'mmc-pack.json'))
            } |
            ForEach-Object { $paths.Add($_.FullName) }
    }

    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $instances = foreach ($path in $paths) {
        if (!$seen.Add($path)) { continue }
        $game = Join-Path $path 'minecraft'
        $dotGame = Join-Path $path '.minecraft'
        if (Test-Path -LiteralPath $dotGame -PathType Container) { $game = $dotGame }
        elseif (!(Test-Path -LiteralPath $game -PathType Container)) {
            # Prism may create the game folder only when the instance is first launched.
            $game = Join-Path $path 'minecraft'
        }
        [pscustomobject]@{
            Name = (Split-Path -Leaf $path)
            Path = $path
            GameDirectory = $game
            SavesDirectory = Join-Path $game 'saves'
        }
    }
    return @($instances | Sort-Object Name, Path)
}

function Get-WorldCandidates {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SavesDirectory)

    if (!(Test-Path -LiteralPath $SavesDirectory -PathType Container)) { return @() }
    return @(Get-ChildItem -LiteralPath $SavesDirectory -Directory -ErrorAction SilentlyContinue |
        Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'level.dat') } |
        Sort-Object Name)
}

function Select-PrismInstance {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object[]]$Instances, [Parameter(Mandatory)][string]$Selection)

    if ($Selection -notmatch '^\d+$' -or [int]$Selection -ge $Instances.Count) {
        throw 'Invalid instance selection.'
    }
    return $Instances[[int]$Selection]
}

function Select-PrismWorld {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object[]]$Worlds, [Parameter(Mandatory)][string]$Selection)

    if ($Selection -notmatch '^\d+$' -or [int]$Selection -ge $Worlds.Count) {
        throw 'Invalid world selection.'
    }
    return $Worlds[[int]$Selection]
}

function Assert-WorldDestination {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$WorldPath,
        [Parameter(Mandatory)][ValidateSet('Desktop', 'Laptop')][string]$Mode,
        [switch]$HasBaseline
    )

    if ($Mode -eq 'Desktop') {
        if (!(Test-Path -LiteralPath (Join-Path $WorldPath 'level.dat') -PathType Leaf)) {
            throw 'The selected source folder is not a Java world (level.dat is missing).'
        }
        return
    }
    if ((Test-Path -LiteralPath $WorldPath) -and !$HasBaseline) {
        throw 'A save already exists at the selected destination. Choose an empty instance/folder to avoid overwriting progress.'
    }
}

function Read-PrismHandoff {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Directory)

    $worldPath = Join-Path $Directory 'world.json'
    $linkPath = Join-Path $Directory 'vault.json'
    if (!(Test-Path -LiteralPath $worldPath -PathType Leaf) -or
        !(Test-Path -LiteralPath $linkPath -PathType Leaf)) {
        throw 'The private second-device handoff is incomplete. Keep both world.json and vault.json together.'
    }
    try {
        $world = Get-Content -Encoding UTF8 -Raw -LiteralPath $worldPath | ConvertFrom-Json
        $link = Get-Content -Encoding UTF8 -Raw -LiteralPath $linkPath | ConvertFrom-Json
    } catch {
        throw 'The private handoff files are not valid JSON.'
    }
    if (!$world.name -or $world.name -match '[. ]$' -or
        $world.name.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0 -or
        $world.name -match '^(CON|AUX|PRN|NUL|COM[0-9]|LPT[0-9])(\.|$)' -or
        !$link.folder -or !$link.head -or
        $link.folder -notmatch '^[A-Za-z0-9_-]+$' -or $link.head -notmatch '^[A-Za-z0-9_-]+$') {
        throw 'The private handoff contains invalid world or vault information.'
    }
    return [pscustomobject]@{ WorldName = [string]$world.name; Link = $link }
}

function New-PrismHandoff {
    param([string]$SourceDirectory, [string]$StateDirectory, [string]$Destination)
    $parts = @(
        (Join-Path $StateDirectory 'vault.json')
        (Join-Path $StateDirectory 'world.json')
        foreach ($name in 'sync.py','drive_auth.py','Setup.ps1','Setup.Core.psm1','Install-Laptop.cmd','Update.cmd','Uninstall.cmd','Recover.cmd','README.md','docs\INSTALLATION.md') {
            Join-Path $SourceDirectory $name
        }
    )
    foreach ($file in $parts) {
        if (!(Test-Path -LiteralPath $file -PathType Leaf)) { throw "Cannot build handoff. Missing $file" }
    }
    Compress-Archive -LiteralPath $parts -DestinationPath $Destination -Force
}

function Get-PrismUninstallPlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$StateDirectory,
        [switch]$PurgePrivateState
    )

    return [pscustomobject]@{
        ProgramFiles = @(
            (Join-Path $StateDirectory 'sync.py'),
            (Join-Path $StateDirectory 'rclone.exe')
        )
        StateDirectory = [IO.Path]::GetFullPath($StateDirectory)
        RemovePrivateState = [bool]$PurgePrivateState
    }
}

function Assert-RcloneOAuthPortAvailable {
    [CmdletBinding()]
    param(
        [int]$Port = 53682,
        [scriptblock]$Probe
    )

    $available = $false
    if ($Probe) {
        $available = [bool](& $Probe $Port)
    } else {
        $listener = New-Object Net.Sockets.TcpListener ([Net.IPAddress]::Loopback, $Port)
        try {
            $listener.Start()
            $available = $true
        } catch {
            $available = $false
        } finally {
            if ($listener.Server) { $listener.Stop() }
        }
    }
    if (!$available) {
        throw "rclone's OAuth callback uses 127.0.0.1:$Port, and that port is occupied or Windows-reserved. rclone cannot choose another port. Provide a personal Google Desktop OAuth JSON to use an available port automatically. Never share its token or config file."
    }
}

function Get-RcloneAsset {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('x64', 'arm64')][string]$Architecture,
        [Parameter(Mandatory)][string]$Version
    )

    if ($Version -ne '1.76.1') { throw "No verified rclone asset is configured for version $Version." }
    $suffix = if ($Architecture -eq 'x64') { 'amd64' } else { 'arm64' }
    $archive = "rclone-v$Version-windows-$suffix.zip"
    $archiveHash = if ($Architecture -eq 'x64') {
        'DD427474E0CDB8BF1461C742340C893F153EC7BEDE92E5C1C80659248EC1DFA8'
    } else {
        '66B5F01604AA913284689A6B0C1111523C4D8317D47650232CF995A9FE50F805'
    }
    $executableHash = if ($Architecture -eq 'x64') {
        'A85E45EA173C71FBA29698C784A2AF6173A3BAAFC522E67B409C3DE6C4AD80C7'
    } else {
        '1DE2DD43C0345BCB279917AF88FF54BC3A00FE178433D0F490F0348F8CB89028'
    }
    [pscustomobject]@{
        Version = $Version
        Architecture = $Architecture
        ArchiveName = $archive
        Url = "https://downloads.rclone.org/v$Version/$archive"
        ArchiveSha256 = $archiveHash
        ExecutableSha256 = $executableHash
    }
}

function Install-RcloneBinary {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$InstallDirectory,
        [string]$Architecture,
        [string]$Version = '1.76.1',
        [psobject]$Asset,
        [scriptblock]$Downloader
    )

    if (!$Asset) {
        if (!$Architecture) { $Architecture = Get-OperatingSystemArchitecture }
        $Asset = Get-RcloneAsset -Architecture $Architecture -Version $Version
    }
    if ([IO.Path]::GetFileName($Asset.ArchiveName) -cne $Asset.ArchiveName -or
        $Asset.ArchiveSha256 -notmatch '^[A-Fa-f0-9]{64}$' -or
        $Asset.ExecutableSha256 -notmatch '^[A-Fa-f0-9]{64}$') {
        throw 'Invalid or incomplete rclone asset metadata.'
    }
    New-Item -ItemType Directory -Path $InstallDirectory -Force | Out-Null
    $target = Join-Path $InstallDirectory 'rclone.exe'
    if ((Test-Path -LiteralPath $target -PathType Leaf) -and
        (Get-FileHash -Algorithm SHA256 -LiteralPath $target).Hash -ieq $Asset.ExecutableSha256) {
        return $false
    }

    $temporaryRoot = Join-Path $InstallDirectory ('rclone-stage-' + [guid]::NewGuid().ToString('N'))
    $archivePath = Join-Path $temporaryRoot $Asset.ArchiveName
    $extractPath = Join-Path $temporaryRoot 'extract'
    $stagedExecutable = Join-Path $InstallDirectory ('rclone.exe.new-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $temporaryRoot,$extractPath -Force | Out-Null
    try {
        if ($Downloader) {
            & $Downloader $Asset.Url $archivePath
        } else {
            Invoke-WebRequest -UseBasicParsing -Uri $Asset.Url -OutFile $archivePath
        }
        if (!(Test-Path -LiteralPath $archivePath -PathType Leaf) -or
            (Get-FileHash -Algorithm SHA256 -LiteralPath $archivePath).Hash -ine $Asset.ArchiveSha256) {
            throw 'rclone download checksum failed; the current installation was kept.'
        }
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [IO.Compression.ZipFile]::ExtractToDirectory($archivePath, $extractPath)
        $expectedFolder = [IO.Path]::GetFileNameWithoutExtension($Asset.ArchiveName)
        $source = Join-Path (Join-Path $extractPath $expectedFolder) 'rclone.exe'
        if (!(Test-Path -LiteralPath $source -PathType Leaf) -or
            (Get-FileHash -Algorithm SHA256 -LiteralPath $source).Hash -ine $Asset.ExecutableSha256) {
            throw 'rclone executable checksum failed; the current installation was kept.'
        }
        Copy-Item -LiteralPath $source -Destination $stagedExecutable
        if ((Get-FileHash -Algorithm SHA256 -LiteralPath $stagedExecutable).Hash -ine $Asset.ExecutableSha256) {
            throw 'Staged rclone executable failed verification; the current installation was kept.'
        }
        if (Test-Path -LiteralPath $target) {
            $backup = $target + '.previous-' + [DateTime]::UtcNow.ToString('yyyyMMdd-HHmmssfff')
            [IO.File]::Replace($stagedExecutable, $target, $backup)
        } else {
            [IO.File]::Move($stagedExecutable, $target)
        }
        if ((Get-FileHash -Algorithm SHA256 -LiteralPath $target).Hash -ine $Asset.ExecutableSha256) {
            throw 'Installed rclone failed final verification.'
        }
        return $true
    } finally {
        Remove-Item -LiteralPath $temporaryRoot -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $stagedExecutable -Force -ErrorAction SilentlyContinue
    }
}

function Update-InstalledEngine {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SourcePath,
        [Parameter(Mandatory)][string]$TargetPath
    )

    if (!(Test-Path -LiteralPath $SourcePath -PathType Leaf)) { throw 'The new sync engine is missing.' }
    $sourceHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $SourcePath).Hash
    if ((Test-Path -LiteralPath $TargetPath -PathType Leaf) -and
        (Get-FileHash -Algorithm SHA256 -LiteralPath $TargetPath).Hash -ieq $sourceHash) {
        return $false
    }
    $targetDirectory = Split-Path -Parent $TargetPath
    New-Item -ItemType Directory -Path $targetDirectory -Force | Out-Null
    $temporary = $TargetPath + '.new-' + [guid]::NewGuid().ToString('N')
    try {
        Copy-Item -LiteralPath $SourcePath -Destination $temporary
        if ((Get-FileHash -Algorithm SHA256 -LiteralPath $temporary).Hash -ine $sourceHash) {
            throw 'Staged sync engine failed verification; the installed engine was kept.'
        }
        if (Test-Path -LiteralPath $TargetPath) {
            $backup = $TargetPath + '.previous-' + [DateTime]::UtcNow.ToString('yyyyMMdd-HHmmssfff')
            [IO.File]::Replace($temporary, $TargetPath, $backup)
        } else {
            [IO.File]::Move($temporary, $TargetPath)
        }
        if ((Get-FileHash -Algorithm SHA256 -LiteralPath $TargetPath).Hash -ine $sourceHash) {
            throw 'Installed sync engine failed final verification.'
        }
        return $true
    } finally {
        Remove-Item -LiteralPath $temporary -Force -ErrorAction SilentlyContinue
    }
}

function Format-PrismCommand {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Python,
        [Parameter(Mandatory)][string]$Engine,
        [Parameter(Mandatory)][ValidateSet('pre', 'post')][string]$Operation
    )

    foreach ($path in @($Python, $Engine)) {
        if (!$path -or $path.IndexOfAny([char[]]@('"', "`r", "`n", [char]0)) -ge 0) {
            throw 'Python and sync script paths must be non-empty and cannot contain quotes or line breaks.'
        }
    }
    $pythonPath = $Python.Replace('\', '/')
    $enginePath = $Engine.Replace('\', '/')
    # Prism stores INI strings with escaped quotes. Always quote both arguments,
    # not just paths with whitespace, so shell metacharacters remain literal.
    return '\"' + $pythonPath + '\" -I \"' + $enginePath + '\" ' + $Operation
}

function Test-PrismManagedCommand {
    param([string]$Value, [string]$Engine, [string]$Operation, [string]$Python)

    $decoded = $Value.Replace('\"', '"').Trim()
    $match = [regex]::Match($decoded, '^\s*"(?<python>[^"]+)"\s+-I\s+"(?<engine>[^"]+)"\s+(?<operation>pre|post)\s*$|^\s*(?<python>\S+)\s+-I\s+(?<engine>\S+)\s+(?<operation>pre|post)\s*$')
    if (!$match.Success -or $match.Groups['operation'].Value -cne $Operation) { return $false }
    $actual = $match.Groups['engine'].Value.Replace('/', '\')
    $expected = $Engine.Replace('/', '\')
    if (![string]::Equals($actual, $expected, [StringComparison]::OrdinalIgnoreCase)) { return $false }
    if ($Python) {
        $actualPython = $match.Groups['python'].Value.Replace('/', '\')
        $expectedPython = $Python.Replace('/', '\')
        if (![string]::Equals($actualPython, $expectedPython, [StringComparison]::OrdinalIgnoreCase)) { return $false }
    }
    return $true
}

function Set-PrismHooks {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$InstancePath,
        [Parameter(Mandatory)][string]$Python,
        [Parameter(Mandatory)][string]$Engine,
        [string]$BackupPath,
        [switch]$CheckOnly
    )

    $config = Join-Path $InstancePath 'instance.cfg'
    if (!(Test-Path -LiteralPath $config -PathType Leaf)) { throw 'Prism instance.cfg was not found.' }
    $bytes = [IO.File]::ReadAllBytes($config)
    $hasBom = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
    $offset = if ($hasBom) { 3 } else { 0 }
    $encoding = New-Object System.Text.UTF8Encoding($hasBom, $true)
    $old = $encoding.GetString($bytes, $offset, $bytes.Length - $offset)
    $newline = if ($old.Contains("`r`n")) { "`r`n" } elseif ($old.Contains("`n")) { "`n" } else { "`r`n" }
    $endsWithNewline = $old.EndsWith("`n") -or $old.EndsWith("`r")
    $lines = @([regex]::Split($old, '\r\n|\n|\r'))
    if ($endsWithNewline -and $lines.Count -gt 0) { $lines = @($lines[0..($lines.Count - 2)]) }

    $pre = Format-PrismCommand -Python $Python -Engine $Engine -Operation pre
    $post = Format-PrismCommand -Python $Python -Engine $Engine -Operation post
    $section = ''
    $generalCount = 0
    $keysSeen = @{}
    $output = New-Object 'System.Collections.Generic.List[string]'
    foreach ($line in $lines) {
        if ($line -match '^\s*\[([^\]]+)\]\s*(?:[;#].*)?$') {
            $section = $Matches[1]
            $output.Add($line)
            if ($section -eq 'General') {
                $generalCount++
                $output.Add('OverrideCommands=true')
                $output.Add('PreLaunchCommand=' + $pre)
                $output.Add('PostExitCommand=' + $post)
            }
            continue
        }

        if ($line -match '^\s*(OverrideCommands|PreLaunchCommand|PostExitCommand)\s*=(.*)$' -and $section -eq 'General') {
            $key = $Matches[1]
            $value = $Matches[2].Trim()
            if ($keysSeen.ContainsKey($key)) { throw "Duplicate $key entries found in [General]. No edit made." }
            $keysSeen[$key] = $true
            if ($key -eq 'PreLaunchCommand' -and $value -and !(Test-PrismManagedCommand -Value $value -Engine $Engine -Operation pre)) {
                throw 'Unrelated PreLaunchCommand detected. No edit made.'
            }
            if ($key -eq 'PostExitCommand' -and $value -and !(Test-PrismManagedCommand -Value $value -Engine $Engine -Operation post)) {
                throw 'Unrelated PostExitCommand detected. No edit made.'
            }
            continue
        }
        if ($section -eq 'UI' -and $line -match '^\s*(PreLaunchCommand|PostExitCommand)\s*=(.*)$') {
            $key = $Matches[1]
            $operation = if ($key -eq 'PreLaunchCommand') { 'pre' } else { 'post' }
            if (Test-PrismManagedCommand -Value $Matches[2].Trim() -Engine $Engine -Operation $operation) { continue }
        }
        $output.Add($line)
    }
    if ($generalCount -ne 1) { throw 'Expected exactly one [General] section. No edit made.' }

    $updated = $output -join $newline
    if ($endsWithNewline) { $updated += $newline }
    if ($CheckOnly -or $updated -ceq $old) { return $false }

    if (!$BackupPath) { $BackupPath = $config + '.before' }
    $backup = $BackupPath
    if (!(Test-Path -LiteralPath $backup)) { Copy-Item -LiteralPath $config -Destination $backup }
    $temporary = $config + '.' + [guid]::NewGuid().ToString('N')
    $replaceBackup = $temporary + '.before'
    try {
        [IO.File]::WriteAllBytes($temporary, $encoding.GetBytes($updated))
        [IO.File]::Replace($temporary, $config, $replaceBackup)
    } finally {
        Remove-Item -LiteralPath $temporary -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $replaceBackup -Force -ErrorAction SilentlyContinue
    }
    return $true
}

function Remove-PrismHooks {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$InstancePath,
        [string]$ExpectedPython,
        [Parameter(Mandatory)][string]$ExpectedEngine,
        [string]$BackupPath
    )

    $config = Join-Path $InstancePath 'instance.cfg'
    if (!(Test-Path -LiteralPath $config -PathType Leaf)) { return $false }
    $bytes = [IO.File]::ReadAllBytes($config)
    $hasBom = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
    $offset = if ($hasBom) { 3 } else { 0 }
    $encoding = New-Object System.Text.UTF8Encoding($hasBom, $true)
    $old = $encoding.GetString($bytes, $offset, $bytes.Length - $offset)
    $newline = if ($old.Contains("`r`n")) { "`r`n" } elseif ($old.Contains("`n")) { "`n" } else { "`r`n" }
    $endsWithNewline = $old.EndsWith("`n") -or $old.EndsWith("`r")
    $lines = @([regex]::Split($old, '\r\n|\n|\r'))
    if ($endsWithNewline -and $lines.Count -gt 0) { $lines = @($lines[0..($lines.Count - 2)]) }
    $section = ''
    $removedPre = $false
    $removedPost = $false
    $overrideIndex = -1
    $output = New-Object 'System.Collections.Generic.List[string]'
    foreach ($line in $lines) {
        if ($line -match '^\s*\[([^\]]+)\]') { $section = $Matches[1]; $output.Add($line); continue }
        if ($section -eq 'General' -and $line -match '^\s*OverrideCommands\s*=') {
            $overrideIndex = $output.Count
            $output.Add($line)
            continue
        }
        if ($section -eq 'General' -and $line -match '^\s*PreLaunchCommand=(.*)$' -and
            (Test-PrismManagedCommand -Value $Matches[1].Trim() -Engine $ExpectedEngine -Operation pre -Python $ExpectedPython)) {
            $removedPre = $true
            continue
        }
        if ($section -eq 'General' -and $line -match '^\s*PostExitCommand=(.*)$' -and
            (Test-PrismManagedCommand -Value $Matches[1].Trim() -Engine $ExpectedEngine -Operation post -Python $ExpectedPython)) {
            $removedPost = $true
            continue
        }
        if ($section -eq 'UI' -and $line -match '^\s*(PreLaunchCommand|PostExitCommand)\s*=(.*)$') {
            $operation = if ($Matches[1] -eq 'PreLaunchCommand') { 'pre' } else { 'post' }
            if (Test-PrismManagedCommand -Value $Matches[2].Trim() -Engine $ExpectedEngine -Operation $operation -Python $ExpectedPython) {
                if ($operation -eq 'pre') { $removedPre = $true } else { $removedPost = $true }
                continue
            }
        }
        $output.Add($line)
    }
    if (!$removedPre -and !$removedPost) { return $false }
    if ($removedPre -and $removedPost -and $overrideIndex -ge 0) {
        if (!$BackupPath) { $BackupPath = $config + '.before' }
        $backup = $BackupPath
        if (Test-Path -LiteralPath $backup) {
            $previousOverride = $null
            $previousText = [IO.File]::ReadAllText($backup)
            $previousSection = ''
            foreach ($previousLine in [regex]::Split($previousText, '\r\n|\n|\r')) {
                if ($previousLine -match '^\s*\[([^\]]+)\]') { $previousSection = $Matches[1]; continue }
                if ($previousSection -eq 'General' -and $previousLine -match '^\s*OverrideCommands\s*=') {
                    $previousOverride = $previousLine
                    break
                }
            }
            if ($previousOverride) { $output[$overrideIndex] = $previousOverride }
            else { $output.RemoveAt($overrideIndex) }
        }
    }
    $updated = $output -join $newline
    if ($endsWithNewline) { $updated += $newline }
    if ($updated -ceq $old) { return $false }

    $temporary = $config + '.' + [guid]::NewGuid().ToString('N')
    $replaceBackup = $temporary + '.before'
    try {
        [IO.File]::WriteAllBytes($temporary, $encoding.GetBytes($updated))
        [IO.File]::Replace($temporary, $config, $replaceBackup)
    } finally {
        Remove-Item -LiteralPath $temporary -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $replaceBackup -Force -ErrorAction SilentlyContinue
    }
    return $true
}

Export-ModuleMember -Function @(
    'Get-OperatingSystemArchitecture',
    'Get-CompatiblePython',
    'Get-PrismInstances',
    'Get-WorldCandidates',
    'Select-PrismInstance',
    'Select-PrismWorld',
    'Assert-WorldDestination',
    'Read-PrismHandoff',
    'New-PrismHandoff',
    'Get-PrismUninstallPlan',
    'Assert-RcloneOAuthPortAvailable',
    'Get-RcloneAsset',
    'Install-RcloneBinary',
    'Update-InstalledEngine',
    'Format-PrismCommand',
    'Set-PrismHooks',
    'Remove-PrismHooks'
)
