# Windows Memory Monitor - safe cleanup MVP
# Run with: powershell.exe -NoProfile -ExecutionPolicy Bypass -Sta -File .\WindowsMemoryMonitor.ps1

param([switch]$Diagnostics)

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

if (-not ([System.Management.Automation.PSTypeName]'MemoryTrim.NativeMethods').Type) {
    Add-Type @"
using System;
using System.Runtime.InteropServices;
namespace MemoryTrim {
    public static class NativeMethods {
        [DllImport("psapi.dll", SetLastError = true)]
        public static extern bool EmptyWorkingSet(IntPtr hProcess);

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        private struct MEMORYSTATUSEX {
            public uint dwLength;
            public uint dwMemoryLoad;
            public ulong ullTotalPhys;
            public ulong ullAvailPhys;
            public ulong ullTotalPageFile;
            public ulong ullAvailPageFile;
            public ulong ullTotalVirtual;
            public ulong ullAvailVirtual;
            public ulong ullAvailExtendedVirtual;
        }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
        private static extern bool GlobalMemoryStatusEx(ref MEMORYSTATUSEX lpBuffer);

        public static ulong TotalPhysicalMemoryMb() {
            var status = new MEMORYSTATUSEX();
            status.dwLength = (uint)Marshal.SizeOf(typeof(MEMORYSTATUSEX));
            return GlobalMemoryStatusEx(ref status) ? status.ullTotalPhys / (1024UL * 1024UL) : 0;
        }

        public static ulong AvailablePhysicalMemoryMb() {
            var status = new MEMORYSTATUSEX();
            status.dwLength = (uint)Marshal.SizeOf(typeof(MEMORYSTATUSEX));
            return GlobalMemoryStatusEx(ref status) ? status.ullAvailPhys / (1024UL * 1024UL) : 0;
        }
    }
}
"@
}

$script:AppTitle = 'Windows 内存监控与安全清理 · v1.5'
$script:ConfigPath = Join-Path $PSScriptRoot 'memory-monitor.json'
$script:RefreshMs = 2000
$script:OverLimitSince = $null
$script:LastAutoCleanup = [datetime]::MinValue
$script:LastSnapshot = $null
$script:Busy = $false

$script:ProtectedNames = @(
    'System', 'Registry', 'Idle', 'smss', 'csrss', 'wininit', 'services', 'lsass',
    'svchost', 'winlogon', 'dwm', 'fontdrvhost', 'MsMpEng', 'SecurityHealthService',
    'Memory Compression', 'spoolsv', 'SearchIndexer', 'audiodg'
)

function Get-Config {
    $default = [pscustomobject]@{
        MemoryLimit = 90
        AutoEnabled = $false
        AutoTerminateEnabled = $false
        ProcessLimitMb = 2048
        AutoTerminateNames = @()
        WhitelistNames = @()
    }
    if (Test-Path -LiteralPath $script:ConfigPath) {
        try {
            $loaded = Get-Content -LiteralPath $script:ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($property in $default.PSObject.Properties.Name) {
                if ($null -eq $loaded.$property) { continue }
                $default.$property = $loaded.$property
            }
        } catch { }
    }
    return $default
}

function Save-Config {
    param([object]$Config)
    try { $Config | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $script:ConfigPath -Encoding UTF8 } catch { }
}

