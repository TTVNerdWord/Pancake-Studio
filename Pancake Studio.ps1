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

function Get-TailscalePhone {
    # Any online iOS peer on whichever Tailscale network this PC is signed into.
    if (-not (Get-Command tailscale -ErrorAction SilentlyContinue)) {
        throw 'Tailscale is not installed or not on PATH.'
    }
    $ts = tailscale status --json 2>$null | ConvertFrom-Json
    if ($LASTEXITCODE -ne 0 -or -not $ts -or $ts.BackendState -ne 'Running') {
        throw 'Tailscale is not running on this PC.'
    }
    if (-not $ts.Peer) {
        throw 'No online iPhone found on your Tailscale network.'
    }

    $phone = @($ts.Peer.PSObject.Properties.Value |
        Where-Object { $_.OS -eq 'iOS' -and $_.Online -and $_.TailscaleIPs } |
        Select-Object -First 1)
    if (-not $phone) {
        throw 'No online iPhone found on your Tailscale network.'
    }
    return $phone
}

function Get-PhoneAddress($phone) {
    $v4 = @($phone.TailscaleIPs | Where-Object { $_ -match '^\d{1,3}(\.\d{1,3}){3}$' })
    if (-not $v4) { throw "Tailscale reported no IPv4 address for $($phone.HostName)." }
    return $v4[0]
}

