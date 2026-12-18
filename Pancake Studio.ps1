<#
    Pancake Studio - pick an .ipa, edit it in VS Code, auto-repack on save, send to the phone.
    Double-click "Pancake Studio.cmd" to run.
#>

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

. (Join-Path $PSScriptRoot 'pancake-config.ps1')
$script:Config   = Get-PancakeConfig -Root $PSScriptRoot
$script:ToolPath = Join-Path $PSScriptRoot 'ipa-tool.ps1'
$script:Ipa      = $null
$script:WorkDir  = $null
$script:Watcher  = $null
$script:Dirty    = $false
$script:Busy     = $false
$script:Devices  = @()
$script:LastDeviceTarget = $null

# ---------------------------------------------------------------- helpers

function Write-Log {
    param([string]$Message, [string]$Color = 'Gray')
    $line = "[{0}] {1}" -f (Get-Date).ToString('HH:mm:ss'), $Message
    $log.SelectionStart = $log.TextLength
    $log.SelectionLength = 0
    $log.SelectionColor = [System.Drawing.Color]::FromName($Color)
    $log.AppendText($line + "`r`n")
    $log.ScrollToCaret()
    [System.Windows.Forms.Application]::DoEvents()
}

function Set-Status([string]$Text) { $status.Text = $Text; [System.Windows.Forms.Application]::DoEvents() }

function Invoke-Tool {
    # Runs ipa-tool.ps1 and returns its output (throws on failure).
    param([string]$Action, [string]$Target, [string[]]$Extra = @())
    $toolArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script:ToolPath, $Action, $Target)
    if ($Extra) { $toolArgs += $Extra }
    $out = & powershell @toolArgs 2>&1
    $code = $LASTEXITCODE
    $text = ($out | Out-String).Trim()
    if ($code -ne 0) { throw $text }
    return $text
}

function Get-TailscalePath {
    $cmd = Get-Command tailscale -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) {
        $found = if ($cmd.Source) { $cmd.Source } else { $cmd.Path }
        if ($found) { return $found }
    }
    # Fallback: the standard install locations when the CLI is not on PATH.
    $candidates = @()
    if ($env:ProgramFiles) { $candidates += Join-Path $env:ProgramFiles 'Tailscale\tailscale.exe' }
    if (${env:ProgramFiles(x86)}) { $candidates += Join-Path ${env:ProgramFiles(x86)} 'Tailscale\tailscale.exe' }
    if ($env:LOCALAPPDATA) { $candidates += Join-Path $env:LOCALAPPDATA 'Tailscale\tailscale.exe' }
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
    }
    throw 'Tailscale is not installed, or its CLI was not found on PATH or in a standard install folder.'
}

