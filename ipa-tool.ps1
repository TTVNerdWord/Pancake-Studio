<#
.SYNOPSIS
    Edit .ipa files without the unzip / edit / rezip dance.

.DESCRIPTION
    Every archive gets one self-contained project folder:

        <projectFolder>\MyApp-1.0-tweaked\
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
$script:ProjectRoot   = Resolve-PancakeProjectRoot -Root $PSScriptRoot -ProjectFolder $script:Config.projectFolder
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
    # 2) a project folder anywhere under projectFolder holds <name>.json -> use it
    # 3) otherwise the project doesn't exist yet: <projectFolder>\<name>-tweaked
    $full = Get-FullPath $ipa
    $name = [System.IO.Path]::GetFileNameWithoutExtension($full)
    $root = Get-FullPath $script:ProjectRoot
    $rootPrefix = $root.TrimEnd('\') + '\'

    if ($full.StartsWith($rootPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        $rel = $full.Substring($rootPrefix.Length).TrimStart('\')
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

function Get-ProjectFromManifest([string]$metaPath) {
    # The manifest sits inside its project, so resolve from there. The recorded
    # source may point at an old install folder after the app has moved.
    $full = Get-FullPath $metaPath
    $projectDir = [System.IO.Path]::GetDirectoryName($full)
    $name = [System.IO.Path]::GetFileNameWithoutExtension($full)
    $m = Get-Content -LiteralPath $full -Raw | ConvertFrom-Json
    return (New-Project $projectDir $name ([string]$m.source))
}

function Resolve-Project([string]$p) {
    # Accepts the .ipa, the manifest .json, or anything inside a project folder.
    $full = Get-FullPath $p
    $isLeaf = Test-Path -LiteralPath $full -PathType Leaf

    if ($isLeaf -and $full -like '*.ipa') { return Get-ProjectFromIpa $full }

    if ($isLeaf -and $full -like '*.json') {
        $m = Get-Content -LiteralPath $full -Raw | ConvertFrom-Json
        if ($m.source) { return Get-ProjectFromManifest $full }
    }

    # Walk up from whatever was passed until a folder holding one of OUR manifests turns up.
    $probe = if ($isLeaf) { Split-Path $full -Parent } else { $full }
    while ($probe -and (Test-Path -LiteralPath $probe -ErrorAction SilentlyContinue)) {
        foreach ($j in (Get-ChildItem -LiteralPath $probe -Filter *.json -File -ErrorAction SilentlyContinue)) {
            try { $m = Get-Content -LiteralPath $j.FullName -Raw -ErrorAction Stop | ConvertFrom-Json } catch { continue }
            if ($m -and $m.source) { return Get-ProjectFromManifest $j.FullName }
        }
        $parent = Split-Path $probe -Parent
        if (-not $parent -or $parent -eq $probe) { break }
        $probe = $parent
    }

    throw "Don't know which project '$p' belongs to. Pass the .ipa, or a path inside the configured project folder."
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

function Get-UniqueSiblingPath([string]$target, [string]$tag) {
    $parent = [System.IO.Path]::GetDirectoryName($target)
    $leaf = [System.IO.Path]::GetFileName($target)
    do {
        $id = [guid]::NewGuid().ToString('N').Substring(0, 8)
        $candidate = Join-Path $parent (".{0}.{1}-{2}" -f $leaf, $tag, $id)
    } while (Test-Path -LiteralPath $candidate)
    return $candidate
}

function Move-WorkDirAside([string]$workDir) {
    # Prefer a single atomic rename. If another process (often VS Code) has the
    # work folder as its current directory, Windows blocks deleting or renaming
    # the root. Its children can still be moved aside, so keep the root and
    # replace what is inside it instead of deleting the folder first.
    $backup = Get-UniqueSiblingPath $workDir 'old'
    try {
        [System.IO.Directory]::Move($workDir, $backup)
        return [pscustomobject]@{ Backup = $backup; MovedChildren = $false; Children = @() }
    } catch {
        $renameError = $_.Exception.Message
    }

    [System.IO.Directory]::CreateDirectory($backup) | Out-Null
    $moved = New-Object System.Collections.Generic.List[string]
    try {
        foreach ($child in @(Get-ChildItem -LiteralPath $workDir -Force)) {
            $dest = Join-Path $backup $child.Name
            if ($child.PSIsContainer) { [System.IO.Directory]::Move($child.FullName, $dest) }
            else { [System.IO.File]::Move($child.FullName, $dest) }
            $moved.Add($child.Name)
        }
    } catch {
        $moveError = $_.Exception.Message
        for ($i = $moved.Count - 1; $i -ge 0; $i--) {
            $from = Join-Path $backup $moved[$i]
            $to = Join-Path $workDir $moved[$i]
            if (Test-Path -LiteralPath $from -PathType Container) { [System.IO.Directory]::Move($from, $to) }
            elseif (Test-Path -LiteralPath $from) { [System.IO.File]::Move($from, $to) }
        }
        try { [System.IO.Directory]::Delete($backup, $false) } catch { }
        throw "Could not move the old work folder aside: $moveError (renaming it also failed: $renameError)"
    }
    return [pscustomobject]@{ Backup = $backup; MovedChildren = $true; Children = @($moved) }
}

function Undo-WorkDirInstall([string]$staging, [string]$workDir, $old) {
    # Put the newly extracted tree back in staging, then restore the old one.
    [System.IO.Directory]::CreateDirectory($staging) | Out-Null
    if (Test-Path -LiteralPath $workDir) {
        foreach ($child in @(Get-ChildItem -LiteralPath $workDir -Force)) {
            $dest = Join-Path $staging $child.Name
            if ($child.PSIsContainer) { [System.IO.Directory]::Move($child.FullName, $dest) }
            else { [System.IO.File]::Move($child.FullName, $dest) }
        }
    }
    if (-not $old) {
        [System.IO.Directory]::Delete($workDir, $false)
        return
    }
    if ($old.MovedChildren) {
        foreach ($name in $old.Children) {
            $from = Join-Path $old.Backup $name
            $to = Join-Path $workDir $name
            if (Test-Path -LiteralPath $from -PathType Container) { [System.IO.Directory]::Move($from, $to) }
            else { [System.IO.File]::Move($from, $to) }
        }
        [System.IO.Directory]::Delete($old.Backup, $false)
    } else {
        [System.IO.Directory]::Move($old.Backup, $workDir)
    }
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
            try { $apps = Test-IpaLayout $proj.WorkDir }
            catch { throw "The existing unpack is incomplete: $($_.Exception.Message) Turn on 'Fresh unpack' and click again to replace it." }
            Write-Host "Already unpacked: $($proj.WorkDir)"
            Write-Host "  app     $($apps[0].Name)"
            Write-Host "  (nothing touched - use -Force to re-extract and discard edits)"
            return
        }
    }

    if (-not (Test-Path -LiteralPath $proj.ProjectDir)) { New-Item -ItemType Directory -Path $proj.ProjectDir -Force | Out-Null }

    $attrs = @{}
    $zip = [System.IO.Compression.ZipFile]::OpenRead($ipa)
    try {
        foreach ($e in $zip.Entries) { if ($e.FullName) { $attrs[$e.FullName] = [int]$e.ExternalAttributes } }
    } finally { $zip.Dispose() }

    # Extract and validate a fresh tree in staging first. The live work folder
    # is only swapped once the new tree is known to be complete, so a failed
    # fresh unpack can no longer leave an empty folder that repack cannot use.
    $staging = Get-UniqueSiblingPath $proj.WorkDir 'unpack'
    $old = $null
    $swapped = $false
    try {
        [System.IO.Compression.ZipFile]::ExtractToDirectory($ipa, $staging)
        $apps = Test-IpaLayout $staging
        $appName = $apps[0].Name

        # Give the project its own copy of the archive only after it has been
        # validated; a bad archive must not overwrite the existing project copy.
        if ((Get-FullPath $proj.Ipa) -ne (Get-FullPath $ipa)) {
            Copy-Item -LiteralPath $ipa -Destination $proj.Ipa -Force
        }

        if (Test-Path -LiteralPath $proj.WorkDir) {
            $old = Move-WorkDirAside $proj.WorkDir
            $swapped = $true
        }
        if ($old -and $old.MovedChildren) {
            # The root itself is locked, so move the new children into it.
            foreach ($child in @(Get-ChildItem -LiteralPath $staging -Force)) {
                $dest = Join-Path $proj.WorkDir $child.Name
                if ($child.PSIsContainer) { [System.IO.Directory]::Move($child.FullName, $dest) }
                else { [System.IO.File]::Move($child.FullName, $dest) }
            }
            [System.IO.Directory]::Delete($staging, $false)
        } else {
            $swapped = $true
            [System.IO.Directory]::Move($staging, $proj.WorkDir)
        }

        $manifest = [ordered]@{
            source = $proj.Ipa
            attrs  = $attrs
        }
        ($manifest | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath $proj.Meta -Encoding UTF8
    } catch {
        $failure = $_
        if ($swapped) {
            try { Undo-WorkDirInstall $staging $proj.WorkDir $old }
            catch { Write-Warning "Could not restore the previous work folder: $($_.Exception.Message)" }
        }
        if (Test-Path -LiteralPath $staging) {
            Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction SilentlyContinue
        }
        throw $failure
    }

    if ($old) {
        try { Remove-Item -LiteralPath $old.Backup -Recurse -Force -ErrorAction Stop }
        catch {
            Write-Warning "Fresh unpack finished, but the previous copy is still in use and was left at $($old.Backup). Close anything using it and delete that folder later."
        }
    }

    Write-Host "Unpacked  $($proj.Ipa)"
    Write-Host "  project $($proj.ProjectDir)"
    Write-Host "  app     $appName"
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