function Get-SystemSnapshot {
    $totalMb = [double][MemoryTrim.NativeMethods]::TotalPhysicalMemoryMb()
    $freeMb = [double][MemoryTrim.NativeMethods]::AvailablePhysicalMemoryMb()
    if ($totalMb -le 0) { throw '无法读取系统物理内存信息' }
    $usedPercent = [math]::Round((($totalMb - $freeMb) / $totalMb) * 100, 1)
    $cpuPercent = 0
    try {
        $cpuPercent = [math]::Round((Get-Counter '\Processor(_Total)\% Processor Time' -ErrorAction Stop).CounterSamples[0].CookedValue, 1)
    } catch { }

    $processes = foreach ($process in (Get-Process -ErrorAction SilentlyContinue)) {
        try {
            $privateMb = [math]::Round($process.PrivateMemorySize64 / 1MB, 1)
            $workingMb = [math]::Round($process.WorkingSet64 / 1MB, 1)
            [pscustomobject]@{
                Name = $process.ProcessName
                Id = $process.Id
                WorkingSetMb = $workingMb
                PrivateMb = $privateMb
                CpuSeconds = [math]::Round($process.TotalProcessorTime.TotalSeconds, 1)
                Process = $process
            }
        } catch { }
    }

    [pscustomobject]@{
        TotalMb = [math]::Round($totalMb, 0)
        FreeMb = [math]::Round($freeMb, 0)
        UsedMb = [math]::Round($totalMb - $freeMb, 0)
        UsedPercent = $usedPercent
        CpuPercent = $cpuPercent
        Processes = @($processes | Sort-Object -Property WorkingSetMb -Descending)
        Timestamp = Get-Date
    }
}

function Get-NameList {
    param([string]$Text)
    @($Text -split '[,;\s]+' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}

function Test-ProtectedProcess {
    param([object]$Item, [object]$Config)
    if ($Item.Id -le 4) { return $true }
    if ($script:ProtectedNames -contains $Item.Name) { return $true }
    $white = @($Config.WhitelistNames | ForEach-Object { [string]$_ })
    if ($white -contains $Item.Name) { return $true }
    if ($Item.Name -eq [System.Diagnostics.Process]::GetCurrentProcess().ProcessName) { return $true }
    return $false
}

function Try-TrimProcess {
    param([object]$Item)
    try {
        if ($Item.Process.HasExited) { return $false }
        $handle = $Item.Process.Handle
        return [MemoryTrim.NativeMethods]::EmptyWorkingSet($handle)
    } catch { return $false }
}

function Request-GracefulClose {
    param([object]$Item)
    try {
        if ($Item.Process.MainWindowHandle -ne 0) {
            return $Item.Process.CloseMainWindow()
        }
    } catch { }
    return $false
}

function Add-Log {
    param([string]$Message)
    if ($script:LogList) {
        $script:LogList.Items.Insert(0, ('[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'), $Message))
        while ($script:LogList.Items.Count -gt 200) { $script:LogList.Items.RemoveAt($script:LogList.Items.Count - 1) }
    }
}

function Invoke-SafeCleanup {
    param([switch]$Automatic)
    if ($script:Busy -or -not $script:LastSnapshot) { return }
    $script:Busy = $true
    try {
        $before = $script:LastSnapshot
        $trimmed = 0
        $closed = 0
        $terminated = 0
        $autoNames = @($script:Config.AutoTerminateNames | ForEach-Object { [string]$_ })

        foreach ($item in ($before.Processes | Select-Object -First 12)) {
            if (Test-ProtectedProcess -Item $item -Config $script:Config) { continue }
            if ($item.WorkingSetMb -lt 128) { continue }
            if (Try-TrimProcess -Item $item) { $trimmed++ }
        }

        if ($script:Config.AutoTerminateEnabled -and $autoNames.Count -gt 0) {
            foreach ($item in $before.Processes) {
                if ($autoNames -notcontains $item.Name) { continue }
                if (Test-ProtectedProcess -Item $item -Config $script:Config) { continue }
                if ($item.PrivateMb -lt [double]$script:Config.ProcessLimitMb) { continue }
                if (Request-GracefulClose -Item $item) {
                    $closed++
                    Add-Log ('已请求正常关闭 {0} (PID {1}, Private {2} MB)' -f $item.Name, $item.Id, $item.PrivateMb)
                }
                Start-Sleep -Milliseconds 250
                try {
                    if (-not $item.Process.HasExited) {
                        $item.Process.Kill()
                        $terminated++
                        Add-Log ('已结束异常进程 {0} (PID {1})' -f $item.Name, $item.Id)
                    }
                } catch { }
            }
        }

        Start-Sleep -Milliseconds 300
        $after = Get-SystemSnapshot
        $released = [math]::Max(0, $before.UsedMb - $after.UsedMb)
        Add-Log ('清理完成：压缩 {0} 个进程，正常关闭 {1} 个，强制结束 {2} 个；当前内存 {3}%（{4} MB 可用）' -f $trimmed, $closed, $terminated, $after.UsedPercent, $after.FreeMb)
        if ($released -gt 0) { Add-Log ('本次约释放 {0} MB 物理内存' -f $released) }
        $script:LastSnapshot = $after
        Update-Ui -Snapshot $after
    } finally {
        $script:Busy = $false
    }
}