function Get-TailscaleDevices {
    $exe = Get-TailscalePath
    $raw = & $exe status --json 2>$null
    $code = $LASTEXITCODE
    if ($code -ne 0 -or -not $raw) { throw 'Tailscale did not return its device list. Is it running and signed in?' }
    try { $ts = ($raw | Out-String) | ConvertFrom-Json }
    catch { throw 'Tailscale returned a device list that could not be read.' }
    if (-not $ts -or $ts.BackendState -ne 'Running') { throw 'Tailscale is not connected on this PC.' }

    $devices = New-Object System.Collections.Generic.List[object]
    if ($ts.Peer) {
        foreach ($peer in @($ts.Peer.PSObject.Properties | ForEach-Object { $_.Value })) {
            if (-not $peer.Online) { continue }
            $v4 = @($peer.TailscaleIPs | Where-Object { $_ -match '^\d{1,3}(\.\d{1,3}){3}$' })
            # Prefer IPv4; if there isn't one, Taildrop can still use MagicDNS.
            $target = if ($v4.Count -gt 0) { [string]$v4[0] }
                      elseif (-not [string]::IsNullOrWhiteSpace([string]$peer.DNSName)) { ([string]$peer.DNSName).TrimEnd('.') }
                      else { $null }
            if (-not $target) { continue }

            $hostName = if (-not [string]::IsNullOrWhiteSpace([string]$peer.HostName)) { [string]$peer.HostName }
                        elseif (-not [string]::IsNullOrWhiteSpace([string]$peer.DNSName)) { (([string]$peer.DNSName).TrimEnd('.') -split '\.')[0] }
                        else { 'Unnamed device' }
            $os = if (-not [string]::IsNullOrWhiteSpace([string]$peer.OS)) { [string]$peer.OS } else { 'unknown OS' }
            $devices.Add([pscustomobject]@{
                Label     = "$hostName ($os) - $target"
                Target    = $target
                HostName  = $hostName
                OS        = $os
                UsesIPv4  = ($v4.Count -gt 0)
            })
        }
    }

    $sorted = @($devices | Sort-Object `
        @{Expression = { if ($_.OS -eq 'iOS') { 0 } elseif ($_.OS -eq 'iPadOS') { 1 } else { 2 } }},
        @{Expression = { $_.Label }})
    if ($sorted.Count -eq 0) { throw 'No online Tailscale devices with a usable address were found.' }
    return $sorted
}

function Resolve-VSCodePath {
    $configured = [Environment]::ExpandEnvironmentVariables([string]$script:Config.vscodePath)
    if (Test-Path -LiteralPath $configured -PathType Leaf) { return $configured }

    # Fallback: common code.cmd locations, then code.cmd on PATH. Never Code.exe.
    $candidates = @()
    if ($env:LOCALAPPDATA) { $candidates += Join-Path $env:LOCALAPPDATA 'Programs\Microsoft VS Code\bin\code.cmd' }
    if ($env:ProgramFiles) { $candidates += Join-Path $env:ProgramFiles 'Microsoft VS Code\bin\code.cmd' }
    if (${env:ProgramFiles(x86)}) { $candidates += Join-Path ${env:ProgramFiles(x86)} 'Microsoft VS Code\bin\code.cmd' }
    $cmd = Get-Command code.cmd -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) {
        $found = if ($cmd.Source) { $cmd.Source } else { $cmd.Path }
        if ($found) { $candidates += $found }
    }
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
    }
    return $null
}

function Send-ToDevice {
    if (-not $script:Ipa) { return }
    $stagePath = $null
    try {
        $device = $deviceCombo.SelectedItem
        if (-not $device -or -not $device.Target) {
            throw 'Pick an online Tailscale device first (press Refresh if the list is empty).'
        }
        Write-Log "Send target: $($device.Label)"

        Set-Status 'Repacking before send...'
        if (-not (Repack)) { throw 'Repack failed, so nothing was sent.' }

        # Stage a copy named with the configured send suffix so it lands on the phone
        # with the expected filename.
        $packPath = Invoke-Tool 'ipa' $script:Ipa
        $name = [System.IO.Path]::GetFileNameWithoutExtension($packPath) + $script:Config.sendSuffix + '.ipa'
        $stagePath = Join-Path $env:TEMP $name
        Copy-Item -LiteralPath $packPath -Destination $stagePath -Force

        $size = [math]::Round((Get-Item -LiteralPath $stagePath).Length / 1MB, 2)
        Set-Status "Sending $name ($size MB)..."
        Write-Log "Sending $name ($size MB) via Taildrop..."

        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $tailscale = Get-TailscalePath
        $out = & $tailscale file cp $stagePath "$($device.Target):" 2>&1
        $sw.Stop()

        if ($LASTEXITCODE -ne 0) {
            throw "Taildrop failed: $($out | Out-String).Trim()"
        }

        Write-Log ("Sent in {0:0.0}s -> {1} ({2})" -f $sw.Elapsed.TotalSeconds, $name, $device.Label) 'DarkGreen'
        Set-Status 'Sent'
        Write-Log "On the receiving device: Tailscale > $name" 'DarkGreen'
    } catch {
        Write-Log "Send failed: $($_.Exception.Message)" 'Red'
        Set-Status 'Send failed'
    } finally {
        if ($stagePath -and (Test-Path -LiteralPath $stagePath)) {
            Remove-Item -LiteralPath $stagePath -Force -ErrorAction SilentlyContinue
        }
    }
}

# ---------------------------------------------------------------- actions

function Unpack-Selected {
    if (-not $script:Ipa) { [System.Windows.Forms.MessageBox]::Show('Pick an .ipa first.'); return }
    try {
        $script:WorkDir = Invoke-Tool 'path' $script:Ipa
        Set-Status 'Unpacking...'
        Write-Log "Unpacking $(Split-Path $script:Ipa -Leaf)"
        $extra = if ($freshCheck.Checked) { @('-Force') } else { @() }
        $out = Invoke-Tool 'unpack' $script:Ipa $extra
        foreach ($line in ($out -split "`r?`n")) { if ($line.Trim()) { Write-Log $line.Trim() } }
        Set-Status 'Ready'

        if (-not $openCheck.Checked) {
            Write-Log 'VS Code launch is off - the project is unpacked and ready at the path above.'
        } else {
            $configured = [Environment]::ExpandEnvironmentVariables([string]$script:Config.vscodePath)
            $codePath = Resolve-VSCodePath
            if (-not $codePath) {
                Write-Log "VS Code not found at '$configured' or in a standard install location. The unpack is ready - open the project folder manually." 'DarkOrange'
            } else {
                if ($codePath -ne $configured) {
                    Write-Log "Configured VS Code path was not found; using fallback '$codePath'." 'DarkOrange'
                }
                try {
                    Write-Log 'Opening VS Code...'
                    Start-Process -FilePath $codePath -ArgumentList '--disable-workspace-trust', "`"$script:WorkDir`"" -WindowStyle Hidden
                    Write-Log 'VS Code opened (workspace trust off, so no popup).' 'DarkGreen'
                } catch {
                    Write-Log "Could not open VS Code: $($_.Exception.Message)" 'Red'
                }
            }
        }

        if ($watchCheck.Checked) { Start-Watching }
        $btnRepack.Enabled = $true
    } catch {
        Write-Log "Unpack failed: $($_.Exception.Message)" 'Red'
        Set-Status 'Failed'
    }
}

