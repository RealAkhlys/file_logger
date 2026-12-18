# Cleaner.ps1 - Safe uninstaller/cleaner for recorded InstallTrace sessions

function Invoke-SessionClean {
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Config,
        [Parameter(Mandatory)]
        [string]$SessionId,
        [switch]$DryRun,
        [switch]$Permanent
    )

    $sessionDir = Join-Path $Config.SessionsDir $SessionId
    $manifestPath = Join-Path $sessionDir 'manifest.json'
    if (-not (Test-Path -LiteralPath $manifestPath)) {
        throw "Manifest not found for session '$SessionId'"
    }

    $manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $usePermanent = if ($PSBoundParameters.ContainsKey('Permanent')) {
        [bool]$Permanent
    } else {
        -not $Config.UseRecycleBinByDefault
    }

    $report = [PSCustomObject]@{
        SessionId             = $SessionId
        DryRun                = [bool]$DryRun
        Permanent             = $usePermanent
        FilesRemoved          = 0
        ShortcutsRemoved      = 0
        DirsRemoved           = 0
        RegistryKeysRemoved   = 0
        RegistryValuesRemoved = 0
        SkippedProtected      = New-Object System.Collections.Generic.List[string]
        BackupFiles           = New-Object System.Collections.Generic.List[string]
        Errors                = New-Object System.Collections.Generic.List[string]
    }

    # 1. Remove created files
    foreach ($f in $manifest.createdFiles) {
        $p = $f.Path
        if (-not $p -or -not (Test-Path -LiteralPath $p -PathType Leaf)) { continue }

        if (Test-IsProtectedPath -Path $p) {
            $report.SkippedProtected.Add($p)
            continue
        }

        if ($DryRun) {
            $report.FilesRemoved++
            continue
        }

        try {
            if (Invoke-SafeDeleteFile -Path $p -Permanent:$usePermanent) {
                $report.FilesRemoved++
            }
        } catch {
            $report.Errors.Add("File '$p': $($_.Exception.Message)")
        }
    }

    # 2. Remove created shortcuts
    foreach ($s in $manifest.createdShortcuts) {
        if (-not $s -or -not (Test-Path -LiteralPath $s -PathType Leaf)) { continue }

        if (Test-IsProtectedPath -Path $s) {
            $report.SkippedProtected.Add($s)
            continue
        }

        if ($DryRun) {
            $report.ShortcutsRemoved++
            continue
        }

        try {
            if (Invoke-SafeDeleteFile -Path $s -Permanent:$usePermanent) {
                $report.ShortcutsRemoved++
            }
        } catch {
            $report.Errors.Add("Shortcut '$s': $($_.Exception.Message)")
        }
    }

    # 3. Remove empty created directories (deepest paths first)
    $sortedDirs = @($manifest.createdDirectories) | Sort-Object { $_.Length } -Descending
    foreach ($d in $sortedDirs) {
        if (-not $d -or -not (Test-Path -LiteralPath $d -PathType Container)) { continue }

        if (Test-IsProtectedPath -Path $d) {
            $report.SkippedProtected.Add($d)
            continue
        }

        if ($DryRun) {
            $report.DirsRemoved++
            continue
        }

        try {
            if (Invoke-SafeDeleteEmptyDirectory -Path $d -Permanent:$usePermanent) {
                $report.DirsRemoved++
            }
        } catch {
            $report.Errors.Add("Directory '$d': $($_.Exception.Message)")
        }
    }

    # 4. Remove created registry keys (with .reg backup)
    $backupDir = Join-Path $sessionDir 'backups'
    $idx = 0
    foreach ($rk in $manifest.createdRegistryKeys) {
        if (-not $rk -or -not (Test-Path -LiteralPath $rk)) { continue }

        if (Test-IsProtectedRegistryKey -RegistryPath $rk) {
            $report.SkippedProtected.Add($rk)
            continue
        }

        if ($DryRun) {
            $report.RegistryKeysRemoved++
            continue
        }

        try {
            if ($Config.ExportRegistryBackupBeforeClean) {
                $idx++
                $bkFile = Join-Path $backupDir "regkey_${idx}.reg"
                if (Export-RegistryBackup -RegistryPath $rk -BackupFilePath $bkFile) {
                    $report.BackupFiles.Add($bkFile)
                }
            }
            Remove-Item -LiteralPath $rk -Recurse -Force -ErrorAction Stop
            $report.RegistryKeysRemoved++
        } catch {
            $report.Errors.Add("Registry Key '$rk': $($_.Exception.Message)")
        }
    }

    # 5. Remove created registry values (e.g., Run/RunOnce startup entries)
    foreach ($rv in $manifest.createdRegistryValues) {
        if (-not $rv.KeyPath -or -not $rv.ValueName) { continue }
        if (-not (Test-Path -LiteralPath $rv.KeyPath)) { continue }

        $existing = Get-ItemProperty -LiteralPath $rv.KeyPath -Name $rv.ValueName -ErrorAction SilentlyContinue
        if (-not $existing) { continue }

        if ($DryRun) {
            $report.RegistryValuesRemoved++
            continue
        }

        try {
            if ($Config.ExportRegistryBackupBeforeClean) {
                $idx++
                $bkFile = Join-Path $backupDir "regval_${idx}.reg"
                if (Export-RegistryBackup -RegistryPath $rv.KeyPath -BackupFilePath $bkFile) {
                    $report.BackupFiles.Add($bkFile)
                }
            }
            Remove-ItemProperty -LiteralPath $rv.KeyPath -Name $rv.ValueName -Force -ErrorAction Stop
            $report.RegistryValuesRemoved++
        } catch {
            $report.Errors.Add("Registry Value '$($rv.KeyPath)\$($rv.ValueName)': $($_.Exception.Message)")
        }
    }

    # Update manifest cleanedAt timestamp if not dry-run
    if (-not $DryRun) {
        $manifest.cleanedAt = (Get-Date).ToString('o')
        $manifest | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $manifestPath -Encoding UTF8
    }

    return $report
}
