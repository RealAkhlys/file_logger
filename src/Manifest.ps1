# Manifest.ps1 - Session manifest creation, storage, listing, and report export

function New-SessionId {
    param([string]$AppName)
    $safeName = ($AppName -replace '[^a-zA-Z0-9_\-\.]', '_').Trim('_')
    if ([string]::IsNullOrWhiteSpace($safeName)) { $safeName = 'InstallSession' }
    $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    return "${safeName}_${stamp}"
}

function Save-InstallManifest {
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Config,
        [Parameter(Mandatory)]
        [string]$SessionName,
        [string]$InstallerPath,
        [string]$Backend,
        [datetime]$StartedAt,
        [datetime]$FinishedAt,
        [Parameter(Mandatory)]
        [PSCustomObject]$Diff,
        [object[]]$LiveEvents = @()
    )

    if (-not (Test-Path -LiteralPath $Config.SessionsDir)) {
        New-Item -ItemType Directory -Path $Config.SessionsDir -Force | Out-Null
    }

    # Build lookup of live process attribution by file path
    $procMap = New-Object 'System.Collections.Generic.Dictionary[string, string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($ev in $LiveEvents) {
        if ($ev.Path -and $ev.Process -and (-not $procMap.ContainsKey($ev.Path))) {
            $procMap[$ev.Path] = $ev.Process
        }
    }

    # Enrich CreatedFiles with process attribution if captured
    $enrichedFiles = @()
    [long]$totalBytes = 0
    foreach ($f in $Diff.CreatedFiles) {
        $proc = if ($procMap.ContainsKey($f.Path)) { $procMap[$f.Path] } else { $f.Process }
        $totalBytes += [long]$f.Size
        $enrichedFiles += [PSCustomObject]@{
            Path    = $f.Path
            Size    = [long]$f.Size
            Process = $proc
        }
    }

    # Merge any live-only created files that snapshot might have missed (e.g., outside snapshot or fast temp-then-move)
    $knownPaths = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($f in $enrichedFiles) { [void]$knownPaths.Add($f.Path) }

    foreach ($ev in $LiveEvents) {
        if ($ev.Path -and (-not $knownPaths.Contains($ev.Path)) -and (Test-Path -LiteralPath $ev.Path -PathType Leaf)) {
            try {
                $fi = New-Object System.IO.FileInfo($ev.Path)
                $totalBytes += $fi.Length
                $enrichedFiles += [PSCustomObject]@{
                    Path    = $ev.Path
                    Size    = $fi.Length
                    Process = $ev.Process
                }
                [void]$knownPaths.Add($ev.Path)
            } catch {}
        }
    }

    $sessionId = New-SessionId -AppName $SessionName
    $sessionFolder = Join-Path $Config.SessionsDir $sessionId
    New-Item -ItemType Directory -Path $sessionFolder -Force | Out-Null

    $manifest = [ordered]@{
        schemaVersion         = '1.0'
        sessionId             = $sessionId
        name                  = $SessionName
        installerPath         = $InstallerPath
        backend               = $Backend
        startedAt             = $StartedAt.ToString('o')
        finishedAt            = $FinishedAt.ToString('o')
        cleanedAt             = $null
        summary               = [ordered]@{
            createdFilesCount       = $enrichedFiles.Count
            modifiedFilesCount      = $Diff.ModifiedFiles.Count
            createdDirectoriesCount = $Diff.CreatedDirectories.Count
            createdShortcutsCount   = $Diff.CreatedShortcuts.Count
            createdRegistryKeys     = $Diff.CreatedRegistryKeys.Count
            createdRegistryValues   = $Diff.CreatedRegistryValues.Count
            totalBytes              = $totalBytes
        }
        createdFiles          = $enrichedFiles
        modifiedFiles         = $Diff.ModifiedFiles
        createdDirectories    = $Diff.CreatedDirectories
        createdShortcuts      = $Diff.CreatedShortcuts
        createdRegistryKeys   = $Diff.CreatedRegistryKeys
        createdRegistryValues = $Diff.CreatedRegistryValues
    }

    $manifestPath = Join-Path $sessionFolder 'manifest.json'
    $manifest | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $manifestPath -Encoding UTF8

    # Also write a human-readable summary text file
    $txtPath = Join-Path $sessionFolder 'summary.txt'
    Export-ManifestTextReport -Manifest ([PSCustomObject]$manifest) -OutputPath $txtPath

    return [PSCustomObject]@{
        SessionId    = $sessionId
        SessionDir   = $sessionFolder
        ManifestPath = $manifestPath
        SummaryPath  = $txtPath
        Manifest     = [PSCustomObject]$manifest
    }
}

