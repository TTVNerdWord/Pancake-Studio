<#
.SYNOPSIS
    Edit .ipa files without the unzip / edit / rezip dance.

.DESCRIPTION
    Every archive gets one self-contained project folder:

        <this folder>\IPAs\MyApp-1.0-tweaked\
            MyApp-1.0.ipa               <- the archive being edited
            MyApp-1.0.json              <- manifest (source + original file modes)
            MyApp-1.0\                  <- the unpacked app
                Payload\App.app\...

    Unpacking copies the .ipa into its project folder (the original stays where it was).
    Packing rezips that project copy.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [ValidateSet('unpack', 'pack', 'watch', 'path', 'ipa')]
    [string]$Action,

    [Parameter(Mandatory = $true, Position = 1)]
    [string]$Path,

    # unpack: re-extract from the archive, discarding any edits in the work folder.
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

. (Join-Path $PSScriptRoot 'pancake-config.ps1')
$script:Config        = Get-PancakeConfig -Root $PSScriptRoot
$script:ProjectRoot   = Join-Path $PSScriptRoot $script:Config.projectFolder
$script:ProjectSuffix = $script:Config.projectSuffix

# ---------------------------------------------------------------- helpers

function Get-FullPath([string]$p) {
    if ([System.IO.Path]::IsPathRooted($p)) { return [System.IO.Path]::GetFullPath($p) }
    return [System.IO.Path]::GetFullPath((Join-Path (Get-Location).Path $p))
}

function New-Project([string]$projectDir, [string]$name, [string]$ipaPath) {
    [pscustomobject]@{
        ProjectDir = $projectDir
        Name       = $name
        Ipa        = (Join-Path $projectDir "$name.ipa")
        Meta       = (Join-Path $projectDir "$name.json")
        WorkDir    = (Join-Path $projectDir $name)
        Source     = $ipaPath
    }
}