function Update-Ui {
    param([object]$Snapshot)
    if (-not $Snapshot) { return }
    $script:MemoryValue.Text = ('{0}%  ({1:N0} / {2:N0} MB)' -f $Snapshot.UsedPercent, $Snapshot.UsedMb, $Snapshot.TotalMb)
    $script:MemoryBar.Value = [math]::Min(100, [math]::Max(0, [int]$Snapshot.UsedPercent))
    $script:MemoryBar.ForeColor = if ($Snapshot.UsedPercent -ge [double]$script:Config.MemoryLimit) { [Drawing.Color]::Firebrick } else { [Drawing.Color]::SeaGreen }
    $script:CpuValue.Text = ('{0}%' -f $Snapshot.CpuPercent)
    $script:FreeValue.Text = ('{0:N0} MB' -f $Snapshot.FreeMb)
    $script:UpdatedValue.Text = $Snapshot.Timestamp.ToString('HH:mm:ss')

    $script:ProcessGrid.Rows.Clear()
    foreach ($item in ($Snapshot.Processes | Select-Object -First 25)) {
        $row = $script:ProcessGrid.Rows.Add()
        $script:ProcessGrid.Rows[$row].Cells[0].Value = $item.Name
        $script:ProcessGrid.Rows[$row].Cells[1].Value = $item.Id
        $script:ProcessGrid.Rows[$row].Cells[2].Value = ('{0:N1}' -f $item.WorkingSetMb)
        $script:ProcessGrid.Rows[$row].Cells[3].Value = ('{0:N1}' -f $item.PrivateMb)
        $script:ProcessGrid.Rows[$row].Cells[4].Value = ('{0:N1}' -f $item.CpuSeconds)
        if (Test-ProtectedProcess -Item $item -Config $script:Config) { $script:ProcessGrid.Rows[$row].DefaultCellStyle.ForeColor = [Drawing.Color]::DimGray }
    }
}

$script:Config = Get-Config

if ($Diagnostics) {
    try {
        $diagnosticSnapshot = Get-SystemSnapshot
        $diagnosticSnapshot | Select-Object TotalMb, FreeMb, UsedMb, UsedPercent, CpuPercent, Timestamp | ConvertTo-Json -Compress
        exit 0
    } catch {
        Write-Error $_.Exception.Message
        exit 1
    }
}

$form = New-Object Windows.Forms.Form
$form.Text = $script:AppTitle
$form.Size = New-Object Drawing.Size(1000, 700)
$form.MinimumSize = New-Object Drawing.Size(860, 600)
$form.StartPosition = 'CenterScreen'
$form.BackColor = [Drawing.Color]::WhiteSmoke
$form.Font = New-Object Drawing.Font('Microsoft YaHei UI', 9)
$form.AutoScaleMode = [Windows.Forms.AutoScaleMode]::Dpi

function Set-RoundedRegion {
    param(
        [Windows.Forms.Control]$Control,
        [int]$Radius = 12
    )
    if ($Control.Width -le 0 -or $Control.Height -le 0) { return }
    $diameter = $Radius * 2
    $path = New-Object Drawing.Drawing2D.GraphicsPath
    $path.AddArc(0, 0, $diameter, $diameter, 180, 90)
    $path.AddArc($Control.Width - $diameter - 1, 0, $diameter, $diameter, 270, 90)
    $path.AddArc($Control.Width - $diameter - 1, $Control.Height - $diameter - 1, $diameter, $diameter, 0, 90)
    $path.AddArc(0, $Control.Height - $diameter - 1, $diameter, $diameter, 90, 90)
    $path.CloseFigure()
    $oldRegion = $Control.Region
    $Control.Region = New-Object Drawing.Region($path)
    $path.Dispose()
    if ($oldRegion) { $oldRegion.Dispose() }
}

