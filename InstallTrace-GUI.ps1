# InstallTrace-GUI.ps1 - Modern WPF Desktop UI for InstallTrace (Zero external dependencies)

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Windows.Forms

$srcDir = Join-Path $PSScriptRoot 'src'
. (Join-Path $srcDir 'Config.ps1')
. (Join-Path $srcDir 'Safety.ps1')
. (Join-Path $srcDir 'Snapshot.ps1')
. (Join-Path $srcDir 'Watcher.ps1')
. (Join-Path $srcDir 'Manifest.ps1')
. (Join-Path $srcDir 'Cleaner.ps1')

$script:Config = Get-InstallTraceConfig
$script:IsTracking = $false
$script:BeforeSnapshot = $null
$script:WatcherState = $null
$script:StartedAt = $null
$script:LiveEvents = New-Object System.Collections.Generic.List[object]
$script:TrackedProc = $null

[xml]$xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="InstallTrace — Windows Installer Monitor &amp; Safe Cleaner"
        Height="700" Width="1020" MinHeight="600" MinWidth="860"
        WindowStartupLocation="CenterScreen"
        Background="#0F172A" Foreground="#E2E8F0" FontFamily="Segoe UI">
    <Window.Resources>
        <Style TargetType="Button">
            <Setter Property="Background" Value="#2563EB"/>
            <Setter Property="Foreground" Value="#FFFFFF"/>
            <Setter Property="Padding" Value="14,7"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border Background="{TemplateBinding Background}" CornerRadius="6" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter Property="Opacity" Value="0.9"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter Property="Opacity" Value="0.45"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style TargetType="TextBox">
            <Setter Property="Background" Value="#1E293B"/>
            <Setter Property="Foreground" Value="#F8FAFC"/>
            <Setter Property="BorderBrush" Value="#334155"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Padding" Value="8,6"/>
            <Setter Property="CaretBrush" Value="#38BDF8"/>
        </Style>
        <Style TargetType="ComboBox">
            <Setter Property="Background" Value="#1E293B"/>
            <Setter Property="Foreground" Value="#0F172A"/>
            <Setter Property="Padding" Value="8,5"/>
        </Style>
    </Window.Resources>

    <Grid Margin="16">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <!-- Header -->
        <DockPanel Grid.Row="0" Margin="0,0,0,12">
            <StackPanel Orientation="Vertical" DockPanel.Dock="Left">
                <TextBlock Text="InstallTrace" FontSize="22" FontWeight="Bold" Foreground="#38BDF8"/>
                <TextBlock Text="Monitor what installers add to your PC and clean leftovers safely" FontSize="12" Foreground="#94A3B8"/>
            </StackPanel>
            <StackPanel Orientation="Horizontal" DockPanel.Dock="Right" HorizontalAlignment="Right" VerticalAlignment="Center">
                <Border Background="#1E293B" CornerRadius="6" Padding="10,5" Margin="0,0,8,0">
                    <TextBlock x:Name="TxtAdminBadge" Text="Standard User" FontSize="12" Foreground="#FBBF24"/>
                </Border>
                <Button x:Name="BtnOpenSessionsDir" Content="Open Sessions Folder" Background="#334155"/>
            </StackPanel>
        </DockPanel>

        <!-- Main Tabs -->
        <TabControl x:Name="MainTabs" Grid.Row="1" Background="#1E293B" BorderBrush="#334155" Foreground="#E2E8F0">
            <!-- Tab 1: Track Installer -->
            <TabItem Header="  Track Installer  " Padding="12,8" FontSize="13">
                <Grid Margin="16">
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                    </Grid.RowDefinitions>

                    <Border Grid.Row="0" Background="#0F172A" CornerRadius="8" Padding="14" Margin="0,0,0,12">
                        <Grid>
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="130"/>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="Auto"/>
                            </Grid.ColumnDefinitions>
                            <Grid.RowDefinitions>
                                <RowDefinition Height="Auto"/>
                                <RowDefinition Height="Auto"/>
                                <RowDefinition Height="Auto"/>
                                <RowDefinition Height="Auto"/>
                            </Grid.RowDefinitions>

                            <TextBlock Grid.Row="0" Grid.Column="0" Text="Session Name:" VerticalAlignment="Center" Margin="0,0,0,10"/>
                            <TextBox x:Name="TxtSessionName" Grid.Row="0" Grid.Column="1" Grid.ColumnSpan="2" Margin="0,0,0,10" Text="MyApp"/>

                            <TextBlock Grid.Row="1" Grid.Column="0" Text="Installer (.exe/.msi):" VerticalAlignment="Center" Margin="0,0,0,10"/>
                            <TextBox x:Name="TxtInstallerPath" Grid.Row="1" Grid.Column="1" Margin="0,0,8,10" ToolTip="Leave blank for Manual Watch mode"/>
                            <Button x:Name="BtnBrowseInstaller" Grid.Row="1" Grid.Column="2" Content="Browse..." Background="#334155" Margin="0,0,0,10"/>

                            <TextBlock Grid.Row="2" Grid.Column="0" Text="Arguments (opt):" VerticalAlignment="Center" Margin="0,0,0,10"/>
                            <TextBox x:Name="TxtInstallerArgs" Grid.Row="2" Grid.Column="1" Grid.ColumnSpan="2" Margin="0,0,0,10"/>

                            <TextBlock Grid.Row="3" Grid.Column="0" Text="Watcher Backend:" VerticalAlignment="Center"/>
                            <StackPanel Grid.Row="3" Grid.Column="1" Grid.ColumnSpan="2" Orientation="Horizontal">
                                <ComboBox x:Name="CmbBackend" Width="180" SelectedIndex="0">
                                    <ComboBoxItem Content="Auto"/>
                                    <ComboBoxItem Content="FileSystemWatcher"/>
                                    <ComboBoxItem Content="SecurityAudit"/>
                                    <ComboBoxItem Content="Sysmon"/>
                                </ComboBox>
                                <CheckBox x:Name="ChkSkipSnapshot" Content="Skip Before/After Snapshot (faster, live-only)" Foreground="#CBD5E1" VerticalAlignment="Center" Margin="16,0,0,0"/>
                            </StackPanel>
                        </Grid>
                    </Border>

                    <StackPanel Grid.Row="1" Orientation="Horizontal" Margin="0,0,0,12">
                        <Button x:Name="BtnStartTrack" Content="Start Tracking" Background="#16A34A" Margin="0,0,10,0"/>
                        <Button x:Name="BtnStopTrack" Content="Stop &amp; Save Session" Background="#DC2626" IsEnabled="False" Margin="0,0,10,0"/>
                        <TextBlock x:Name="TxtTrackStatus" Text="Ready. Choose an installer or leave blank for manual watch." VerticalAlignment="Center" Foreground="#94A3B8"/>
                    </StackPanel>

                    <Grid Grid.Row="2">
                        <Grid.RowDefinitions>
                            <RowDefinition Height="Auto"/>
                            <RowDefinition Height="*"/>
                        </Grid.RowDefinitions>
                        <TextBlock Grid.Row="0" Text="Live File Events:" FontWeight="SemiBold" Margin="0,0,0,6" Foreground="#38BDF8"/>
                        <ListBox x:Name="LstLiveEvents" Grid.Row="1" Background="#0F172A" Foreground="#CBD5E1" BorderBrush="#334155" FontFamily="Consolas" FontSize="12"/>
                    </Grid>
                </Grid>
            </TabItem>

            <!-- Tab 2: Sessions & Cleanup -->
            <TabItem Header="  Recorded Sessions &amp; Cleanup  " Padding="12,8" FontSize="13">
                <Grid Margin="16">
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="320"/>
                        <ColumnDefinition Width="12"/>
                        <ColumnDefinition Width="*"/>
                    </Grid.ColumnDefinitions>

                    <!-- Left: Sessions list -->
                    <Grid Grid.Column="0">
                        <Grid.RowDefinitions>
                            <RowDefinition Height="Auto"/>
                            <RowDefinition Height="*"/>
                        </Grid.RowDefinitions>
                        <DockPanel Grid.Row="0" Margin="0,0,0,8">
                            <TextBlock Text="Sessions" FontWeight="SemiBold" FontSize="14" Foreground="#38BDF8" VerticalAlignment="Center"/>
                            <Button x:Name="BtnRefreshSessions" Content="Refresh" Background="#334155" Padding="10,4" DockPanel.Dock="Right" HorizontalAlignment="Right"/>
                        </DockPanel>
                        <ListBox x:Name="LstSessions" Grid.Row="1" Background="#0F172A" Foreground="#E2E8F0" BorderBrush="#334155" DisplayMemberPath="SessionId"/>
                    </Grid>

                    <!-- Right: Session details & clean actions -->
                    <Grid Grid.Column="2">
                        <Grid.RowDefinitions>
                            <RowDefinition Height="Auto"/>
                            <RowDefinition Height="*"/>
                            <RowDefinition Height="Auto"/>
                        </Grid.RowDefinitions>

                        <Border Grid.Row="0" Background="#0F172A" CornerRadius="6" Padding="12" Margin="0,0,0,10">
                            <TextBlock x:Name="TxtSessionSummary" Text="Select a session to inspect created files, shortcuts, and registry entries." TextWrapping="Wrap" Foreground="#CBD5E1"/>
                        </Border>

                        <ListBox x:Name="LstSessionItems" Grid.Row="1" Background="#0F172A" Foreground="#CBD5E1" BorderBrush="#334155" FontFamily="Consolas" FontSize="12" Margin="0,0,0,10"/>

                        <StackPanel Grid.Row="2" Orientation="Horizontal">
                            <Button x:Name="BtnOpenReport" Content="Open Report (.txt)" Background="#334155" Margin="0,0,8,0" IsEnabled="False"/>
                            <Button x:Name="BtnDryRunClean" Content="Preview Cleanup (Dry Run)" Background="#D97706" Margin="0,0,8,0" IsEnabled="False"/>
                            <Button x:Name="BtnCleanSession" Content="Clean to Recycle Bin" Background="#DC2626" IsEnabled="False"/>
                        </StackPanel>
                    </Grid>
                </Grid>
            </TabItem>
        </TabControl>

        <!-- Footer -->
        <TextBlock x:Name="TxtFooter" Grid.Row="2" Margin="0,10,0,0" FontSize="11" Foreground="#64748B"
                   Text="InstallTrace v1.0 | Recycle Bin &amp; Registry Backup enabled by default"/>
    </Grid>