function Start-Watching {
    Stop-Watching
    $script:Watcher = New-Object System.IO.FileSystemWatcher
    $script:Watcher.Path = $script:WorkDir
    $script:Watcher.IncludeSubdirectories = $true
    $script:Watcher.NotifyFilter = [System.IO.NotifyFilters]'FileName, LastWrite, DirectoryName, Size'
    $handler = { $script:Dirty = $true }
    Register-ObjectEvent -InputObject $script:Watcher -EventName Changed -Action $handler | Out-Null
    Register-ObjectEvent -InputObject $script:Watcher -EventName Created -Action $handler | Out-Null
    Register-ObjectEvent -InputObject $script:Watcher -EventName Deleted -Action $handler | Out-Null
    $script:Watcher.EnableRaisingEvents = $true
    Write-Log 'Watching for saves - every Ctrl+S rebuilds the .ipa.' 'DarkGreen'
}

function Stop-Watching {
    if ($script:Watcher) {
        $script:Watcher.EnableRaisingEvents = $false
        Get-EventSubscriber | Where-Object { $_.SourceObject -eq $script:Watcher } | Unregister-Event -ErrorAction SilentlyContinue
        $script:Watcher.Dispose()
        $script:Watcher = $null
    }
}

function Repack {
    if (-not $script:Ipa) { return $false }
    if ($script:Busy) { return $false }
    $script:Busy = $true
    try {
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        Set-Status 'Repacking...'
        $packPath = Invoke-Tool 'ipa' $script:Ipa
        $null = Invoke-Tool 'pack' $script:Ipa
        $sw.Stop()
        $mb = [math]::Round((Get-Item -LiteralPath $packPath).Length / 1MB, 2)
        Write-Log ("Repacked {0} ({1} MB, {2} ms)" -f (Split-Path $packPath -Leaf), $mb, $sw.ElapsedMilliseconds) 'DarkGreen'
        Set-Status "Repacked at $(Get-Date -Format 'HH:mm:ss')"
        return $true
    } catch {
        Write-Log "Repack failed: $($_.Exception.Message)" 'Red'
        Set-Status 'Repack failed'
        return $false
    } finally {
        $script:Dirty = $false
        $script:Busy = $false
    }
}