$header = New-Object Windows.Forms.Panel
$header.Dock = 'Top'; $header.Height = 148; $header.BackColor = [Drawing.Color]::FromArgb(32, 47, 61)
$form.Controls.Add($header)

$title = New-Object Windows.Forms.Label
$title.Text = $script:AppTitle; $title.ForeColor = [Drawing.Color]::White; $title.Font = New-Object Drawing.Font('Microsoft YaHei UI', 16, [Drawing.FontStyle]::Bold)
$title.Location = New-Object Drawing.Point(22, 16); $title.AutoSize = $true; $header.Controls.Add($title)

$subtitle = New-Object Windows.Forms.Label
$subtitle.Text = '每 2 秒刷新 · 高内存时优先执行安全的工作集压缩'; $subtitle.ForeColor = [Drawing.Color]::FromArgb(184, 201, 211); $subtitle.Font = New-Object Drawing.Font('Microsoft YaHei UI', 9)
$subtitle.Location = New-Object Drawing.Point(24, 53); $subtitle.AutoSize = $true; $header.Controls.Add($subtitle)

function New-HeaderLabel($text, $x) {
    $label = New-Object Windows.Forms.Label
    $label.Text = $text; $label.ForeColor = [Drawing.Color]::WhiteSmoke; $label.Font = New-Object Drawing.Font('Microsoft YaHei UI', 9.5, [Drawing.FontStyle]::Bold)
    $label.Location = New-Object Drawing.Point($x, 86); $label.AutoSize = $true; $header.Controls.Add($label); return $label
}
$script:MemoryValue = New-HeaderLabel '内存：读取中' 22
$script:CpuValue = New-HeaderLabel 'CPU：读取中' 245
$script:FreeValue = New-HeaderLabel '可用：读取中' 430
$script:UpdatedValue = New-HeaderLabel '更新：--:--:--' 620

$script:MemoryBar = New-Object Windows.Forms.ProgressBar
$script:MemoryBar.Location = New-Object Drawing.Point(22, 118); $script:MemoryBar.Size = New-Object Drawing.Size(600, 16); $script:MemoryBar.Style = 'Continuous'; $header.Controls.Add($script:MemoryBar)

$script:CleanButton = New-Object Windows.Forms.Button
$script:CleanButton.Text = '立即清理'; $script:CleanButton.Font = New-Object Drawing.Font('Microsoft YaHei UI', 10, [Drawing.FontStyle]::Bold); $script:CleanButton.Size = New-Object Drawing.Size(150, 44); $script:CleanButton.Location = New-Object Drawing.Point(790, 52); $script:CleanButton.BackColor = [Drawing.Color]::FromArgb(46, 139, 151); $script:CleanButton.ForeColor = [Drawing.Color]::White; $script:CleanButton.FlatStyle = 'Flat'; $script:CleanButton.FlatAppearance.BorderSize = 0; $script:CleanButton.Cursor = [Windows.Forms.Cursors]::Hand; $script:CleanButton.Anchor = 'Top,Right'; $header.Controls.Add($script:CleanButton)
$script:CleanButton.Add_Resize({ Set-RoundedRegion -Control $script:CleanButton -Radius 6 })
$script:CleanButton.Add_MouseEnter({ $script:CleanButton.BackColor = [Drawing.Color]::FromArgb(38, 116, 128) })
$script:CleanButton.Add_MouseLeave({ $script:CleanButton.BackColor = [Drawing.Color]::FromArgb(46, 139, 151) })
Set-RoundedRegion -Control $script:CleanButton -Radius 6

$tabs = New-Object Windows.Forms.TabControl
$tabs.Dock = 'Fill'; $tabs.Padding = New-Object Drawing.Point(12, 5); $form.Controls.Add($tabs)
# Fill controls must be in front of the top-docked header in WinForms z-order.
$tabs.BringToFront()
$header.SendToBack()