</Window>
"@

$reader = New-Object System.Xml.XmlNodeReader $xaml
$window = [Windows.Markup.XamlReader]::Load($reader)

# Grab controls
$txtAdminBadge      = $window.FindName('TxtAdminBadge')
$btnOpenSessionsDir = $window.FindName('BtnOpenSessionsDir')
$txtSessionName     = $window.FindName('TxtSessionName')
$txtInstallerPath   = $window.FindName('TxtInstallerPath')
$btnBrowseInstaller = $window.FindName('BtnBrowseInstaller')
$txtInstallerArgs   = $window.FindName('TxtInstallerArgs')
$cmbBackend         = $window.FindName('CmbBackend')
$chkSkipSnapshot    = $window.FindName('ChkSkipSnapshot')
$btnStartTrack      = $window.FindName('BtnStartTrack')
$btnStopTrack       = $window.FindName('BtnStopTrack')
$txtTrackStatus     = $window.FindName('TxtTrackStatus')
$lstLiveEvents      = $window.FindName('LstLiveEvents')
$lstSessions        = $window.FindName('LstSessions')
$btnRefreshSessions = $window.FindName('BtnRefreshSessions')
$txtSessionSummary  = $window.FindName('TxtSessionSummary')
$lstSessionItems    = $window.FindName('LstSessionItems')
$btnOpenReport      = $window.FindName('BtnOpenReport')
$btnDryRunClean     = $window.FindName('BtnDryRunClean')
$btnCleanSession    = $window.FindName('BtnCleanSession')