function Update-DeviceList {
    param([switch]$Announce)

    $previousTarget = $script:LastDeviceTarget
    if ($deviceCombo.SelectedItem -and $deviceCombo.SelectedItem.Target) {
        $previousTarget = $deviceCombo.SelectedItem.Target
    }
    try {
        $devices = @(Get-TailscaleDevices)
    } catch {
        $script:Devices = @()
        $deviceCombo.BeginUpdate()
        try { $deviceCombo.Items.Clear() } finally { $deviceCombo.EndUpdate() }
        $btnSend.Enabled = $false
        Write-Log "Devices: $($_.Exception.Message)" 'DarkOrange'
        if ($Announce) { Set-Status 'Device refresh failed' }
        return
    }

    $deviceCombo.BeginUpdate()
    try {
        $deviceCombo.Items.Clear()
        foreach ($device in $devices) { [void]$deviceCombo.Items.Add($device) }
    } finally {
        $deviceCombo.EndUpdate()
    }
    $script:Devices = $devices

    $pick = 0
    for ($i = 0; $i -lt $devices.Count; $i++) {
        if ($devices[$i].Target -eq $previousTarget) { $pick = $i; break }
    }
    $deviceCombo.SelectedIndex = $pick
    $script:LastDeviceTarget = $devices[$pick].Target
    $btnSend.Enabled = [bool]($script:Ipa -and $deviceCombo.SelectedItem)
    if ($Announce) {
        Write-Log ("Devices refreshed: {0} online Tailscale target(s)." -f $devices.Count) 'DarkGreen'
    }
}

# ---------------------------------------------------------------- ui

$form = New-Object System.Windows.Forms.Form
$form.Text = $script:Config.appName
$form.ClientSize = New-Object System.Drawing.Size(604, 485)
$form.MinimumSize = New-Object System.Drawing.Size(620, 524)
$form.StartPosition = 'CenterScreen'
$form.AutoScaleMode = [System.Windows.Forms.AutoScaleMode]::Dpi
$form.AutoScaleDimensions = New-Object System.Drawing.SizeF(96, 96)
$form.BackColor = [System.Drawing.Color]::FromArgb(30, 30, 30)
$form.ForeColor = [System.Drawing.Color]::Gainsboro
$form.Font = New-Object System.Drawing.Font('Segoe UI', 9)
$form.Icon = New-Object System.Drawing.Icon((Join-Path $PSScriptRoot $script:Config.icon))

# Anchors do the scaling: the picker and log fill the width, the log fills the
# height, and the right-hand controls stay pinned to the right edge.
$title = New-Object System.Windows.Forms.Label
$title.Text = $script:Config.appName
$title.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 15)
$title.ForeColor = [System.Drawing.Color]::White
$title.AutoSize = $true
$title.Location = New-Object System.Drawing.Point(16, 12)
$form.Controls.Add($title)

$sub = New-Object System.Windows.Forms.Label
$sub.Text = $script:Config.tagline
$sub.ForeColor = [System.Drawing.Color]::FromArgb(150, 150, 150)
$sub.AutoSize = $true
$sub.Location = New-Object System.Drawing.Point(18, 45)
$form.Controls.Add($sub)

$ipaBox = New-Object System.Windows.Forms.TextBox
$ipaBox.Location = New-Object System.Drawing.Point(18, 74)
$ipaBox.Size = New-Object System.Drawing.Size(450, 26)
$ipaBox.Anchor = 'Top, Left, Right'
$ipaBox.ReadOnly = $true
$ipaBox.BackColor = [System.Drawing.Color]::FromArgb(45, 45, 45)
$ipaBox.ForeColor = [System.Drawing.Color]::Gainsboro
$ipaBox.BorderStyle = 'FixedSingle'
$form.Controls.Add($ipaBox)

$btnBrowse = New-Object System.Windows.Forms.Button
$btnBrowse.Text = 'Choose .ipa...'
$btnBrowse.Location = New-Object System.Drawing.Point(476, 73)
$btnBrowse.Size = New-Object System.Drawing.Size(110, 28)
$btnBrowse.Anchor = 'Top, Right'
$btnBrowse.FlatStyle = 'Flat'
$btnBrowse.BackColor = [System.Drawing.Color]::FromArgb(60, 60, 60)
$btnBrowse.ForeColor = [System.Drawing.Color]::White
$form.Controls.Add($btnBrowse)

$deviceLabel = New-Object System.Windows.Forms.Label
$deviceLabel.Text = 'Send to:'
$deviceLabel.AutoSize = $true
$deviceLabel.ForeColor = [System.Drawing.Color]::FromArgb(200, 200, 200)
$deviceLabel.Location = New-Object System.Drawing.Point(18, 110)
$form.Controls.Add($deviceLabel)