$monitorTab = New-Object Windows.Forms.TabPage
$monitorTab.Text = '实时监控'; $monitorTab.BackColor = [Drawing.Color]::White; $monitorTab.Padding = New-Object Windows.Forms.Padding(12, 12, 12, 12); $tabs.TabPages.Add($monitorTab)

$monitorBody = New-Object Windows.Forms.Panel
$monitorBody.Dock = 'Fill'; $monitorBody.BackColor = [Drawing.Color]::White
$monitorTab.Controls.Add($monitorBody)

$monitorInfo = New-Object Windows.Forms.Panel
$monitorInfo.Dock = 'Top'; $monitorInfo.Height = 40; $monitorInfo.BackColor = [Drawing.Color]::FromArgb(247, 250, 251)
$monitorInfoLabel = New-Object Windows.Forms.Label
$monitorInfoLabel.Text = '数值说明：工作集 = 当前占用的物理内存；Private 专用 = 进程独占内存；CPU 累计 = 进程启动后的累计处理器时间（秒）'
$monitorInfoLabel.ForeColor = [Drawing.Color]::FromArgb(77, 93, 104); $monitorInfoLabel.Font = New-Object Drawing.Font('Microsoft YaHei UI', 8.5)
$monitorInfoLabel.Location = New-Object Drawing.Point(10, 11); $monitorInfoLabel.AutoSize = $true; $monitorInfo.Controls.Add($monitorInfoLabel)
$monitorBody.Controls.Add($monitorInfo)

$script:ProcessGrid = New-Object Windows.Forms.DataGridView
$script:ProcessGrid.Dock = 'Fill'; $script:ProcessGrid.ReadOnly = $true; $script:ProcessGrid.AllowUserToAddRows = $false; $script:ProcessGrid.RowHeadersVisible = $false; $script:ProcessGrid.AutoSizeColumnsMode = 'Fill'; $script:ProcessGrid.SelectionMode = 'FullRowSelect'; $script:ProcessGrid.BackgroundColor = [Drawing.Color]::White; $script:ProcessGrid.BorderStyle = 'None'; $script:ProcessGrid.EnableHeadersVisualStyles = $false; $script:ProcessGrid.ColumnHeadersHeightSizeMode = [Windows.Forms.DataGridViewColumnHeadersHeightSizeMode]::DisableResizing; $script:ProcessGrid.ColumnHeadersHeight = 42; $script:ProcessGrid.RowTemplate.Height = 34; $script:ProcessGrid.CellBorderStyle = [Windows.Forms.DataGridViewCellBorderStyle]::SingleHorizontal; $script:ProcessGrid.GridColor = [Drawing.Color]::FromArgb(229, 234, 238)
$script:ProcessGrid.ColumnHeadersDefaultCellStyle.BackColor = [Drawing.Color]::FromArgb(224, 232, 237)
$script:ProcessGrid.ColumnHeadersDefaultCellStyle.ForeColor = [Drawing.Color]::FromArgb(42, 56, 68)
$script:ProcessGrid.ColumnHeadersDefaultCellStyle.Font = New-Object Drawing.Font('Microsoft YaHei UI', 9, [Drawing.FontStyle]::Bold)
$script:ProcessGrid.ColumnHeadersDefaultCellStyle.Padding = New-Object Windows.Forms.Padding(8, 4, 8, 4)
$script:ProcessGrid.DefaultCellStyle.Font = New-Object Drawing.Font('Microsoft YaHei UI', 9)
$script:ProcessGrid.DefaultCellStyle.Padding = New-Object Windows.Forms.Padding(8, 4, 8, 4)
$script:ProcessGrid.DefaultCellStyle.ForeColor = [Drawing.Color]::FromArgb(55, 65, 75)
$script:ProcessGrid.DefaultCellStyle.SelectionBackColor = [Drawing.Color]::FromArgb(210, 229, 239)
$script:ProcessGrid.DefaultCellStyle.SelectionForeColor = [Drawing.Color]::FromArgb(25, 45, 58)
$script:ProcessGrid.AlternatingRowsDefaultCellStyle.BackColor = [Drawing.Color]::FromArgb(248, 250, 251)
[void]$script:ProcessGrid.Columns.Add('Name', '进程'); [void]$script:ProcessGrid.Columns.Add('Id', 'PID'); [void]$script:ProcessGrid.Columns.Add('Working', '工作集（MB）'); [void]$script:ProcessGrid.Columns.Add('Private', 'Private 专用（MB）'); [void]$script:ProcessGrid.Columns.Add('Cpu', 'CPU 累计（秒）')
$script:ProcessGrid.Columns[0].HeaderCell.ToolTipText = '进程名称'
$script:ProcessGrid.Columns[1].HeaderCell.ToolTipText = '进程 ID'
$script:ProcessGrid.Columns[2].HeaderCell.ToolTipText = '当前驻留在物理内存中的工作集大小'
$script:ProcessGrid.Columns[3].HeaderCell.ToolTipText = '该进程独占、不可与其他进程共享的内存'
$script:ProcessGrid.Columns[4].HeaderCell.ToolTipText = '进程启动以来累计使用的 CPU 时间'
$script:ProcessGrid.Columns[0].FillWeight = 170; $script:ProcessGrid.Columns[1].FillWeight = 55; $script:ProcessGrid.Columns[2].FillWeight = 90; $script:ProcessGrid.Columns[3].FillWeight = 90; $script:ProcessGrid.Columns[4].FillWeight = 90
$monitorBody.Controls.Add($script:ProcessGrid)
$script:ProcessGrid.BringToFront()
$monitorInfo.SendToBack()

