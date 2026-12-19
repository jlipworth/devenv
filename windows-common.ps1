# windows-common.ps1
# Shared Windows PowerShell 5.1+ / PowerShell 7+ helpers dot-sourced by
# setup-dev-tools.ps1 and install-windows-terminal-tooling.ps1.
# Dot-sourcing (rather than Import-Module) preserves the caller's
# $ErrorActionPreference and $ProgressPreference across PS 5.1 and PS 7+.

function Get-VersionFromConfig {
    param(
        [Parameter(Mandatory = $true)][string]$ConfigPath,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$Fallback
    )

    if (Test-Path $ConfigPath) {
        $match = Select-String -Path $ConfigPath -Pattern "^$Name=`"([^`"]+)`"" -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($match -and $match.Matches[0].Groups[1].Value) {
            return $match.Matches[0].Groups[1].Value
        }
    }

    return $Fallback
}

function Add-PathOnce {
    param([Parameter(Mandatory = $true)][string]$Dir)

    if (-not $Dir) { return }
    if (-not (Test-Path $Dir)) { return }

    $pathEntries = $env:Path -split ';'
    if ($pathEntries -notcontains $Dir) {
        $env:Path = "$Dir;$env:Path"
    }
}

function Add-UserPathOnce {
    param([Parameter(Mandatory = $true)][string]$Dir)

    if (-not $Dir) { return }
    if (-not (Test-Path $Dir)) { return }

    Add-PathOnce $Dir

    $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
    $pathEntries = @()

    if ($userPath) {
        $pathEntries = $userPath -split ';' | Where-Object { $_ }
    }

    if ($pathEntries -notcontains $Dir) {
        $newUserPath = if ($userPath) { "$userPath;$Dir" } else { $Dir }
        [Environment]::SetEnvironmentVariable("Path", $newUserPath, "User")
    }
}

function Get-DirectoryCommandCandidatePaths {
    param(
        [Parameter(Mandatory = $true)][string[]]$Directories,
        [Parameter(Mandatory = $true)][string[]]$BinaryNames,
        [switch]$IncludeExtensionless
    )

    $candidatePaths = @()

    foreach ($directory in ($Directories | Where-Object { $_ })) {
        foreach ($binaryName in $BinaryNames) {
            $candidatePaths += @(
                (Join-Path $directory "$binaryName.exe"),
                (Join-Path $directory "$binaryName.cmd"),
                (Join-Path $directory "$binaryName.ps1")
            )

            if ($IncludeExtensionless) {
                $candidatePaths += (Join-Path $directory $binaryName)
            }
        }
    }

    return $candidatePaths | Select-Object -Unique
}

function Refresh-SessionPath {
    $pathEntries = @()

    foreach ($pathValue in @(
        $env:Path,
        [Environment]::GetEnvironmentVariable("Path", "User"),
        [Environment]::GetEnvironmentVariable("Path", "Machine")
    )) {
        if (-not $pathValue) { continue }

        foreach ($entry in ($pathValue -split ';' | Where-Object { $_ })) {
            if ($pathEntries -notcontains $entry) {
                $pathEntries += $entry
            }
        }
    }

    if ($pathEntries.Count -gt 0) {
        $env:Path = $pathEntries -join ';'
    }
}

function Get-CommandInfoAny {
    param([Parameter(Mandatory = $true)][string[]]$Names)

    foreach ($name in $Names) {
        $commandInfo = Get-Command $name -ErrorAction SilentlyContinue
        if ($commandInfo) {
            return $commandInfo
        }
    }

    return $null
}

function Wait-ForCommandInfo {
    param(
        [Parameter(Mandatory = $true)][string[]]$Names,
        [string[]]$CandidatePaths = @(),
        [int]$TimeoutSeconds = 15,
        [int]$PollMilliseconds = 500
    )

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)

    do {
        Refresh-SessionPath

        foreach ($candidatePath in ($CandidatePaths | Where-Object { $_ })) {
            if (Test-Path $candidatePath) {
                Add-PathOnce (Split-Path -Parent $candidatePath)
            }
        }

        $commandInfo = Get-CommandInfoAny -Names $Names
        if ($commandInfo) {
            return $commandInfo
        }

        foreach ($candidatePath in ($CandidatePaths | Where-Object { $_ })) {
            if (-not (Test-Path $candidatePath)) { continue }

            $commandInfo = Get-Command $candidatePath -ErrorAction SilentlyContinue
            if ($commandInfo) {
                return $commandInfo
            }
        }

        Start-Sleep -Milliseconds $PollMilliseconds
    } while ((Get-Date) -lt $deadline)

    return $null
}

function Test-CommandExists {
    param([Parameter(Mandatory = $true)][string]$Name)

    return $null -ne (Get-Command $Name -ErrorAction SilentlyContinue)
}

function Test-WingetPackageInstalled {
    param([Parameter(Mandatory = $true)][string]$Id)

    $wingetOutput = (& winget list --id $Id -e --source winget --accept-source-agreements | Out-String)
    return ($wingetOutput -match [regex]::Escape($Id))
}

function Find-WingetInstalledBinary {
    param(
        [Parameter(Mandatory = $true)][string]$PackagePrefix,
        [Parameter(Mandatory = $true)][string[]]$BinaryNames
    )

    $packagesRoot = Join-Path $env:LOCALAPPDATA "Microsoft\WinGet\Packages"
    if (-not (Test-Path $packagesRoot)) {
        return $null
    }

    $packageDir = Get-ChildItem -Path $packagesRoot -Directory -Filter "$PackagePrefix*" -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending |
        Select-Object -First 1

    if (-not $packageDir) {
        return $null
    }

    foreach ($binaryName in $BinaryNames) {
        $candidatePaths = Get-ChildItem -Path $packageDir.FullName -Recurse -File -Filter "$binaryName.exe" -ErrorAction SilentlyContinue |
            Sort-Object FullName
        if ($candidatePaths) {
            return $candidatePaths[0].FullName
        }
    }

    return $null
}

function Get-WingetLinkCandidatePaths {
    param([Parameter(Mandatory = $true)][string[]]$BinaryNames)

    $candidateDirs = @(
        (Join-Path $env:LOCALAPPDATA "Microsoft\WinGet\Links"),
        (Join-Path $env:LOCALAPPDATA "Microsoft\WindowsApps")
    )

    return Get-DirectoryCommandCandidatePaths -Directories $candidateDirs -BinaryNames $BinaryNames
}

function Invoke-WingetInstall {
    param(
        [Parameter(Mandatory = $true)][string]$Id,
        [switch]$UserScope
    )

    $wingetArgs = @(
        "install",
        "--id", $Id,
        "-e",
        "--source", "winget",
        "--accept-source-agreements",
        "--accept-package-agreements"
    )

    if ($UserScope) {
        $wingetArgs += @("--scope", "user")
    }

    & winget @wingetArgs | Out-Host
    return ($LASTEXITCODE -eq 0)
}

function Ensure-WingetBinaryInstalled {
    param(
        [Parameter(Mandatory = $true)][string]$Id,
        [Parameter(Mandatory = $true)][string]$PackagePrefix,
        [Parameter(Mandatory = $true)][string[]]$BinaryNames,
        [Parameter(Mandatory = $true)][string]$DisplayName,
        [string[]]$ExtraCandidatePaths = @()
    )

    $candidatePaths = @(
        @(Get-WingetLinkCandidatePaths -BinaryNames $BinaryNames)
        @($ExtraCandidatePaths | Where-Object { $_ })
    )

    $commandInfo = Wait-ForCommandInfo -Names $BinaryNames -CandidatePaths $candidatePaths -TimeoutSeconds 2
    if ($commandInfo) {
        return $commandInfo
    }

    $installSucceeded = Invoke-WingetInstall -Id $Id -UserScope
    if ((-not $installSucceeded) -and (-not (Test-WingetPackageInstalled $Id))) {
        throw "$DisplayName install failed via winget."
    }

    Add-UserPathOnce "$env:LOCALAPPDATA\Microsoft\WinGet\Links"

    $installedBinary = Find-WingetInstalledBinary -PackagePrefix $PackagePrefix -BinaryNames $BinaryNames
    if ($installedBinary) {
        Add-UserPathOnce (Split-Path -Parent $installedBinary)
        $candidatePaths += $installedBinary
    }

    $commandInfo = Wait-ForCommandInfo -Names $BinaryNames -CandidatePaths $candidatePaths -TimeoutSeconds 20

    if ((-not $commandInfo) -and (-not $installedBinary)) {
        $installedBinary = Find-WingetInstalledBinary -PackagePrefix $PackagePrefix -BinaryNames $BinaryNames
        if ($installedBinary) {
            Add-UserPathOnce (Split-Path -Parent $installedBinary)
            $candidatePaths += $installedBinary
            $commandInfo = Wait-ForCommandInfo -Names $BinaryNames -CandidatePaths $candidatePaths -TimeoutSeconds 10
        }
    }

    if (-not $commandInfo) {
        throw "$DisplayName was installed but no command was found. Check WinGet package '$Id'."
    }

    return $commandInfo
}
