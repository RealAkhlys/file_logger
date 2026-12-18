# Watcher.ps1 - Multi-backend real-time file creation watcher (FileSystemWatcher, SecurityAudit 4663, Sysmon 11)

function Resolve-WatcherBackend {
    param(
        [string]$Requested = 'Auto'
    )

    if ($Requested -ne 'Auto') {
        return $Requested
    }

    # Check if Sysmon service is running
    try {
        $sysmonSvc = Get-Service -Name 'Sysmon64' -ErrorAction SilentlyContinue
        if (-not $sysmonSvc) { $sysmonSvc = Get-Service -Name 'Sysmon' -ErrorAction SilentlyContinue }
        if ($sysmonSvc -and $sysmonSvc.Status -eq 'Running') {
            return 'Sysmon'
        }
    } catch {}

    # Check if Security Audit File System is enabled and we are Admin
    try {
        if (Test-IsAdministrator) {
            $auditOut = & auditpol /get /subcategory:"File System" 2>$null | Out-String
            if ($auditOut -match 'Success') {
                return 'SecurityAudit'
            }
        }
    } catch {}

    return 'FileSystemWatcher'
}

function Start-InstallWatcher {
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$Config,
        [string]$Backend = 'Auto',
        [scriptblock]$OnEvent
    )

    $resolved = Resolve-WatcherBackend -Requested $Backend
    $eventsQueue = [System.Collections.Concurrent.ConcurrentQueue[object]]::new()
    $state = [PSCustomObject]@{
        Backend     = $resolved
        Watchers    = New-Object System.Collections.Generic.List[object]
        Subscribers = New-Object System.Collections.Generic.List[object]
        Queue       = $eventsQueue
        StartTime   = Get-Date
        OnEvent     = $OnEvent
    }

    if ($resolved -eq 'FileSystemWatcher') {
        $allPaths = @($Config.WatchPaths) + @($Config.ShortcutPaths) | Select-Object -Unique
        foreach ($path in $allPaths) {
            if (-not $path -or -not (Test-Path -LiteralPath $path -PathType Container)) { continue }
            try {
                $fsw = New-Object System.IO.FileSystemWatcher
                $fsw.Path = $path
                $fsw.IncludeSubdirectories = $true
                $fsw.InternalBufferSize = 65536
                $fsw.NotifyFilter = [System.IO.NotifyFilters]::FileName -bor [System.IO.NotifyFilters]::DirectoryName

                $msgData = @{
                    Queue      = $eventsQueue
                    Excludes   = $Config.ExcludePathFragments
                    ExcludeExt = $Config.ExcludeExtensions
                }

                $sub = Register-ObjectEvent -InputObject $fsw -EventName 'Created' -MessageData $msgData -Action {
                    $fullPath = $Event.SourceEventArgs.FullPath
                    $md = $Event.MessageData

                    foreach ($frag in $md.Excludes) {
                        if ($frag -and $fullPath.IndexOf($frag, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
                            return
                        }
                    }
                    $ext = [System.IO.Path]::GetExtension($fullPath)
                    if ($ext -and ($md.ExcludeExt -contains $ext.ToLowerInvariant())) {
                        return
                    }

                    $entry = [PSCustomObject]@{
                        Time    = (Get-Date).ToString('o')
                        Path    = $fullPath
                        Process = $null
                    }
                    $md.Queue.Enqueue($entry)
                }

                $fsw.EnableRaisingEvents = $true
                $state.Watchers.Add($fsw)
                $state.Subscribers.Add($sub)
            } catch {
                # Skip paths we cannot watch (e.g. permission denied)
            }
        }
    }
    elseif ($resolved -eq 'Sysmon') {
        $query = New-Object System.Diagnostics.Eventing.Reader.EventLogQuery(
            'Microsoft-Windows-Sysmon/Operational',
            [System.Diagnostics.Eventing.Reader.PathType]::LogName,
            '*[System[(EventID=11)]]'
        )
        $elw = New-Object System.Diagnostics.Eventing.Reader.EventLogWatcher($query)
        $msgData = @{
            Queue      = $eventsQueue
            Excludes   = $Config.ExcludePathFragments
            ExcludeExt = $Config.ExcludeExtensions
            ExclProc   = $Config.ExcludeProcesses
        }
        $sub = Register-ObjectEvent -InputObject $elw -EventName 'EventRecordWritten' -MessageData $msgData -Action {
            $rec = $Event.SourceEventArgs.EventRecord
            if (-not $rec) { return }
            $xml = [xml]$rec.ToXml()
            $data = @{}
            foreach ($d in $xml.Event.EventData.Data) { $data[$d.Name] = $d.'#text' }

            $target = $data['TargetFilename']
            $img    = $data['Image']
            if (-not $target) { return }

            $md = $Event.MessageData
            foreach ($frag in $md.Excludes) {
                if ($frag -and $target.IndexOf($frag, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) { return }
            }
            $ext = [System.IO.Path]::GetExtension($target)
            if ($ext -and ($md.ExcludeExt -contains $ext.ToLowerInvariant())) { return }

            $procName = if ($img) { [System.IO.Path]::GetFileNameWithoutExtension($img) } else { 'unknown' }
            if ($md.ExclProc -contains $procName) { return }

            $entry = [PSCustomObject]@{
                Time    = (Get-Date).ToString('o')
                Path    = $target
                Process = $procName
            }
            $md.Queue.Enqueue($entry)
        }
        $elw.Enabled = $true
        $state.Watchers.Add($elw)
        $state.Subscribers.Add($sub)
    }

    return $state
}

function Read-WatcherEvents {
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$WatcherState
    )

    $batch = New-Object System.Collections.Generic.List[object]
    $item = $null
    while ($WatcherState.Queue.TryDequeue([ref]$item)) {
        $batch.Add($item)
    }

    # For SecurityAudit backend, query Event ID 4663 since StartTime
    if ($WatcherState.Backend -eq 'SecurityAudit') {
        $since = $WatcherState.StartTime
        $WatcherState.StartTime = Get-Date
        try {
            $events = Get-WinEvent -FilterHashtable @{ LogName = 'Security'; Id = 4663; StartTime = $since } -MaxEvents 2000 -ErrorAction SilentlyContinue
            foreach ($evt in $events) {
                $xml = [xml]$evt.ToXml()
                $fields = @{}
                foreach ($d in $xml.Event.EventData.Data) { $fields[$d.Name] = $d.'#text' }
                if ($fields['Accesses'] -notmatch 'WriteData|AddFile') { continue }
                $obj = $fields['ObjectName']
                if (-not $obj) { continue }
                $proc = if ($fields['ProcessName']) { [System.IO.Path]::GetFileNameWithoutExtension($fields['ProcessName']) } else { $null }
                $batch.Add([PSCustomObject]@{
                    Time    = $evt.TimeCreated.ToString('o')
                    Path    = $obj
                    Process = $proc
                })
            }
        } catch {}
    }

    return $batch.ToArray()
}

function Stop-InstallWatcher {
    param(
        [Parameter(Mandatory)]
        [PSCustomObject]$WatcherState
    )

    $remaining = Read-WatcherEvents -WatcherState $WatcherState

    foreach ($w in $WatcherState.Watchers) {
        try {
            if ($w -is [System.IO.FileSystemWatcher]) {
                $w.EnableRaisingEvents = $false
            } else {
                $w.Enabled = $false
            }
            $w.Dispose()
        } catch {}
    }

    foreach ($sub in $WatcherState.Subscribers) {
        try {
            Unregister-Event -SubscriptionId $sub.Id -Force -ErrorAction SilentlyContinue
        } catch {}
    }

    return $remaining
}