$settingsTab = New-Object Windows.Forms.TabPage
$settingsTab.Text = '自动处理设置'; $settingsTab.BackColor = [Drawing.Color]::White; $tabs.TabPages.Add($settingsTab)

function New-SettingLabel($text, $x, $y) {
    $label = New-Object Windows.Forms.Label; $label.Text = $text; $label.Location = New-Object Drawing.Point($x, $y); $label.AutoSize = $true; $settingsTab.Controls.Add($label); return $label
}
New-SettingLabel '内存告警阈值（%）' 26 30 | Out-Null
$limitBox = New-Object Windows.Forms.NumericUpDown; $limitBox.Minimum = 70; $limitBox.Maximum = 99; $limitBox.Value = [decimal]$script:Config.MemoryLimit; $limitBox.Location = New-Object Drawing.Point(190, 26); $limitBox.Width = 70; $settingsTab.Controls.Add($limitBox)
$autoBox = New-Object Windows.Forms.CheckBox; $autoBox.Text = '启用自动安全清理（仅压缩工作集）'; $autoBox.Checked = [bool]$script:Config.AutoEnabled; $autoBox.Location = New-Object Drawing.Point(26, 72); $autoBox.AutoSize = $true; $settingsTab.Controls.Add($autoBox)
$terminateBox = New-Object Windows.Forms.CheckBox; $terminateBox.Text = '允许结束下方列表中的异常进程'; $terminateBox.Checked = [bool]$script:Config.AutoTerminateEnabled; $terminateBox.Location = New-Object Drawing.Point(26, 108); $terminateBox.AutoSize = $true; $settingsTab.Controls.Add($terminateBox)
New-SettingLabel '单进程 Private 内存阈值（MB）' 26 150 | Out-Null
$processLimitBox = New-Object Windows.Forms.NumericUpDown; $processLimitBox.Minimum = 256; $processLimitBox.Maximum = 65536; $processLimitBox.Value = [decimal]$script:Config.ProcessLimitMb; $processLimitBox.Location = New-Object Drawing.Point(240, 146); $processLimitBox.Width = 90; $settingsTab.Controls.Add($processLimitBox)
New-SettingLabel '允许自动结束的进程名（逗号分隔，默认留空）' 26 194 | Out-Null
$autoNamesBox = New-Object Windows.Forms.TextBox; $autoNamesBox.Location = New-Object Drawing.Point(26, 220); $autoNamesBox.Width = 640; $autoNamesBox.Text = (@($script:Config.AutoTerminateNames) -join ','); $settingsTab.Controls.Add($autoNamesBox)
New-SettingLabel '白名单进程名（逗号分隔）' 26 264 | Out-Null
$whiteNamesBox = New-Object Windows.Forms.TextBox; $whiteNamesBox.Location = New-Object Drawing.Point(26, 290); $whiteNamesBox.Width = 640; $whiteNamesBox.Text = (@($script:Config.WhitelistNames) -join ','); $settingsTab.Controls.Add($whiteNamesBox)
$saveButton = New-Object Windows.Forms.Button; $saveButton.Text = '保存设置'; $saveButton.Location = New-Object Drawing.Point(26, 340); $saveButton.Size = New-Object Drawing.Size(110, 34); $settingsTab.Controls.Add($saveButton)
$note = New-Object Windows.Forms.Label; $note.Text = '说明：自动结束进程默认关闭。结束进程可能造成未保存数据丢失，请只填写你明确允许重启的应用。'; $note.ForeColor = [Drawing.Color]::DimGray; $note.Location = New-Object Drawing.Point(26, 395); $note.MaximumSize = New-Object Drawing.Size(760, 0); $note.AutoSize = $true; $settingsTab.Controls.Add($note)

