<#
.SYNOPSIS
    InstallTrace - Monitor Windows software installations and cleanly remove leftovers.

.DESCRIPTION
    Tracks files, directories, shortcuts, and registry entries created during an installation
    using Before/After snapshots combined with real-time watchers (FileSystemWatcher, Windows
    Security Audit 4663, or Sysmon Event 11). Generates a session manifest and provides a safe,
    Recycle-Bin-first cleaner with automatic registry backups.

.EXAMPLE
    .\InstallTrace.ps1 track -Installer "C:\Downloads\MyAppSetup.exe" -Name "MyApp"
    .\InstallTrace.ps1 watch -Name "ManualInstall"
    .\InstallTrace.ps1 list
    .\InstallTrace.ps1 show -Session "MyApp_20261218_010500"
    .\InstallTrace.ps1 clean -Session "MyApp_20261218_010500" -DryRun
    .\InstallTrace.ps1 clean -Session "MyApp_20261218_010500"
#>

[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('track', 'watch', 'list', 'show', 'clean', 'audit', 'help')]
    [string]$Command = 'help',

    [string]$Name,
    [string]$Installer,
    [string]$Arguments = '',
    [string]$Session,
    [ValidateSet('Auto', 'FileSystemWatcher', 'SecurityAudit', 'Sysmon')]
    [string]$Backend = 'Auto',
    [string]$ConfigPath,
    [switch]$SkipSnapshot,
    [switch]$DryRun,
    [switch]$Permanent,
    [switch]$Force,
    [switch]$Enable,
    [switch]$Disable,
    [switch]$Status
)

$ErrorActionPreference = 'Stop'

# Load core modules
$srcDir = Join-Path $PSScriptRoot 'src'
. (Join-Path $srcDir 'Config.ps1')
. (Join-Path $srcDir 'Safety.ps1')
. (Join-Path $srcDir 'Snapshot.ps1')
. (Join-Path $srcDir 'Watcher.ps1')
. (Join-Path $srcDir 'Manifest.ps1')
. (Join-Path $srcDir 'Cleaner.ps1')

function Show-Help {
    Write-Host @"

InstallTrace v1.0 - Windows Installer Monitor & Safe Cleaner
=============================================================

COMMANDS:
  track   Launch an installer, monitor all changes, and save an install manifest.
          Example: .\InstallTrace.ps1 track -Installer "setup.exe" -Name "MyApp"

  watch   Start manual monitoring (press Q to stop and save manifest).
          Example: .\InstallTrace.ps1 watch -Name "ManualApp"

  list    List all recorded install sessions.
          Example: .\InstallTrace.ps1 list

  show    Inspect details of a recorded session.
          Example: .\InstallTrace.ps1 show -Session "MyApp_20261218_010500"

  clean   Safely remove files, shortcuts, and registry keys from a session.
          Example: .\InstallTrace.ps1 clean -Session "MyApp_20261218_010500" -DryRun
          Example: .\InstallTrace.ps1 clean -Session "MyApp_20261218_010500"

  audit   Enable, disable, or check Windows Security Audit Log (4663) status.
          Example: .\InstallTrace.ps1 audit -Status

OPTIONS:
  -Backend Auto|FileSystemWatcher|SecurityAudit|Sysmon
  -SkipSnapshot   Skip filesystem pre/post diff (faster, relies on live watcher)
  -DryRun         Preview what 'clean' would remove without deleting anything
  -Permanent      Delete permanently instead of sending to Recycle Bin
  -Force          Skip confirmation prompt during 'clean'

"@ -ForegroundColor Cyan
}

$config = Get-InstallTraceConfig -CustomConfigPath $ConfigPath