function Send-ToPhone {
    if (-not $script:Ipa) { return }
    $stagePath = $null
    try {
        Set-Status 'Checking Tailscale...'
        $phone = Get-TailscalePhone
        $ip = Get-PhoneAddress $phone
        Write-Log "Phone found on Tailscale: $($phone.HostName) ($ip)"

        Set-Status 'Repacking before send...'
        Repack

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
        $out = & tailscale file cp $stagePath "${ip}:" 2>&1
        $sw.Stop()

        if ($LASTEXITCODE -ne 0) {
            throw "Taildrop failed: $($out | Out-String).Trim()"
        }

        Write-Log ("Sent in {0:0.0}s -> {1}" -f $sw.Elapsed.TotalSeconds, $name) 'DarkGreen'
        Set-Status 'Sent'
        Write-Log "On the phone: Files > On My iPhone > Tailscale > $name" 'DarkGreen'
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

function Unpack-And-Open {
    if (-not $script:Ipa) { [System.Windows.Forms.MessageBox]::Show('Pick an .ipa first.'); return }
    try {
        $script:WorkDir = Invoke-Tool 'path' $script:Ipa
        Set-Status 'Unpacking...'
        Write-Log "Unpacking $(Split-Path $script:Ipa -Leaf)"
        $extra = if ($freshCheck.Checked) { @('-Force') } else { @() }
        $out = Invoke-Tool 'unpack' $script:Ipa $extra
        foreach ($line in ($out -split "`r?`n")) { if ($line.Trim()) { Write-Log $line.Trim() } }
        Set-Status 'Ready'

        $codePath = [Environment]::ExpandEnvironmentVariables($script:Config.vscodePath)
        if (-not (Test-Path -LiteralPath $codePath -PathType Leaf)) {
            Write-Log "VS Code not found at '$codePath' - check vscodePath in pancake.config.json." 'DarkOrange'
        } else {
            try {
                Write-Log 'Opening VS Code...'
                Start-Process -FilePath $codePath -ArgumentList '--disable-workspace-trust', "`"$script:WorkDir`"" -WindowStyle Hidden
                Write-Log 'VS Code opened (workspace trust off, so no popup).' 'DarkGreen'
            } catch {
                Write-Log "Could not open VS Code: $($_.Exception.Message)" 'Red'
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
    if (-not $script:Ipa) { return }
    if ($script:Busy) { return }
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
    } catch {
        Write-Log "Repack failed: $($_.Exception.Message)" 'Red'
        Set-Status 'Repack failed'
    } finally {
        $script:Dirty = $false
        $script:Busy = $false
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

$btnOpen = New-Object System.Windows.Forms.Button
$btnOpen.Text = 'Unpack + Open in VS Code'
$btnOpen.Location = New-Object System.Drawing.Point(18, 112)
$btnOpen.Size = New-Object System.Drawing.Size(184, 34)
$btnOpen.FlatStyle = 'Flat'
$btnOpen.BackColor = [System.Drawing.Color]::FromArgb(0, 120, 212)
$btnOpen.ForeColor = [System.Drawing.Color]::White
$btnOpen.Enabled = $false
$form.Controls.Add($btnOpen)

$btnRepack = New-Object System.Windows.Forms.Button
$btnRepack.Text = 'Repack now'
$btnRepack.Location = New-Object System.Drawing.Point(208, 112)
$btnRepack.Size = New-Object System.Drawing.Size(96, 34)
$btnRepack.FlatStyle = 'Flat'
$btnRepack.BackColor = [System.Drawing.Color]::FromArgb(60, 60, 60)
$btnRepack.ForeColor = [System.Drawing.Color]::White
$btnRepack.Enabled = $false
$form.Controls.Add($btnRepack)

$btnSend = New-Object System.Windows.Forms.Button
$btnSend.Text = 'Send to iPhone'
$btnSend.Location = New-Object System.Drawing.Point(310, 112)
$btnSend.Size = New-Object System.Drawing.Size(132, 34)
$btnSend.FlatStyle = 'Flat'
$btnSend.BackColor = [System.Drawing.Color]::FromArgb(16, 124, 16)
$btnSend.ForeColor = [System.Drawing.Color]::White
$btnSend.Enabled = $false
$form.Controls.Add($btnSend)

$options = New-Object System.Windows.Forms.FlowLayoutPanel
$options.Location = New-Object System.Drawing.Point(18, 151)
$options.Size = New-Object System.Drawing.Size(568, 22)
$options.Anchor = 'Top, Left, Right'
$options.FlowDirection = 'LeftToRight'
$options.WrapContents = $true
$options.BackColor = [System.Drawing.Color]::Transparent
$form.Controls.Add($options)

$freshCheck = New-Object System.Windows.Forms.CheckBox
$freshCheck.Text = 'Fresh unpack (throws away edits)'
$freshCheck.Checked = $false
$freshCheck.AutoSize = $true
$freshCheck.ForeColor = [System.Drawing.Color]::FromArgb(150, 150, 150)
$freshCheck.Margin = New-Object System.Windows.Forms.Padding(0, 0, 24, 0)
$options.Controls.Add($freshCheck)

$watchCheck = New-Object System.Windows.Forms.CheckBox
$watchCheck.Text = 'Auto-repack on save'
$watchCheck.Checked = $true
$watchCheck.AutoSize = $true
$watchCheck.ForeColor = [System.Drawing.Color]::Gainsboro
$watchCheck.Margin = New-Object System.Windows.Forms.Padding(0)
$options.Controls.Add($watchCheck)

$log = New-Object System.Windows.Forms.RichTextBox
$log.Location = New-Object System.Drawing.Point(18, 182)
$log.Size = New-Object System.Drawing.Size(568, 240)
$log.Anchor = 'Top, Bottom, Left, Right'
$log.ReadOnly = $true
$log.BackColor = [System.Drawing.Color]::FromArgb(20, 20, 20)
$log.ForeColor = [System.Drawing.Color]::Gainsboro
$log.BorderStyle = 'FixedSingle'
$log.Font = New-Object System.Drawing.Font('Consolas', 9)
$log.ScrollBars = 'Vertical'
$form.Controls.Add($log)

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
        $btnOpen.Enabled = $true
        $hasUnpack = [bool]($script:WorkDir -and (Test-Path -LiteralPath (Join-Path $script:WorkDir 'Payload') -PathType Container))
        $btnRepack.Enabled = $hasUnpack
        $btnSend.Enabled = $true   # sending never needs the work folder
        Write-Log "Selected $(Split-Path $script:Ipa -Leaf)"
        if ($hasUnpack) { Write-Log 'Already unpacked - Repack / Send are ready.' } else { Write-Log 'Not unpacked yet (or the old unpack is incomplete) - hit Unpack + Open in VS Code.' }
    }
})

$btnOpen.Add_Click({ Unpack-And-Open })
$btnRepack.Add_Click({ Repack })
$btnSend.Add_Click({ Send-ToPhone })

$watchCheck.Add_CheckedChanged({
    if ($watchCheck.Checked -and $script:WorkDir -and (Test-Path $script:WorkDir)) { Start-Watching }
    elseif (-not $watchCheck.Checked) { Stop-Watching; Write-Log 'Watcher off.' }
})

$form.Add_FormClosing({ Stop-Watching; $tim.Stop() })

Write-Log 'Ready.'
Write-Log "Tool: $script:ToolPath"

$tim.Start()
[void]$form.ShowDialog()