$logTab = New-Object Windows.Forms.TabPage
$logTab.Text = '操作日志'; $logTab.BackColor = [Drawing.Color]::White; $tabs.TabPages.Add($logTab)
$script:LogList = New-Object Windows.Forms.ListBox; $script:LogList.Dock = 'Fill'; $script:LogList.HorizontalScrollbar = $true; $logTab.Controls.Add($script:LogList)

$saveButton.Add_Click({
    $script:Config.MemoryLimit = [int]$limitBox.Value
    $script:Config.AutoEnabled = $autoBox.Checked
    $script:Config.AutoTerminateEnabled = $terminateBox.Checked
    $script:Config.ProcessLimitMb = [int]$processLimitBox.Value
    $script:Config.AutoTerminateNames = @(Get-NameList $autoNamesBox.Text)
    $script:Config.WhitelistNames = @(Get-NameList $whiteNamesBox.Text)
    Save-Config -Config $script:Config
    Add-Log '设置已保存'
})

$script:CleanButton.Add_Click({ Invoke-SafeCleanup })

$timer = New-Object Windows.Forms.Timer
$timer.Interval = $script:RefreshMs
$timer.Add_Tick({
    if ($script:Busy) { return }
    try {
        $snapshot = Get-SystemSnapshot
        $script:LastSnapshot = $snapshot
        Update-Ui -Snapshot $snapshot
        if ($snapshot.UsedPercent -ge [double]$script:Config.MemoryLimit) {
            if ($null -eq $script:OverLimitSince) { $script:OverLimitSince = Get-Date; Add-Log ('内存达到 {0}% 阈值，开始观察' -f $script:Config.MemoryLimit) }
            $overFor = ((Get-Date) - $script:OverLimitSince).TotalSeconds
            $cooldown = ((Get-Date) - $script:LastAutoCleanup).TotalSeconds
            if ($script:Config.AutoEnabled -and $overFor -ge 30 -and $cooldown -ge 600) {
                $script:LastAutoCleanup = Get-Date
                Add-Log '内存压力持续 30 秒，执行自动安全清理'
                Invoke-SafeCleanup -Automatic
            }
        } elseif ($snapshot.UsedPercent -le ([double]$script:Config.MemoryLimit - 8)) {
            $script:OverLimitSince = $null
        }
    } catch {
        Add-Log ('采集失败：{0}' -f $_.Exception.Message)
    }
})

$form.Add_Shown({
    $tabs.BringToFront()
    $header.SendToBack()
    $script:ProcessGrid.BringToFront()
    $monitorInfo.SendToBack()
    Set-RoundedRegion -Control $script:CleanButton -Radius 6
    Add-Log '监控已启动。自动结束进程默认关闭。'
    $timer.Start()
})
$form.Add_FormClosing({ $timer.Stop(); Save-Config -Config $script:Config })
[void]$form.ShowDialog()