$deviceCombo = New-Object System.Windows.Forms.ComboBox
$deviceCombo.Location = New-Object System.Drawing.Point(76, 105)
$deviceCombo.Size = New-Object System.Drawing.Size(382, 26)
$deviceCombo.Anchor = 'Top, Left, Right'
$deviceCombo.DropDownStyle = 'DropDownList'
$deviceCombo.FlatStyle = 'Flat'
$deviceCombo.DisplayMember = 'Label'
$deviceCombo.BackColor = [System.Drawing.Color]::FromArgb(45, 45, 45)
$deviceCombo.ForeColor = [System.Drawing.Color]::White
$deviceCombo.IntegralHeight = $false
$deviceCombo.MaxDropDownItems = 12
$form.Controls.Add($deviceCombo)

$btnRefresh = New-Object System.Windows.Forms.Button
$btnRefresh.Text = 'Refresh'
$btnRefresh.Location = New-Object System.Drawing.Point(464, 104)
$btnRefresh.Size = New-Object System.Drawing.Size(122, 28)
$btnRefresh.Anchor = 'Top, Right'
$btnRefresh.FlatStyle = 'Flat'
$btnRefresh.BackColor = [System.Drawing.Color]::FromArgb(60, 60, 60)
$btnRefresh.ForeColor = [System.Drawing.Color]::White
$form.Controls.Add($btnRefresh)

$btnUnpack = New-Object System.Windows.Forms.Button
$btnUnpack.Text = 'Unpack IPA'
$btnUnpack.Location = New-Object System.Drawing.Point(18, 141)
$btnUnpack.Size = New-Object System.Drawing.Size(132, 34)
$btnUnpack.FlatStyle = 'Flat'
$btnUnpack.BackColor = [System.Drawing.Color]::FromArgb(0, 120, 212)
$btnUnpack.ForeColor = [System.Drawing.Color]::White
$btnUnpack.Enabled = $false
$form.Controls.Add($btnUnpack)

$btnRepack = New-Object System.Windows.Forms.Button
$btnRepack.Text = 'Repack now'
$btnRepack.Location = New-Object System.Drawing.Point(156, 141)
$btnRepack.Size = New-Object System.Drawing.Size(104, 34)
$btnRepack.FlatStyle = 'Flat'
$btnRepack.BackColor = [System.Drawing.Color]::FromArgb(60, 60, 60)
$btnRepack.ForeColor = [System.Drawing.Color]::White
$btnRepack.Enabled = $false
$form.Controls.Add($btnRepack)

$btnSend = New-Object System.Windows.Forms.Button
$btnSend.Text = 'Send via Taildrop'
$btnSend.Location = New-Object System.Drawing.Point(266, 141)
$btnSend.Size = New-Object System.Drawing.Size(140, 34)
$btnSend.FlatStyle = 'Flat'
$btnSend.BackColor = [System.Drawing.Color]::FromArgb(16, 124, 16)
$btnSend.ForeColor = [System.Drawing.Color]::White
$btnSend.Enabled = $false
$form.Controls.Add($btnSend)

$optionsHost = New-Object System.Windows.Forms.Panel
$optionsHost.Location = New-Object System.Drawing.Point(18, 182)
$optionsHost.Size = New-Object System.Drawing.Size(568, 22)
$optionsHost.Anchor = 'Top, Left, Right'
$optionsHost.BackColor = [System.Drawing.Color]::Transparent
$form.Controls.Add($optionsHost)

$options = New-Object System.Windows.Forms.FlowLayoutPanel
$options.Dock = 'Top'
$options.AutoSize = $true
$options.AutoSizeMode = 'GrowAndShrink'
$options.FlowDirection = 'LeftToRight'
$options.WrapContents = $true
$options.BackColor = [System.Drawing.Color]::Transparent
$optionsHost.Controls.Add($options)

$freshCheck = New-Object System.Windows.Forms.CheckBox
$freshCheck.Text = 'Fresh unpack (discard edits)'
$freshCheck.Checked = $false
$freshCheck.AutoSize = $true
$freshCheck.ForeColor = [System.Drawing.Color]::FromArgb(150, 150, 150)
$freshCheck.Margin = New-Object System.Windows.Forms.Padding(0, 0, 18, 0)
$options.Controls.Add($freshCheck)

$openCheck = New-Object System.Windows.Forms.CheckBox
$openCheck.Text = 'Open VS Code after unpack'
$openCheck.Checked = $true
$openCheck.AutoSize = $true
$openCheck.ForeColor = [System.Drawing.Color]::Gainsboro
$openCheck.Margin = New-Object System.Windows.Forms.Padding(0, 0, 18, 0)
$options.Controls.Add($openCheck)