if (Test-IsAdministrator) {
    $txtAdminBadge.Text = 'Administrator'
    $txtAdminBadge.Foreground = '#4ADE80'
}

function Refresh-SessionsList {
    $lstSessions.Items.Clear()
    $sessions = Get-InstallSessions -Config $script:Config
    foreach ($s in $sessions) {
        [void]$lstSessions.Items.Add($s)
    }
}

function Complete-TrackingSession {
    if (-not $script:IsTracking) { return }
    $script:Timer.Stop()
    $txtTrackStatus.Text = 'Stopping watcher and taking AFTER snapshot...'
    [System.Windows.Forms.Application]::DoEvents()

    $remaining = Stop-InstallWatcher -WatcherState $script:WatcherState
    foreach ($ev in $remaining) { $script:LiveEvents.Add($ev) }

    $finishedAt = Get-Date
    $skipSnap = [bool]$chkSkipSnapshot.IsChecked
    $after = New-InstallSnapshot -Config $script:Config -SkipFileSystem:$skipSnap
    $diff = Compare-InstallSnapshots -Before $script:BeforeSnapshot -After $after

    $appName = if ($txtSessionName.Text) { $txtSessionName.Text } else { 'InstallSession' }
    $instPath = if ($txtInstallerPath.Text) { $txtInstallerPath.Text } else { $null }

    $saved = Save-InstallManifest `
        -Config $script:Config `
        -SessionName $appName `
        -InstallerPath $instPath `
        -Backend $script:WatcherState.Backend `
        -StartedAt $script:StartedAt `
        -FinishedAt $finishedAt `
        -Diff $diff `
        -LiveEvents $script:LiveEvents.ToArray()

    $script:IsTracking = $false
    $script:TrackedProc = $null
    $btnStartTrack.IsEnabled = $true
    $btnStopTrack.IsEnabled = $false
    $txtTrackStatus.Text = "Saved '$($saved.SessionId)' ($($saved.Manifest.summary.createdFilesCount) files, $($saved.Manifest.summary.createdRegistryKeys) reg keys)."
    Refresh-SessionsList
}

