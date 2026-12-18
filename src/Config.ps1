# Config.ps1 - Portable configuration loader for InstallTrace

function Get-InstallTraceRoot {
    return Split-Path -Parent $PSScriptRoot
}

function Expand-TracePath {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
    return [Environment]::ExpandEnvironmentVariables($Path).TrimEnd('\')
}

function Get-ShortcutLocations {
    $folders = @(
        [Environment]::GetFolderPath('Desktop'),
        [Environment]::GetFolderPath('CommonDesktopDirectory'),
        [Environment]::GetFolderPath('StartMenu'),
        [Environment]::GetFolderPath('CommonStartMenu')
    )
    $unique = @()
    foreach ($f in $folders) {
        if (-not [string]::IsNullOrWhiteSpace($f) -and (Test-Path -LiteralPath $f)) {
            $norm = $f.TrimEnd('\')
            if ($unique -notcontains $norm) {
                $unique += $norm
            }
        }
    }
    return $unique
}

function Get-InstallTraceConfig {
    param(
        [string]$CustomConfigPath
    )

    $root = Get-InstallTraceRoot
    $defaultPath = Join-Path $root 'config\default-config.json'
    if (-not (Test-Path -LiteralPath $defaultPath)) {
        throw "Default config not found at: $defaultPath"
    }

    $cfg = Get-Content -LiteralPath $defaultPath -Raw -Encoding UTF8 | ConvertFrom-Json

    # Overlay user-specific config if present
    $userConfigPath = if ($CustomConfigPath) {
        $CustomConfigPath
    } else {
        Join-Path (Expand-TracePath '%LOCALAPPDATA%\InstallTrace') 'config.json'
    }

    if (Test-Path -LiteralPath $userConfigPath) {
        $userCfg = Get-Content -LiteralPath $userConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($prop in $userCfg.PSObject.Properties) {
            $cfg | Add-Member -MemberType NoteProperty -Name $prop.Name -Value $prop.Value -Force
        }
    }

    # Expand watchPaths + include shortcut folders
    $expandedWatch = New-Object System.Collections.Generic.List[string]
    foreach ($p in $cfg.watchPaths) {
        $ep = Expand-TracePath $p
        if ($ep -and (Test-Path -LiteralPath $ep) -and (-not $expandedWatch.Contains($ep))) {
            $expandedWatch.Add($ep)
        }
    }

    $shortcutDirs = Get-ShortcutLocations
    $sessionsDir = Expand-TracePath $cfg.sessionsDir

    return [PSCustomObject]@{
        Version                         = $cfg.version
        SessionsDir                     = $sessionsDir
        WatchPaths                      = $expandedWatch.ToArray()
        ShortcutPaths                   = $shortcutDirs
        ExcludePathFragments            = @($cfg.excludePathFragments)
        ExcludeExtensions               = @($cfg.excludeExtensions)
        ExcludeProcesses                = @($cfg.excludeProcesses)
        RegistryWatchKeys               = @($cfg.registryWatchKeys)
        DefaultBackend                  = $cfg.defaultBackend
        UseRecycleBinByDefault          = [bool]$cfg.useRecycleBinByDefault
        ExportRegistryBackupBeforeClean = [bool]$cfg.exportRegistryBackupBeforeClean
        UserConfigPath                  = $userConfigPath
    }
}

function Save-InstallTraceUserConfig {
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Config
    )
    $dir = Split-Path -Parent $Config.UserConfigPath
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }

    $payload = [ordered]@{
        sessionsDir                     = $Config.SessionsDir
        watchPaths                      = $Config.WatchPaths
        excludePathFragments            = $Config.ExcludePathFragments
        excludeExtensions               = $Config.ExcludeExtensions
        excludeProcesses                = $Config.ExcludeProcesses
        registryWatchKeys               = $Config.RegistryWatchKeys
        defaultBackend                  = $Config.DefaultBackend
        useRecycleBinByDefault          = $Config.UseRecycleBinByDefault
        exportRegistryBackupBeforeClean = $Config.ExportRegistryBackupBeforeClean
    }
    $payload | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $Config.UserConfigPath -Encoding UTF8
}