function Get-InstallSessions {
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Config
    )

    if (-not (Test-Path -LiteralPath $Config.SessionsDir)) {
        return @()
    }

    $results = @()
    $dirs = Get-ChildItem -LiteralPath $Config.SessionsDir -Directory -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending
    foreach ($d in $dirs) {
        $mp = Join-Path $d.FullName 'manifest.json'
        if (Test-Path -LiteralPath $mp) {
            try {
                $m = Get-Content -LiteralPath $mp -Raw -Encoding UTF8 | ConvertFrom-Json
                $results += [PSCustomObject]@{
                    SessionId    = $m.sessionId
                    Name         = $m.name
                    StartedAt    = $m.startedAt
                    CleanedAt    = $m.cleanedAt
                    FilesCount   = $m.summary.createdFilesCount
                    RegCount     = ($m.summary.createdRegistryKeys + $m.summary.createdRegistryValues)
                    Shortcuts    = $m.summary.createdShortcutsCount
                    TotalBytes   = $m.summary.totalBytes
                    ManifestPath = $mp
                    SessionDir   = $d.FullName
                }
            } catch {}
        }
    }
    return ,$results
}

function Get-InstallManifest {
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Config,
        [Parameter(Mandatory)]
        [string]$SessionId
    )

    $mp = Join-Path (Join-Path $Config.SessionsDir $SessionId) 'manifest.json'
    if (-not (Test-Path -LiteralPath $mp)) {
        throw "Session '$SessionId' not found at $mp"
    }
    return Get-Content -LiteralPath $mp -Raw -Encoding UTF8 | ConvertFrom-Json
}

function Export-ManifestTextReport {
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Manifest,
        [Parameter(Mandatory)]
        [string]$OutputPath
    )

    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine("============================================================")
    [void]$sb.AppendLine(" InstallTrace Session Report: $($Manifest.name)")
    [void]$sb.AppendLine("============================================================")
    [void]$sb.AppendLine("Session ID : $($Manifest.sessionId)")
    [void]$sb.AppendLine("Started    : $($Manifest.startedAt)")
    [void]$sb.AppendLine("Finished   : $($Manifest.finishedAt)")
    [void]$sb.AppendLine("Backend    : $($Manifest.backend)")
    if ($Manifest.installerPath) {
        [void]$sb.AppendLine("Installer  : $($Manifest.installerPath)")
    }
    [void]$sb.AppendLine("")
    [void]$sb.AppendLine("--- Summary ---")
    [void]$sb.AppendLine("Created Files       : $($Manifest.summary.createdFilesCount)")
    [void]$sb.AppendLine("Created Directories : $($Manifest.summary.createdDirectoriesCount)")
    [void]$sb.AppendLine("Created Shortcuts   : $($Manifest.summary.createdShortcutsCount)")
    [void]$sb.AppendLine("Created Reg Keys    : $($Manifest.summary.createdRegistryKeys)")
    [void]$sb.AppendLine("Created Reg Values  : $($Manifest.summary.createdRegistryValues)")
    $mb = [math]::Round(($Manifest.summary.totalBytes / 1MB), 2)
    [void]$sb.AppendLine("Total Size          : $mb MB")
    [void]$sb.AppendLine("")

    if ($Manifest.createdShortcuts.Count -gt 0) {
        [void]$sb.AppendLine("--- Shortcuts ---")
        foreach ($s in $Manifest.createdShortcuts) { [void]$sb.AppendLine("  [LNK] $s") }
        [void]$sb.AppendLine("")
    }

    if ($Manifest.createdRegistryKeys.Count -gt 0) {
        [void]$sb.AppendLine("--- Registry Keys ---")
        foreach ($rk in $Manifest.createdRegistryKeys) { [void]$sb.AppendLine("  [REG KEY] $rk") }
        [void]$sb.AppendLine("")
    }

    if ($Manifest.createdRegistryValues.Count -gt 0) {
        [void]$sb.AppendLine("--- Registry Values ---")
        foreach ($rv in $Manifest.createdRegistryValues) { [void]$sb.AppendLine("  [REG VAL] $($rv.KeyPath)\$($rv.ValueName) = $($rv.ValueData)") }
        [void]$sb.AppendLine("")
    }

    if ($Manifest.createdFiles.Count -gt 0) {
        [void]$sb.AppendLine("--- Created Files ---")
        foreach ($f in $Manifest.createdFiles) {
            $proc = if ($f.Process) { " ($($f.Process))" } else { "" }
            [void]$sb.AppendLine("  $($f.Path)$proc")
        }
    }

    $sb.ToString() | Set-Content -LiteralPath $OutputPath -Encoding UTF8
}
