# Run-Tests.ps1 - Self-contained test suite for InstallTrace

$ErrorActionPreference = 'Stop'

$rootDir = Split-Path -Parent $PSScriptRoot
$srcDir  = Join-Path $rootDir 'src'

. (Join-Path $srcDir 'Config.ps1')
. (Join-Path $srcDir 'Safety.ps1')
. (Join-Path $srcDir 'Snapshot.ps1')
. (Join-Path $srcDir 'Watcher.ps1')
. (Join-Path $srcDir 'Manifest.ps1')
. (Join-Path $srcDir 'Cleaner.ps1')

$script:Passed = 0
$script:Failed = 0

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if ($Condition) {
        Write-Host "  [PASS] $Message" -ForegroundColor Green
        $script:Passed++
    } else {
        Write-Host "  [FAIL] $Message" -ForegroundColor Red
        $script:Failed++
    }
}

Write-Host "`n=== InstallTrace Test Suite ===" -ForegroundColor Cyan

# 1. Config tests
Write-Host "`n[Test Group 1] Configuration" -ForegroundColor Yellow
$cfg = Get-InstallTraceConfig
Assert-True ($null -ne $cfg) "Default config loads successfully"
Assert-True ($cfg.WatchPaths.Count -gt 0) "WatchPaths resolved dynamically ($($cfg.WatchPaths.Count) paths)"
Assert-True ($cfg.SessionsDir -notmatch '%LOCALAPPDATA%') "SessionsDir environment variable expanded"
Assert-True (($cfg.WatchPaths -join ';') -notmatch 'yeni|nginx|Riot Games') "No hardcoded personal paths in WatchPaths"

# 2. Safety guard tests
Write-Host "`n[Test Group 2] Safety Guards" -ForegroundColor Yellow
Assert-True (Test-IsProtectedPath -Path 'C:\') "Blocks drive root C:\"
Assert-True (Test-IsProtectedPath -Path $env:SystemRoot) "Blocks Windows root"
Assert-True (Test-IsProtectedPath -Path ([Environment]::GetFolderPath('System'))) "Blocks System32"
Assert-True (Test-IsProtectedPath -Path $env:ProgramFiles) "Blocks ProgramFiles root"
Assert-True (Test-IsProtectedPath -Path $env:APPDATA) "Blocks APPDATA root"
Assert-True (-not (Test-IsProtectedPath -Path (Join-Path $env:TEMP 'InstallTraceTest\app.exe'))) "Allows non-protected app file path"

Assert-True (Test-IsProtectedRegistryKey -RegistryPath 'HKLM:\SOFTWARE') "Blocks HKLM:\SOFTWARE root"
Assert-True (Test-IsProtectedRegistryKey -RegistryPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run') "Blocks Run root key"
Assert-True (-not (Test-IsProtectedRegistryKey -RegistryPath 'HKCU:\Software\InstallTraceTestApp')) "Allows app-specific registry subkey"

# 3. End-to-end Snapshot -> Diff -> Manifest -> DryRun -> Clean
Write-Host "`n[Test Group 3] Snapshot, Diff, Manifest, and Cleaner" -ForegroundColor Yellow
$testRoot     = Join-Path $env:TEMP ("InstallTrace_Test_" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$watchDir     = Join-Path $testRoot 'WatchTarget'
$sessionsDir  = Join-Path $testRoot 'Sessions'
New-Item -ItemType Directory -Path $watchDir -Force | Out-Null

$testConfig = [PSCustomObject]@{
    Version                         = '1.0.0'
    SessionsDir                     = $sessionsDir
    WatchPaths                      = @($watchDir)
    ShortcutPaths                   = @()
    ExcludePathFragments            = @('\IgnoreMe\', '\Cache\')
    ExcludeExtensions               = @('.tmp')
    ExcludeProcesses                = @()
    RegistryWatchKeys               = @()
    DefaultBackend                  = 'FileSystemWatcher'
    UseRecycleBinByDefault          = $false
    ExportRegistryBackupBeforeClean = $false
}

try {
    $before = New-InstallSnapshot -Config $testConfig

    # Simulate installer creating a folder and 2 files + 1 excluded .tmp file
    $appDir = Join-Path $watchDir 'DemoApp'
    New-Item -ItemType Directory -Path $appDir -Force | Out-Null
    $f1 = Join-Path $appDir 'demo.exe'
    $f2 = Join-Path $appDir 'config.ini'
    $fTmp = Join-Path $watchDir 'ignore.tmp'
    'binary' | Set-Content -LiteralPath $f1 -Encoding UTF8
    'key=1'  | Set-Content -LiteralPath $f2 -Encoding UTF8
    'temp'   | Set-Content -LiteralPath $fTmp -Encoding UTF8

    $after = New-InstallSnapshot -Config $testConfig
    $diff  = Compare-InstallSnapshots -Before $before -After $after

    Assert-True ($diff.CreatedFiles.Count -eq 2) "Diff detected exactly 2 created files (excluded .tmp)"
    Assert-True ($diff.CreatedDirectories.Count -ge 1) "Diff detected created DemoApp directory"

    $saved = Save-InstallManifest `
        -Config $testConfig `
        -SessionName 'DemoApp' `
        -InstallerPath 'C:\fake\setup.exe' `
        -Backend 'FileSystemWatcher' `
        -StartedAt (Get-Date).AddSeconds(-5) `
        -FinishedAt (Get-Date) `
        -Diff $diff

    Assert-True (Test-Path -LiteralPath $saved.ManifestPath) "manifest.json created"
    Assert-True (Test-Path -LiteralPath $saved.SummaryPath) "summary.txt created"

    $listed = Get-InstallSessions -Config $testConfig
    Assert-True ($listed.Count -eq 1 -and $listed[0].Name -eq 'DemoApp') "Get-InstallSessions lists DemoApp"

    # Dry Run
    $dry = Invoke-SessionClean -Config $testConfig -SessionId $saved.SessionId -DryRun -Permanent
    Assert-True ($dry.FilesRemoved -eq 2) "DryRun reports 2 files to remove"
    Assert-True (Test-Path -LiteralPath $f1) "DryRun did not delete files"

    # Actual Clean
    $clean = Invoke-SessionClean -Config $testConfig -SessionId $saved.SessionId -Permanent
    Assert-True ($clean.FilesRemoved -eq 2) "Cleaner removed 2 files"
    Assert-True ($clean.DirsRemoved -ge 1) "Cleaner removed empty DemoApp directory"
    Assert-True (-not (Test-Path -LiteralPath $f1)) "demo.exe removed from disk"

    $updatedManifest = Get-InstallManifest -Config $testConfig -SessionId $saved.SessionId
    Assert-True ($null -ne $updatedManifest.cleanedAt) "Manifest cleanedAt timestamp recorded"
} finally {
    if (Test-Path -LiteralPath $testRoot) {
        Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# 4. CLI smoke test
Write-Host "`n[Test Group 4] CLI Smoke Test" -ForegroundColor Yellow
$cliPath = Join-Path $rootDir 'InstallTrace.ps1'
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $cliPath help | Out-Null
Assert-True ($LASTEXITCODE -eq 0) "InstallTrace.ps1 help exited with code 0"

Write-Host "`n=== Results: $script:Passed Passed, $script:Failed Failed ===" -ForegroundColor Cyan
if ($script:Failed -gt 0) { exit 1 }