switch ($Command) {
    'help' {
        Show-Help
    }

    'track' {
        if (-not $Installer -or -not (Test-Path -LiteralPath $Installer -PathType Leaf)) {
            Write-Host "ERROR: Please provide a valid -Installer path." -ForegroundColor Red
            exit 1
        }

        $appName = if ($Name) { $Name } else { [System.IO.Path]::GetFileNameWithoutExtension($Installer) }
        $startedAt = Get-Date

        Write-Host "[1/4] Taking BEFORE snapshot..." -ForegroundColor Cyan
        $before = New-InstallSnapshot -Config $config -SkipFileSystem:$SkipSnapshot

        Write-Host "[2/4] Starting real-time watcher..." -ForegroundColor Cyan
        $watcher = Start-InstallWatcher -Config $config -Backend $Backend
        Write-Host "      Backend: $($watcher.Backend)" -ForegroundColor Gray

        Write-Host "[3/4] Launching installer: $Installer" -ForegroundColor Green
        $allEvents = New-Object System.Collections.Generic.List[object]

        $procParams = @{ FilePath = $Installer; PassThru = $true }
        if ($Arguments) { $procParams['ArgumentList'] = $Arguments }
        $proc = Start-Process @procParams

        while (-not $proc.HasExited) {
            Start-Sleep -Milliseconds 500
            $batch = Read-WatcherEvents -WatcherState $watcher
            foreach ($ev in $batch) {
                $allEvents.Add($ev)
                $tag = if ($ev.Process) { "[$($ev.Process)] " } else { "" }
                Write-Host "  + $tag$($ev.Path)" -ForegroundColor DarkGray
            }
        }

        # Wait briefly for any trailing background writes after installer exits
        Start-Sleep -Seconds 2
        $remaining = Stop-InstallWatcher -WatcherState $watcher
        foreach ($ev in $remaining) { $allEvents.Add($ev) }

        $finishedAt = Get-Date
        Write-Host "[4/4] Taking AFTER snapshot & computing diff..." -ForegroundColor Cyan
        $after = New-InstallSnapshot -Config $config -SkipFileSystem:$SkipSnapshot
        $diff = Compare-InstallSnapshots -Before $before -After $after

        $saved = Save-InstallManifest `
            -Config $config `
            -SessionName $appName `
            -InstallerPath $Installer `
            -Backend $watcher.Backend `
            -StartedAt $startedAt `
            -FinishedAt $finishedAt `
            -Diff $diff `
            -LiveEvents $allEvents.ToArray()

        Write-Host "`nSession saved: $($saved.SessionId)" -ForegroundColor Green
        Write-Host "  Files created     : $($saved.Manifest.summary.createdFilesCount)"
        Write-Host "  Shortcuts created : $($saved.Manifest.summary.createdShortcutsCount)"
        Write-Host "  Registry keys     : $($saved.Manifest.summary.createdRegistryKeys)"
        Write-Host "  Registry values   : $($saved.Manifest.summary.createdRegistryValues)"
        Write-Host "  Report            : $($saved.SummaryPath)" -ForegroundColor Gray
    }

    'watch' {
        $appName = if ($Name) { $Name } else { 'ManualSession' }
        $startedAt = Get-Date

        Write-Host "[1/3] Taking BEFORE snapshot..." -ForegroundColor Cyan
        $before = New-InstallSnapshot -Config $config -SkipFileSystem:$SkipSnapshot

        Write-Host "[2/3] Starting real-time watcher..." -ForegroundColor Cyan
        $watcher = Start-InstallWatcher -Config $config -Backend $Backend
        Write-Host "      Backend: $($watcher.Backend)" -ForegroundColor Gray
        Write-Host "Watching for changes. Run your installer now, then press [Q] to finish..." -ForegroundColor Green

        $allEvents = New-Object System.Collections.Generic.List[object]
        try {
            while ($true) {
                if ([Console]::KeyAvailable) {
                    $key = [Console]::ReadKey($true)
                    if ($key.Key -eq [ConsoleKey]::Q) { break }
                }
                $batch = Read-WatcherEvents -WatcherState $watcher
                foreach ($ev in $batch) {
                    $allEvents.Add($ev)
                    $tag = if ($ev.Process) { "[$($ev.Process)] " } else { "" }
                    Write-Host "  + $tag$($ev.Path)" -ForegroundColor DarkGray
                }
                Start-Sleep -Milliseconds 300
            }
        } finally {
            $remaining = Stop-InstallWatcher -WatcherState $watcher
            foreach ($ev in $remaining) { $allEvents.Add($ev) }
        }

        $finishedAt = Get-Date
        Write-Host "`n[3/3] Taking AFTER snapshot & computing diff..." -ForegroundColor Cyan
        $after = New-InstallSnapshot -Config $config -SkipFileSystem:$SkipSnapshot
        $diff = Compare-InstallSnapshots -Before $before -After $after

        $saved = Save-InstallManifest `
            -Config $config `
            -SessionName $appName `
            -InstallerPath $null `
            -Backend $watcher.Backend `
            -StartedAt $startedAt `
            -FinishedAt $finishedAt `
            -Diff $diff `
            -LiveEvents $allEvents.ToArray()

        Write-Host "`nSession saved: $($saved.SessionId)" -ForegroundColor Green
        Write-Host "  Files created     : $($saved.Manifest.summary.createdFilesCount)"
        Write-Host "  Shortcuts created : $($saved.Manifest.summary.createdShortcutsCount)"
        Write-Host "  Registry keys     : $($saved.Manifest.summary.createdRegistryKeys)"
        Write-Host "  Registry values   : $($saved.Manifest.summary.createdRegistryValues)"
        Write-Host "  Report            : $($saved.SummaryPath)" -ForegroundColor Gray
    }

    'list' {
        $sessions = Get-InstallSessions -Config $config
        if ($sessions.Count -eq 0) {
            Write-Host "No install sessions recorded yet." -ForegroundColor Yellow
            Write-Host "Sessions folder: $($config.SessionsDir)" -ForegroundColor Gray
            break
        }

        $sessions | Select-Object `
            SessionId,
            Name,
            @{ Name = 'Files'; Expression = { $_.FilesCount } },
            @{ Name = 'Reg'; Expression = { $_.RegCount } },
            @{ Name = 'SizeMB'; Expression = { [math]::Round($_.TotalBytes / 1MB, 2) } },
            @{ Name = 'Cleaned'; Expression = { if ($_.CleanedAt) { 'Yes' } else { 'No' } } } |
            Format-Table -AutoSize
    }

    'show' {
        if (-not $Session) {
            Write-Host "ERROR: Please specify -Session <SessionId>." -ForegroundColor Red
            exit 1
        }
        $m = Get-InstallManifest -Config $config -SessionId $Session
        $txtPath = Join-Path (Join-Path $config.SessionsDir $Session) 'summary.txt'
        if (Test-Path -LiteralPath $txtPath) {
            Get-Content -LiteralPath $txtPath -Encoding UTF8 | Write-Host
        } else {
            $m | ConvertTo-Json -Depth 6 | Write-Host
        }
    }

    'clean' {
        if (-not $Session) {
            Write-Host "ERROR: Please specify -Session <SessionId>." -ForegroundColor Red
            exit 1
        }

        if ($DryRun) {
            $res = Invoke-SessionClean -Config $config -SessionId $Session -DryRun -Permanent:$Permanent
            Write-Host "`n[DRY RUN] Would remove for '$Session':" -ForegroundColor Yellow
            Write-Host "  Files           : $($res.FilesRemoved)"
            Write-Host "  Shortcuts       : $($res.ShortcutsRemoved)"
            Write-Host "  Empty Dirs      : $($res.DirsRemoved)"
            Write-Host "  Registry Keys   : $($res.RegistryKeysRemoved)"
            Write-Host "  Registry Values : $($res.RegistryValuesRemoved)"
            if ($res.SkippedProtected.Count -gt 0) {
                Write-Host "  Protected (skip): $($res.SkippedProtected.Count)" -ForegroundColor Cyan
            }
            break
        }

        if (-not $Force) {
            $preview = Invoke-SessionClean -Config $config -SessionId $Session -DryRun -Permanent:$Permanent
            Write-Host "`nAbout to clean session '$Session':" -ForegroundColor Yellow
            Write-Host "  Files: $($preview.FilesRemoved), Shortcuts: $($preview.ShortcutsRemoved), Dirs: $($preview.DirsRemoved), RegKeys: $($preview.RegistryKeysRemoved), RegValues: $($preview.RegistryValuesRemoved)"
            $modeLabel = if ($Permanent) { "PERMANENTLY DELETE" } else { "Move to Recycle Bin" }
            $ans = Read-Host "Mode: $modeLabel. Continue? (y/N)"
            if ($ans -notin @('y', 'Y', 'yes', 'YES')) {
                Write-Host "Cancelled." -ForegroundColor Gray
                break
            }
        }

        $res = Invoke-SessionClean -Config $config -SessionId $Session -Permanent:$Permanent
        Write-Host "`nCleanup complete for '$Session':" -ForegroundColor Green
        Write-Host "  Files removed     : $($res.FilesRemoved)"
        Write-Host "  Shortcuts removed : $($res.ShortcutsRemoved)"
        Write-Host "  Dirs removed      : $($res.DirsRemoved)"
        Write-Host "  Reg keys removed  : $($res.RegistryKeysRemoved)"
        Write-Host "  Reg vals removed  : $($res.RegistryValuesRemoved)"
        if ($res.BackupFiles.Count -gt 0) {
            Write-Host "  Registry backups  : $($res.BackupFiles.Count) saved in session backups\" -ForegroundColor Cyan
        }
        if ($res.Errors.Count -gt 0) {
            Write-Host "  Errors ($($res.Errors.Count)):" -ForegroundColor Red
            foreach ($err in $res.Errors) { Write-Host "    - $err" -ForegroundColor Red }
        }
    }

    'audit' {
        if ($Status -or (-not $Enable -and -not $Disable)) {
            $out = & auditpol /get /subcategory:"File System" 2>&1 | Out-String
            Write-Host $out
            break
        }
        if (-not (Test-IsAdministrator)) {
            Write-Host "ERROR: Enabling or disabling Windows Security Auditing requires Administrator privileges." -ForegroundColor Red
            exit 1
        }
        if ($Enable) {
            & auditpol /set /subcategory:"File System" /success:enable /failure:enable
            foreach ($p in $config.WatchPaths) {
                if (-not (Test-Path -LiteralPath $p)) { continue }
                try {
                    $acl = Get-Acl -Path $p -Audit
                    $rule = New-Object System.Security.AccessControl.FileSystemAuditRule(
                        'Everyone',
                        [System.Security.AccessControl.FileSystemRights]::CreateFiles,
                        ([System.Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [System.Security.AccessControl.InheritanceFlags]::ObjectInherit),
                        [System.Security.AccessControl.PropagationFlags]::None,
                        [System.Security.AccessControl.AuditFlags]::Success
                    )
                    $acl.AddAuditRule($rule)
                    Set-Acl -Path $p -AclObject $acl -ErrorAction Stop
                    Write-Host "SACL enabled on: $p" -ForegroundColor Green
                } catch {
                    Write-Host "WARN: Could not set SACL on $p - $_" -ForegroundColor Yellow
                }
            }
        } elseif ($Disable) {
            & auditpol /set /subcategory:"File System" /success:disable /failure:disable
            Write-Host "File System auditing disabled." -ForegroundColor Yellow
        }
    }
}