$script:Timer = New-Object System.Windows.Threading.DispatcherTimer
$script:Timer.Interval = [TimeSpan]::FromMilliseconds(400)
$script:Timer.Add_Tick({
    if (-not $script:IsTracking) { return }
    $batch = Read-WatcherEvents -WatcherState $script:WatcherState
    foreach ($ev in $batch) {
        $script:LiveEvents.Add($ev)
        $tag = if ($ev.Process) { "[$($ev.Process)] " } else { "" }
        [void]$lstLiveEvents.Items.Add("$tag$($ev.Path)")
    }
    if ($lstLiveEvents.Items.Count -gt 0) {
        $lstLiveEvents.ScrollIntoView($lstLiveEvents.Items[$lstLiveEvents.Items.Count - 1])
    }

    if ($script:TrackedProc -and $script:TrackedProc.HasExited) {
        Complete-TrackingSession
    }
})

$btnOpenSessionsDir.Add_Click({
    if (-not (Test-Path -LiteralPath $script:Config.SessionsDir)) {
        New-Item -ItemType Directory -Path $script:Config.SessionsDir -Force | Out-Null
    }
    Start-Process explorer.exe $script:Config.SessionsDir
})

$btnBrowseInstaller.Add_Click({
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Filter = 'Installers (*.exe;*.msi)|*.exe;*.msi|All files (*.*)|*.*'
    if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $txtInstallerPath.Text = $dlg.FileName
        if ($txtSessionName.Text -eq 'MyApp' -or [string]::IsNullOrWhiteSpace($txtSessionName.Text)) {
            $txtSessionName.Text = [System.IO.Path]::GetFileNameWithoutExtension($dlg.FileName)
        }
    }
})

$btnStartTrack.Add_Click({
    $inst = $txtInstallerPath.Text.Trim()
    if ($inst -and -not (Test-Path -LiteralPath $inst -PathType Leaf)) {
        [System.Windows.MessageBox]::Show("Installer file not found: $inst", 'InstallTrace', 'OK', 'Warning') | Out-Null
        return
    }

    $lstLiveEvents.Items.Clear()
    $script:LiveEvents.Clear()
    $script:StartedAt = Get-Date
    $txtTrackStatus.Text = 'Taking BEFORE snapshot...'
    [System.Windows.Forms.Application]::DoEvents()

    $skipSnap = [bool]$chkSkipSnapshot.IsChecked
    $script:BeforeSnapshot = New-InstallSnapshot -Config $script:Config -SkipFileSystem:$skipSnap

    $backendChoice = ($cmbBackend.SelectedItem).Content.ToString()
    $script:WatcherState = Start-InstallWatcher -Config $script:Config -Backend $backendChoice

    $script:IsTracking = $true
    $btnStartTrack.IsEnabled = $false
    $btnStopTrack.IsEnabled = $true

    if ($inst) {
        $procParams = @{ FilePath = $inst; PassThru = $true }
        if (-not [string]::IsNullOrWhiteSpace($txtInstallerArgs.Text)) {
            $procParams['ArgumentList'] = $txtInstallerArgs.Text
        }
        $script:TrackedProc = Start-Process @procParams
        $txtTrackStatus.Text = "Tracking installer ($($script:WatcherState.Backend))..."
    } else {
        $script:TrackedProc = $null
        $txtTrackStatus.Text = "Manual watch active ($($script:WatcherState.Backend)). Click 'Stop & Save Session' when done."
    }

    $script:Timer.Start()
})

