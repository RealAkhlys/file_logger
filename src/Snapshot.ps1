# Snapshot.ps1 - Fast filesystem, shortcut, and registry snapshot & diff engine

function Test-ShouldExcludePath {
    param(
        [string]$Path,
        [string[]]$ExcludeFragments,
        [string[]]$ExcludeExtensions
    )

    foreach ($frag in $ExcludeFragments) {
        if ($frag -and $Path.IndexOf($frag, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
            return $true
        }
    }

    if ($ExcludeExtensions -and $ExcludeExtensions.Count -gt 0) {
        $ext = [System.IO.Path]::GetExtension($Path)
        if ($ext) {
            foreach ($exExt in $ExcludeExtensions) {
                if ($ext.Equals($exExt, [System.StringComparison]::OrdinalIgnoreCase)) {
                    return $true
                }
            }
        }
    }

    return $false
}

function Get-FileSystemSnapshot {
    param(
        [Parameter(Mandatory)]
        [string[]]$Roots,
        [string[]]$ExcludeFragments = @(),
        [string[]]$ExcludeExtensions = @()
    )

    $files = New-Object 'System.Collections.Generic.Dictionary[string, object]' ([System.StringComparer]::OrdinalIgnoreCase)
    $dirs  = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $stack = New-Object 'System.Collections.Generic.Stack[string]'

    foreach ($r in $Roots) {
        if ($r -and (Test-Path -LiteralPath $r -PathType Container)) {
            $stack.Push($r.TrimEnd('\'))
        }
    }

    while ($stack.Count -gt 0) {
        $current = $stack.Pop()

        # Skip excluded directory subtrees before enumerating
        $dirCheck = $current + '\'
        if (Test-ShouldExcludePath -Path $dirCheck -ExcludeFragments $ExcludeFragments -ExcludeExtensions @()) {
            continue
        }

        [void]$dirs.Add($current)

        try {
            $subDirs = [System.IO.Directory]::GetDirectories($current)
            foreach ($sd in $subDirs) {
                # Skip reparse points / junctions to avoid cycles
                try {
                    $attr = [System.IO.File]::GetAttributes($sd)
                    if (($attr -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
                } catch { continue }

                $stack.Push($sd)
            }
        } catch {
            # Ignore inaccessible system directories
        }

        try {
            $dirFiles = [System.IO.Directory]::GetFiles($current)
            foreach ($f in $dirFiles) {
                if (Test-ShouldExcludePath -Path $f -ExcludeFragments $ExcludeFragments -ExcludeExtensions $ExcludeExtensions) {
                    continue
                }
                try {
                    $fi = New-Object System.IO.FileInfo($f)
                    $files[$f] = @{
                        Size           = $fi.Length
                        LastWriteTicks = $fi.LastWriteTimeUtc.Ticks
                    }
                } catch {}
            }
        } catch {
            # Ignore inaccessible files
        }
    }

    return [PSCustomObject]@{
        Files       = $files
        Directories = $dirs
    }
}

function Get-ShortcutSnapshot {
    param(
        [string[]]$ShortcutRoots
    )

    $shortcuts = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($root in $ShortcutRoots) {
        if (-not $root -or -not (Test-Path -LiteralPath $root -PathType Container)) { continue }
        try {
            $items = Get-ChildItem -LiteralPath $root -Recurse -File -Include '*.lnk', '*.url' -ErrorAction SilentlyContinue
            foreach ($item in $items) {
                [void]$shortcuts.Add($item.FullName)
            }
        } catch {}
    }
    return $shortcuts
}

function Get-RegistrySnapshot {
    param(
        [string[]]$WatchKeys
    )

    $subkeys = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $values  = New-Object 'System.Collections.Generic.Dictionary[string, string]' ([System.StringComparer]::OrdinalIgnoreCase)

    foreach ($keyPath in $WatchKeys) {
        if (-not (Test-Path -LiteralPath $keyPath)) { continue }

        # Record immediate child subkeys
        try {
            $children = Get-ChildItem -LiteralPath $keyPath -ErrorAction SilentlyContinue
            foreach ($child in $children) {
                [void]$subkeys.Add($child.PSPath -replace '^Microsoft\.PowerShell\.Core\\Registry::HKEY_LOCAL_MACHINE\\', 'HKLM:\' -replace '^Microsoft\.PowerShell\.Core\\Registry::HKEY_CURRENT_USER\\', 'HKCU:\')
            }
        } catch {}

        # Record values for Run / RunOnce keys
        if ($keyPath -match '\\Run(Once)?$') {
            try {
                $props = Get-ItemProperty -LiteralPath $keyPath -ErrorAction SilentlyContinue
                if ($props) {
                    foreach ($p in $props.PSObject.Properties) {
                        if ($p.Name -in @('PSPath', 'PSParentPath', 'PSChildName', 'PSDrive', 'PSProvider')) { continue }
                        $values["$keyPath|$($p.Name)"] = [string]$p.Value
                    }
                }
            } catch {}
        }
    }

    return [PSCustomObject]@{
        Subkeys = $subkeys
        Values  = $values
    }
}

function New-InstallSnapshot {
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Config,
        [switch]$SkipFileSystem
    )

    $fs = if ($SkipFileSystem) {
        [PSCustomObject]@{
            Files       = New-Object 'System.Collections.Generic.Dictionary[string, object]' ([System.StringComparer]::OrdinalIgnoreCase)
            Directories = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        }
    } else {
        Get-FileSystemSnapshot `
            -Roots $Config.WatchPaths `
            -ExcludeFragments $Config.ExcludePathFragments `
            -ExcludeExtensions $Config.ExcludeExtensions
    }

    $shortcuts = Get-ShortcutSnapshot -ShortcutRoots $Config.ShortcutPaths
    $registry  = Get-RegistrySnapshot -WatchKeys $Config.RegistryWatchKeys

    return [PSCustomObject]@{
        Timestamp  = (Get-Date).ToString('o')
        FileSystem = $fs
        Shortcuts  = $shortcuts
        Registry   = $registry
    }
}

function Compare-InstallSnapshots {
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Before,
        [Parameter(Mandatory)]
        [PSCustomObject]$After
    )

    $createdFiles  = New-Object System.Collections.Generic.List[object]
    $modifiedFiles = New-Object System.Collections.Generic.List[object]

    foreach ($kvp in $After.FileSystem.Files.GetEnumerator()) {
        $path = $kvp.Key
        $info = $kvp.Value
        if (-not $Before.FileSystem.Files.ContainsKey($path)) {
            $createdFiles.Add([PSCustomObject]@{
                Path    = $path
                Size    = [long]$info.Size
                Process = $null
            })
        } else {
            $prev = $Before.FileSystem.Files[$path]
            if ($prev.Size -ne $info.Size -or $prev.LastWriteTicks -ne $info.LastWriteTicks) {
                $modifiedFiles.Add([PSCustomObject]@{
                    Path     = $path
                    OldSize  = [long]$prev.Size
                    NewSize  = [long]$info.Size
                })
            }
        }
    }

    $createdDirs = New-Object System.Collections.Generic.List[string]
    foreach ($d in $After.FileSystem.Directories) {
        if (-not $Before.FileSystem.Directories.Contains($d)) {
            $createdDirs.Add($d)
        }
    }

    $createdShortcuts = New-Object System.Collections.Generic.List[string]
    foreach ($s in $After.Shortcuts) {
        if (-not $Before.Shortcuts.Contains($s)) {
            $createdShortcuts.Add($s)
        }
    }

    $createdRegKeys = New-Object System.Collections.Generic.List[string]
    foreach ($rk in $After.Registry.Subkeys) {
        if (-not $Before.Registry.Subkeys.Contains($rk)) {
            $createdRegKeys.Add($rk)
        }
    }

    $createdRegValues = New-Object System.Collections.Generic.List[object]
    foreach ($rv in $After.Registry.Values.GetEnumerator()) {
        $k = $rv.Key
        $v = $rv.Value
        if ((-not $Before.Registry.Values.ContainsKey($k)) -or ($Before.Registry.Values[$k] -ne $v)) {
            $parts = $k -split '\|', 2
            $createdRegValues.Add([PSCustomObject]@{
                KeyPath   = $parts[0]
                ValueName = $parts[1]
                ValueData = $v
            })
        }
    }

    return [PSCustomObject]@{
        CreatedFiles          = $createdFiles.ToArray()
        ModifiedFiles         = $modifiedFiles.ToArray()
        CreatedDirectories    = $createdDirs.ToArray()
        CreatedShortcuts      = $createdShortcuts.ToArray()
        CreatedRegistryKeys   = $createdRegKeys.ToArray()
        CreatedRegistryValues = $createdRegValues.ToArray()
    }
}
