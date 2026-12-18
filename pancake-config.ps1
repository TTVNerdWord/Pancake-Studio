<#
    Loads pancake.config.json. Every key is required; there are no built-in
    defaults and no fallback when the file is missing or malformed.
#>

function Get-PancakeConfig {
    param([Parameter(Mandatory = $true)][string]$Root)

    $config = Get-Content -LiteralPath (Join-Path $Root 'pancake.config.json') -Raw | ConvertFrom-Json
    foreach ($key in 'appName', 'tagline', 'icon', 'projectFolder', 'projectSuffix', 'sendSuffix', 'vscodePath') {
        if ([string]::IsNullOrWhiteSpace([string]$config.$key)) {
            throw "pancake.config.json is missing '$key'."
        }
    }
    return $config
}

function Resolve-PancakeProjectRoot {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$ProjectFolder
    )

    # Relative folders stay beside the app (the default). Absolute folders and
    # %ENVIRONMENT% variables let the project folder live anywhere.
    $expanded = [Environment]::ExpandEnvironmentVariables($ProjectFolder)
    if (-not [System.IO.Path]::IsPathRooted($expanded)) {
        $expanded = Join-Path $Root $expanded
    }
    $full = [System.IO.Path]::GetFullPath($expanded).TrimEnd('\', '/')
    if ($full -match '^[A-Za-z]:$') { $full += '\' }
    return $full
}
