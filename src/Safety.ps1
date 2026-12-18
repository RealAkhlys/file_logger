# Safety.ps1 - Path/Registry protection guards, Recycle Bin deletion, and .reg backup

Add-Type -AssemblyName Microsoft.VisualBasic -ErrorAction SilentlyContinue

function Test-IsAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-ProtectedSystemPaths {
    $candidates = @(
        [Environment]::GetFolderPath('Windows'),
        [Environment]::GetFolderPath('System'),
        [Environment]::GetFolderPath('SystemX86'),
        [Environment]::GetFolderPath('ProgramFiles'),
        [Environment]::GetFolderPath('ProgramFilesX86'),
        [Environment]::GetFolderPath('CommonApplicationData'),
        [Environment]::GetFolderPath('UserProfile'),
        [Environment]::GetFolderPath('ApplicationData'),
        [Environment]::GetFolderPath('LocalApplicationData'),
        [Environment]::GetFolderPath('Desktop'),
        [Environment]::GetFolderPath('CommonDesktopDirectory'),
        [Environment]::GetFolderPath('StartMenu'),
        [Environment]::GetFolderPath('CommonStartMenu'),
        [Environment]::GetFolderPath('Programs'),
        [Environment]::GetFolderPath('CommonPrograms')
    )

    $protected = New-Object System.Collections.Generic.HashSet[string]([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($c in $candidates) {
        if (-not [string]::IsNullOrWhiteSpace($c)) {
            [void]$protected.Add($c.TrimEnd('\'))
        }
    }
    return $protected
}

function Test-IsProtectedPath {
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    if ([string]::IsNullOrWhiteSpace($Path)) { return $true }

    try {
        $full = [System.IO.Path]::GetFullPath($Path).TrimEnd('\')
    } catch {
        return $true
    }

    # Drive root like C: or C:\
    if ($full -match '^[A-Za-z]:$') { return $true }

    $protected = Get-ProtectedSystemPaths
    if ($protected.Contains($full)) { return $true }

    # Never allow deleting anything directly inside Windows\System32 or Windows\SysWOW64
    # unless explicitly overridden, or top-level Windows directory
    $winDir = [Environment]::GetFolderPath('Windows').TrimEnd('\')
    if ($full.Equals($winDir, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }

    $sys32 = [Environment]::GetFolderPath('System').TrimEnd('\')
    if ($full.Equals($sys32, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }

    return $false
}

function Test-IsProtectedRegistryKey {
    param(
        [Parameter(Mandatory)]
        [string]$RegistryPath
    )

    if ([string]::IsNullOrWhiteSpace($RegistryPath)) { return $true }

    $norm = $RegistryPath.TrimEnd('\')
    $protectedKeys = @(
        'HKLM:',
        'HKCU:',
        'HKCR:',
        'HKU:',
        'HKLM:\SOFTWARE',
        'HKLM:\SOFTWARE\WOW6432Node',
        'HKLM:\SOFTWARE\Microsoft',
        'HKLM:\SOFTWARE\Microsoft\Windows',
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion',
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall',
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run',
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce',
        'HKCU:\Software',
        'HKCU:\Software\Microsoft',
        'HKCU:\Software\Microsoft\Windows',
        'HKCU:\Software\Microsoft\Windows\CurrentVersion',
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall',
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run',
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce'
    )

    foreach ($pk in $protectedKeys) {
        if ($norm.Equals($pk, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
    }
    return $false
}

function Invoke-SafeDeleteFile {
    param(
        [Parameter(Mandatory)]
        [string]$Path,
        [switch]$Permanent
    )

    if (Test-IsProtectedPath -Path $Path) {
        throw "Refused to delete protected system path: $Path"
    }

    if (-not (Test-Path -LiteralPath $Path)) {
        return $false
    }

    if ($Permanent) {
        Remove-Item -LiteralPath $Path -Force -ErrorAction Stop
    } else {
        [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile(
            $Path,
            [Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs,
            [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin
        )
    }
    return $true
}

function Invoke-SafeDeleteEmptyDirectory {
    param(
        [Parameter(Mandatory)]
        [string]$Path,
        [switch]$Permanent
    )

    if (Test-IsProtectedPath -Path $Path) {
        return $false
    }

    if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
        return $false
    }

    $entries = [System.IO.Directory]::GetFileSystemEntries($Path)
    if ($entries.Count -gt 0) {
        return $false
    }

    if ($Permanent) {
        Remove-Item -LiteralPath $Path -Force -ErrorAction Stop
    } else {
        [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory(
            $Path,
            [Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs,
            [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin
        )
    }
    return $true
}

function ConvertTo-RegExePath {
    param([string]$PsRegistryPath)
    $p = $PsRegistryPath -replace '^HKLM:\\', 'HKLM\'
    $p = $p -replace '^HKCU:\\', 'HKCU\'
    $p = $p -replace '^HKCR:\\', 'HKCR\'
    $p = $p -replace '^HKU:\\', 'HKU\'
    return $p
}

function Export-RegistryBackup {
    param(
        [Parameter(Mandatory)]
        [string]$RegistryPath,
        [Parameter(Mandatory)]
        [string]$BackupFilePath
    )

    if (-not (Test-Path -LiteralPath $RegistryPath)) {
        return $false
    }

    $backupDir = Split-Path -Parent $BackupFilePath
    if (-not (Test-Path -LiteralPath $backupDir)) {
        New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
    }

    $regExePath = ConvertTo-RegExePath -PsRegistryPath $RegistryPath
    $proc = Start-Process -FilePath 'reg.exe' -ArgumentList @('export', $regExePath, $BackupFilePath, '/y') -NoNewWindow -Wait -PassThru
    return ($proc.ExitCode -eq 0)
}