function Get-ProjectFromIpa([string]$ipa) {
    # 1) the .ipa already sits inside a project folder -> that's the project
    # 2) a project folder anywhere under IPAs\ holds <name>.json -> use it
    # 3) otherwise the project doesn't exist yet: IPAs\<name>-tweaked
    $full = Get-FullPath $ipa
    $name = [System.IO.Path]::GetFileNameWithoutExtension($full)
    $root = (Get-FullPath $script:ProjectRoot).TrimEnd('\')

    if ($full.StartsWith($root + '\', [System.StringComparison]::OrdinalIgnoreCase)) {
        $rel = $full.Substring($root.Length).TrimStart('\')
        $projName = ($rel -split '[\\/]')[0]
        $projDir = Join-Path $root $projName
        $p = New-Project $projDir $name $full
        if (-not (Test-Path -LiteralPath $p.Ipa)) { $p.Ipa = $full }
        return $p
    }

    if (Test-Path -LiteralPath $root) {
        $hit = Get-ChildItem -LiteralPath $root -Directory -Force -ErrorAction SilentlyContinue |
               Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName "$name.json") } |
               Select-Object -First 1
        if ($hit) {
            return (New-Project $hit.FullName $name $full)
        }
    }

    $def = Join-Path $root ("$name$($script:ProjectSuffix)")
    return (New-Project $def $name $full)
}

function Resolve-Project([string]$p) {
    # Accepts the .ipa, the manifest .json, or anything inside a project folder.
    $full = Get-FullPath $p
    $isLeaf = Test-Path -LiteralPath $full -PathType Leaf

    if ($isLeaf -and $full -like '*.ipa') { return Get-ProjectFromIpa $full }

    if ($isLeaf -and $full -like '*.json') {
        $m = Get-Content -LiteralPath $full -Raw | ConvertFrom-Json
        if ($m.source) { return Get-ProjectFromIpa $m.source }
    }

    # Walk up from whatever was passed until a folder holding one of OUR manifests turns up.
    $probe = if ($isLeaf) { Split-Path $full -Parent } else { $full }
    while ($probe -and (Test-Path -LiteralPath $probe -ErrorAction SilentlyContinue)) {
        foreach ($j in (Get-ChildItem -LiteralPath $probe -Filter *.json -File -ErrorAction SilentlyContinue)) {
            try { $m = Get-Content -LiteralPath $j.FullName -Raw -ErrorAction Stop | ConvertFrom-Json } catch { continue }
            if ($m -and $m.source) { return Get-ProjectFromIpa $m.source }
        }
        $parent = Split-Path $probe -Parent
        if (-not $parent -or $parent -eq $probe) { break }
        $probe = $parent
    }

    throw "Don't know which project '$p' belongs to. Pass the .ipa, or a path inside IPAs\<project>\."
}

function Read-Manifest([string]$metaPath) {
    if (-not (Test-Path -LiteralPath $metaPath)) { throw "Missing manifest: $metaPath - run 'unpack' first." }
    $json = Get-Content -LiteralPath $metaPath -Raw | ConvertFrom-Json
    $attrs = @{}
    if ($json -and $json.attrs) {
        foreach ($p in $json.attrs.PSObject.Properties) { $attrs[$p.Name] = [int]$p.Value }
    }
    return $attrs
}

function Test-IpaLayout([string]$dir) {
    $payload = Join-Path $dir 'Payload'
    if (-not (Test-Path -LiteralPath $payload)) { throw "Not a valid IPA layout: no 'Payload' folder in $dir" }
    $apps = Get-ChildItem -LiteralPath $payload -Directory | Where-Object { $_.Name -like '*.app' }
    if (-not $apps) { throw "Not a valid IPA layout: Payload contains no *.app bundle" }
    return $apps
}

function New-IpaArchive([string]$sourceDir, [string]$zipPath, [hashtable]$attrs) {
    if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }

    $root = (Resolve-Path -LiteralPath $sourceDir).Path.TrimEnd('\', '/')
    $stream = [System.IO.File]::Open($zipPath, [System.IO.FileMode]::CreateNew)
    try {
        $zip = New-Object System.IO.Compression.ZipArchive($stream, [System.IO.Compression.ZipArchiveMode]::Create)
        try {
            $dirMode  = [Convert]::ToInt32('40755', 8) -shl 16
            $fileType = [Convert]::ToInt32('100000', 8)
            $mode644  = [Convert]::ToInt32('644', 8)
            $mode755  = [Convert]::ToInt32('755', 8)

            foreach ($d in Get-ChildItem -LiteralPath $root -Recurse -Force -Directory) {
                $rel = $d.FullName.Substring($root.Length + 1).Replace('\', '/') + '/'
                $entry = $zip.CreateEntry($rel, [System.IO.Compression.CompressionLevel]::NoCompression)
                $entry.ExternalAttributes = if ($attrs.ContainsKey($rel)) { $attrs[$rel] } else { $dirMode }
            }

            foreach ($f in Get-ChildItem -LiteralPath $root -Recurse -Force -File) {
                $rel = $f.FullName.Substring($root.Length + 1).Replace('\', '/')
                $entry = $zip.CreateEntry($rel, [System.IO.Compression.CompressionLevel]::Optimal)
                $entry.LastWriteTime = $f.LastWriteTime
                if ($attrs.ContainsKey($rel)) {
                    $entry.ExternalAttributes = $attrs[$rel]
                } else {
                    $isExecutable = (-not [System.IO.Path]::GetFileName($rel).Contains('.')) -or $rel.EndsWith('.dylib')
                    $mode = if ($isExecutable) { $mode755 } else { $mode644 }
                    $entry.ExternalAttributes = ($fileType -bor $mode) -shl 16
                }
                $out = $entry.Open()
                try {
                    $in = [System.IO.File]::OpenRead($f.FullName)
                    try { $in.CopyTo($out) } finally { $in.Dispose() }
                } finally { $out.Dispose() }
            }
        } finally { $zip.Dispose() }
    } finally {
        $stream.Dispose()
    }
}

# ---------------------------------------------------------------- actions

function Invoke-Unpack([string]$ipa) {
    if (-not (Test-Path -LiteralPath $ipa)) { throw "No such file: $ipa" }
    $proj = Get-ProjectFromIpa $ipa

    if (Test-Path -LiteralPath $proj.WorkDir) {
        if (-not $Force) {
            $apps = Test-IpaLayout $proj.WorkDir
            Write-Host "Already unpacked: $($proj.WorkDir)"
            Write-Host "  app     $($apps[0].Name)"
            Write-Host "  (nothing touched - use -Force to re-extract and discard edits)"
            return
        }
        Remove-Item -LiteralPath $proj.WorkDir -Recurse -Force
    }

    if (-not (Test-Path -LiteralPath $proj.ProjectDir)) { New-Item -ItemType Directory -Path $proj.ProjectDir -Force | Out-Null }

    # Give the project its own copy of the archive; the original stays put.
    if ((Get-FullPath $proj.Ipa) -ne (Get-FullPath $ipa)) {
        Copy-Item -LiteralPath $ipa -Destination $proj.Ipa -Force
    }

    $attrs = @{}
    $zip = [System.IO.Compression.ZipFile]::OpenRead($proj.Ipa)
    try {
        foreach ($e in $zip.Entries) { if ($e.FullName) { $attrs[$e.FullName] = [int]$e.ExternalAttributes } }
    } finally { $zip.Dispose() }

    [System.IO.Compression.ZipFile]::ExtractToDirectory($proj.Ipa, $proj.WorkDir)

    $manifest = [ordered]@{
        source = $proj.Ipa
        attrs  = $attrs
    }
    ($manifest | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath $proj.Meta -Encoding UTF8

    $apps = Test-IpaLayout $proj.WorkDir
    Write-Host "Unpacked  $($proj.Ipa)"
    Write-Host "  project $($proj.ProjectDir)"
    Write-Host "  app     $($apps[0].Name)"
    Write-Host ""
    Write-Host "Edit under $($proj.WorkDir)\Payload\ then pack again."
}

function Invoke-Pack([string]$target) {
    $proj = Resolve-Project $target
    if (-not (Test-Path -LiteralPath $proj.WorkDir)) { throw "No unpacked folder at $($proj.WorkDir) - run 'unpack' first." }
    $null = Test-IpaLayout $proj.WorkDir

    $outPath = $proj.Ipa
    $attrs = Read-Manifest $proj.Meta
    $tmp = "$outPath.tmp"

    try {
        New-IpaArchive $proj.WorkDir $tmp $attrs
    } catch {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force }
        throw
    }

    if (Test-Path -LiteralPath $outPath) {
        Copy-Item -LiteralPath $outPath -Destination "$outPath.bak" -Force
    }
    Move-Item -LiteralPath $tmp -Destination $outPath -Force

    $size = [math]::Round((Get-Item -LiteralPath $outPath).Length / 1MB, 2)
    Write-Host ("Packed    {0} ({1} MB)" -f $outPath, $size)
}

function Invoke-Watch([string]$target) {
    $proj = Resolve-Project $target
    if (-not (Test-Path -LiteralPath $proj.WorkDir)) { throw "No unpacked folder at $($proj.WorkDir) - run 'unpack' first." }
    $null = Test-IpaLayout $proj.WorkDir

    Write-Host "Watching  $($proj.WorkDir)"
    Write-Host "Saving any file repacks it into $($proj.Ipa) (Ctrl+C to stop)."

    $fsw = New-Object System.IO.FileSystemWatcher
    $fsw.Path = (Resolve-Path -LiteralPath $proj.WorkDir).Path
    $fsw.IncludeSubdirectories = $true
    $fsw.NotifyFilter = [System.IO.NotifyFilters]'FileName, LastWrite, DirectoryName, Size'
    $fsw.EnableRaisingEvents = $true

    $last = [datetime]::MinValue
    $pending = $false
    while ($true) {
        $changed = $fsw.WaitForChanged([System.IO.WatcherChangeTypes]::All, 250)
        if (-not $changed.TimedOut) { $pending = $true; $last = Get-Date }
        if ($pending -and ((Get-Date) - $last).TotalMilliseconds -ge 700) {
            $pending = $false
            try {
                $sw = [System.Diagnostics.Stopwatch]::StartNew()
                Invoke-Pack $proj.Ipa
                Write-Host ("  rebuilt in {0} ms" -f $sw.ElapsedMilliseconds)
            } catch {
                Write-Warning "Repack failed: $($_.Exception.Message)"
            }
        }
    }
}

switch ($Action) {
    'unpack' { Invoke-Unpack (Get-FullPath $Path) }
    'pack'   { Invoke-Pack   $Path }
    'watch'  { Invoke-Watch  $Path }
    'path'   { Write-Output (Resolve-Project $Path).WorkDir }
    'ipa'    { Write-Output (Resolve-Project $Path).Ipa }
}