$watchCheck = New-Object System.Windows.Forms.CheckBox
$watchCheck.Text = 'Auto-repack on save'
$watchCheck.Checked = $true
$watchCheck.AutoSize = $true
$watchCheck.ForeColor = [System.Drawing.Color]::Gainsboro
$watchCheck.Margin = New-Object System.Windows.Forms.Padding(0)
$options.Controls.Add($watchCheck)

$log = New-Object System.Windows.Forms.RichTextBox
$log.Location = New-Object System.Drawing.Point(18, 212)
$log.Size = New-Object System.Drawing.Size(568, 210)
$log.Anchor = 'Top, Bottom, Left, Right'
$log.ReadOnly = $true
$log.BackColor = [System.Drawing.Color]::FromArgb(20, 20, 20)
$log.ForeColor = [System.Drawing.Color]::Gainsboro
$log.BorderStyle = 'FixedSingle'
$log.Font = New-Object System.Drawing.Font('Consolas', 9)
$log.ScrollBars = 'Vertical'
$form.Controls.Add($log)

function Update-OptionsLayout {
    $height = [Math]::Max(22, $options.Height)
    if ($optionsHost.Height -ne $height) { $optionsHost.Height = $height }
    $log.Top = $optionsHost.Bottom + 8
}

# Keep the log below the options when the checkbox row wraps in a narrower window.
$options.Add_SizeChanged({ Update-OptionsLayout })

$status = New-Object System.Windows.Forms.Label
$status.Text = 'Ready. Pick an .ipa.'
$status.AutoSize = $true
$status.ForeColor = [System.Drawing.Color]::FromArgb(150, 150, 150)
$status.Location = New-Object System.Drawing.Point(18, 446)
$status.Anchor = 'Bottom, Left'
$form.Controls.Add($status)

$tim = New-Object System.Windows.Forms.Timer
$tim.Interval = 900
$tim.Add_Tick({
    if ($script:Dirty -and -not $script:Busy) { $script:Dirty = $false; Repack }
})

# ---------------------------------------------------------------- wiring

$btnBrowse.Add_Click({
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Filter = 'iOS app archive (*.ipa)|*.ipa|All files (*.*)|*.*'
    $dlg.Title = 'Pick an .ipa'
    if ($dlg.ShowDialog() -eq 'OK') {
        $script:Ipa = $dlg.FileName
        $ipaBox.Text = $script:Ipa
        $script:WorkDir = Invoke-Tool 'path' $script:Ipa
        $btnUnpack.Enabled = $true
        $hasUnpack = [bool]($script:WorkDir -and (Test-Path -LiteralPath (Join-Path $script:WorkDir 'Payload') -PathType Container))
        $btnRepack.Enabled = $hasUnpack
        $btnSend.Enabled = [bool]$deviceCombo.SelectedItem
        Write-Log "Selected $(Split-Path $script:Ipa -Leaf)"
        if ($hasUnpack) { Write-Log 'Already unpacked - Repack / Send are ready.' } else { Write-Log 'Not unpacked yet (or the old unpack is incomplete) - hit Unpack IPA.' }
        if (-not $deviceCombo.SelectedItem) { Write-Log 'No online Tailscale device is selected - press Refresh.' 'DarkOrange' }
    }
})

$btnUnpack.Add_Click({ Unpack-Selected })
$btnRepack.Add_Click({ Repack })
$btnSend.Add_Click({ Send-ToDevice })
$btnRefresh.Add_Click({ Update-DeviceList -Announce })

$deviceCombo.Add_SelectedIndexChanged({
    if ($deviceCombo.SelectedItem) { $script:LastDeviceTarget = $deviceCombo.SelectedItem.Target }
    $btnSend.Enabled = [bool]($script:Ipa -and $deviceCombo.SelectedItem)
})

$watchCheck.Add_CheckedChanged({
    if ($watchCheck.Checked -and $script:WorkDir -and (Test-Path $script:WorkDir)) { Start-Watching }
    elseif (-not $watchCheck.Checked) { Stop-Watching; Write-Log 'Watcher off.' }
})

$form.Add_FormClosing({ Stop-Watching; $tim.Stop() })
$form.Add_Shown({
    Update-OptionsLayout
    Update-DeviceList
})

Write-Log 'Ready.'
Write-Log "Tool: $script:ToolPath"

$tim.Start()
[void]$form.ShowDialog()