$btnStopTrack.Add_Click({
    Complete-TrackingSession
})

$btnRefreshSessions.Add_Click({
    Refresh-SessionsList
})

$lstSessions.Add_SelectionChanged({
    $sel = $lstSessions.SelectedItem
    $lstSessionItems.Items.Clear()
    if (-not $sel) {
        $btnOpenReport.IsEnabled = $false
        $btnDryRunClean.IsEnabled = $false
        $btnCleanSession.IsEnabled = $false
        return
    }

    $m = Get-InstallManifest -Config $script:Config -SessionId $sel.SessionId
    $mb = [math]::Round(($m.summary.totalBytes / 1MB), 2)
    $cleanedText = if ($m.cleanedAt) { "Cleaned at $($m.cleanedAt)" } else { "Not cleaned yet" }
    $txtSessionSummary.Text = "$($m.name)  |  Files: $($m.summary.createdFilesCount)  |  Shortcuts: $($m.summary.createdShortcutsCount)  |  Reg Keys: $($m.summary.createdRegistryKeys)  |  Size: $mb MB  |  $cleanedText"

    foreach ($s in $m.createdShortcuts) { [void]$lstSessionItems.Items.Add("[SHORTCUT] $s") }
    foreach ($rk in $m.createdRegistryKeys) { [void]$lstSessionItems.Items.Add("[REG KEY]  $rk") }
    foreach ($rv in $m.createdRegistryValues) { [void]$lstSessionItems.Items.Add("[REG VAL]  $($rv.KeyPath)\$($rv.ValueName)") }
    foreach ($f in $m.createdFiles) {
        $proc = if ($f.Process) { " ($($f.Process))" } else { "" }
        [void]$lstSessionItems.Items.Add("[FILE]     $($f.Path)$proc")
    }

    $btnOpenReport.IsEnabled = $true
    $btnDryRunClean.IsEnabled = $true
    $btnCleanSession.IsEnabled = $true
})

$btnOpenReport.Add_Click({
    $sel = $lstSessions.SelectedItem
    if (-not $sel) { return }
    $txtPath = Join-Path $sel.SessionDir 'summary.txt'
    if (Test-Path -LiteralPath $txtPath) {
        Start-Process notepad.exe $txtPath
    }
})

$btnDryRunClean.Add_Click({
    $sel = $lstSessions.SelectedItem
    if (-not $sel) { return }
    $res = Invoke-SessionClean -Config $script:Config -SessionId $sel.SessionId -DryRun
    $msg = "Dry Run for '$($sel.SessionId)':`n`n" +
           "Files to remove: $($res.FilesRemoved)`n" +
           "Shortcuts to remove: $($res.ShortcutsRemoved)`n" +
           "Empty dirs to remove: $($res.DirsRemoved)`n" +
           "Registry keys to remove: $($res.RegistryKeysRemoved)`n" +
           "Registry values to remove: $($res.RegistryValuesRemoved)`n" +
           "Protected skipped: $($res.SkippedProtected.Count)"
    [System.Windows.MessageBox]::Show($msg, 'InstallTrace - Dry Run', 'OK', 'Information') | Out-Null
})

$btnCleanSession.Add_Click({
    $sel = $lstSessions.SelectedItem
    if (-not $sel) { return }
    $confirm = [System.Windows.MessageBox]::Show(
        "Move created files/shortcuts from '$($sel.SessionId)' to the Recycle Bin and remove created registry entries (with .reg backup)?",
        'Confirm Cleanup',
        'YesNo',
        'Question'
    )
    if ($confirm -ne 'Yes') { return }

    $res = Invoke-SessionClean -Config $script:Config -SessionId $sel.SessionId
    $msg = "Cleanup complete:`n`n" +
           "Files removed: $($res.FilesRemoved)`n" +
           "Shortcuts removed: $($res.ShortcutsRemoved)`n" +
           "Dirs removed: $($res.DirsRemoved)`n" +
           "Reg keys removed: $($res.RegistryKeysRemoved)`n" +
           "Reg values removed: $($res.RegistryValuesRemoved)`n" +
           "Registry backups: $($res.BackupFiles.Count)`n" +
           "Errors: $($res.Errors.Count)"
    [System.Windows.MessageBox]::Show($msg, 'InstallTrace - Cleanup Complete', 'OK', 'Information') | Out-Null
    Refresh-SessionsList
})

Refresh-SessionsList
$window.ShowDialog() | Out-Null
