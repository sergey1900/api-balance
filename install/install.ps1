#Requires -Version 5.1
<#
.SYNOPSIS
  API Balance - installer for the Hermes Agent plugin (Windows).

.DESCRIPTION
  Installs BOTH halves of the plugin and turns it on:

    agent-plugin\    -> %HERMES_HOME%\plugins\api-balance\           backend routes
    desktop-plugin\  -> %HERMES_HOME%\desktop-plugins\api-balance\   status-bar chip

  then enables it in plugins.enabled and restarts the gateway.

.PARAMETER Uninstall
  Remove both halves of the plugin.

.PARAMETER DryRun
  Print every action, change nothing.

.PARAMETER HermesHome
  Hermes home to install into. Default: $env:HERMES_HOME, else %USERPROFILE%\.hermes

.PARAMETER Profile
  Install into <home>\profiles\<name> instead of the default profile.

.PARAMETER Source
  Use a local checkout of the repo instead of fetching it.

.PARAMETER Ref
  Git ref to fetch when there is no checkout. Default: master

.PARAMETER NoRestart
  Do not restart the gateway afterwards.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\install\install.ps1

.EXAMPLE
  .\install\install.ps1 -Profile work -DryRun

.EXAMPLE
  .\install\install.ps1 -Uninstall

.NOTES
  Needs Hermes Agent (desktop or CLI) already installed on this machine.
  GITHUB_TOKEN / GH_TOKEN is only needed when this private repo has to be
  downloaded (no local checkout).
#>
[CmdletBinding()]
param(
    [switch]$Uninstall,
    [switch]$DryRun,
    [string]$HermesHome,
    [string]$Profile,
    [string]$Source,
    [string]$Ref = 'master',
    [switch]$NoRestart,
    [switch]$Yes
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$Repo     = if ($env:API_BALANCE_REPO) { $env:API_BALANCE_REPO } else { 'sergey1900/api-balance' }
$PluginId = 'api-balance'
if ($env:API_BALANCE_REF) { $Ref = $env:API_BALANCE_REF }

if ($PSVersionTable.PSVersion.Major -lt 6) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
}

function Write-Step([string]$Text) { Write-Host ''; Write-Host "> $Text" -ForegroundColor Cyan }
function Write-Ok([string]$Text)   { Write-Host "[ok] $Text" -ForegroundColor Green }
function Write-Note([string]$Text) { Write-Host "     $Text" -ForegroundColor DarkGray }
function Write-Warn([string]$Text) { Write-Host "[!!] $Text" -ForegroundColor Yellow }
# Under `irm ... | iex` an `exit` would close the user's shell, so a one-liner run
# throws instead; a normal -File run still ends with exit code 1.
$Script:RunAsFile = [bool]$PSCommandPath
function Fail([string]$Text) {
    Write-Host "[xx] $Text" -ForegroundColor Red
    if ($Script:RunAsFile) { exit 1 }
    throw $Text
}

# Run a scriptblock, or describe it under -DryRun.
function Invoke-Step {
    param([string]$Description, [scriptblock]$Action)
    if ($DryRun) {
        Write-Note "[dry-run] $Description"
        return
    }
    & $Action
}

function Expand-Tilde([string]$Path) {
    if ($Path -eq '~') { return $HOME }
    if ($Path -like '~*') { return ($HOME + $Path.Substring(1)) }
    return $Path
}

# ---- paths ----------------------------------------------------------------

if ($HermesHome) {
    $Home_ = Expand-Tilde $HermesHome
} elseif ($env:HERMES_HOME) {
    $Home_ = Expand-Tilde $env:HERMES_HOME
} else {
    $Home_ = Join-Path $HOME '.hermes'
}
if ($Profile) { $Home_ = Join-Path (Join-Path $Home_ 'profiles') $Profile }

$PkgDir  = Join-Path (Join-Path $Home_ 'plugins') $PluginId
$ChipDir = Join-Path (Join-Path $Home_ 'desktop-plugins') $PluginId

function Find-Hermes {
    $cmd = Get-Command hermes -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $candidates = @()
    if ($env:LOCALAPPDATA) {
        $candidates += (Join-Path $env:LOCALAPPDATA 'hermes\hermes.exe')
        $candidates += (Join-Path $env:LOCALAPPDATA 'Programs\hermes\hermes.exe')
    }
    $candidates += (Join-Path $HOME '.local\bin\hermes.exe')
    $candidates += (Join-Path $Home_ 'bin\hermes.exe')
    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate)) { return $candidate }
    }
    return $null
}
$HermesBin = Find-Hermes

# Repo root of this script: <repo>\install\install.ps1
$RepoRoot = $null
if ($PSScriptRoot) {
    $parent = Split-Path -Parent $PSScriptRoot
    if (Test-Path -LiteralPath (Join-Path $parent 'agent-plugin/plugin.yaml')) { $RepoRoot = $parent }
}

# ---- source: local checkout, or fetch the repo -----------------------------

$Script:TmpDir = $null
function Get-RepoSource {
    $token = if ($env:GITHUB_TOKEN) { $env:GITHUB_TOKEN } elseif ($env:GH_TOKEN) { $env:GH_TOKEN } else { '' }
    $Script:TmpDir = Join-Path ([IO.Path]::GetTempPath()) ("api-balance-" + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $Script:TmpDir -Force | Out-Null
    $zip = Join-Path $Script:TmpDir 'repo.zip'

    $headers = @{ 'User-Agent' = 'api-balance-installer'; 'Accept' = 'application/vnd.github+json' }
    if ($token) {
        $headers['Authorization'] = "Bearer $token"
        $url = "https://api.github.com/repos/$Repo/zipball/$Ref"
    } else {
        $url = "https://codeload.github.com/$Repo/zip/$Ref"
    }

    # -UseBasicParsing exists on Windows PowerShell 5.1 (no IE engine needed);
    # PowerShell 7 dropped it, so it is only passed where it is accepted.
    $request = @{ Uri = $url; Headers = $headers; OutFile = $zip }
    if ($PSVersionTable.PSVersion.Major -lt 6) { $request['UseBasicParsing'] = $true }

    try {
        Invoke-WebRequest @request
    } catch {
        if ($token) {
            Fail "could not download ${Repo}@${Ref} with the given token: $($_.Exception.Message)"
        }
        # Private repo: the published mirror carries the same tree, so a one-liner
        # needs neither a token nor a checkout.
        $mirror = if ($env:API_BALANCE_MIRROR) { $env:API_BALANCE_MIRROR } else { 'https://109.dpdns.org/ab' }
        $fallback = @{ Uri = "$mirror/api-balance.zip"; OutFile = $zip }
        if ($PSVersionTable.PSVersion.Major -lt 6) { $fallback['UseBasicParsing'] = $true }
        try {
            Invoke-WebRequest @fallback
        } catch {
            Fail "could not download ${Repo}@${Ref}: the repo is private and $mirror/api-balance.zip is unreachable. Set GITHUB_TOKEN with Contents: read, or run this from a checkout."
        }
    }

    Expand-Archive -LiteralPath $zip -DestinationPath $Script:TmpDir -Force
    foreach ($dir in Get-ChildItem -LiteralPath $Script:TmpDir -Directory) {
        if (Test-Path -LiteralPath (Join-Path $dir.FullName 'agent-plugin/plugin.yaml')) { return $dir.FullName }
    }
    Fail 'the archive has no agent-plugin\plugin.yaml'
}

if ($Source) {
    $Src = Expand-Tilde $Source
    if (-not (Test-Path -LiteralPath (Join-Path $Src 'agent-plugin/plugin.yaml'))) {
        Fail "-Source $Src is not an api-balance checkout"
    }
} elseif ($RepoRoot) {
    $Src = $RepoRoot
} elseif (Test-Path -LiteralPath (Join-Path (Get-Location).Path 'agent-plugin/plugin.yaml')) {
    $Src = (Get-Location).Path
} else {
    $Src = $null
}

# ---- preflight ------------------------------------------------------------

if (-not $HermesBin -and -not (Test-Path -LiteralPath $Home_)) {
    Fail @"
Hermes Agent not found: no 'hermes' in PATH and no $Home_.
  Install Hermes first (https://hermes-agent.nousresearch.com/docs), or point this
  script at an existing home with -HermesHome 'C:\Users\<you>\.hermes'.
"@
}

function Restart-Gateway {
    if ($NoRestart) { Write-Note 'gateway restart skipped (-NoRestart)'; return }
    if (-not $HermesBin) { Write-Warn 'no hermes CLI found: restart Hermes Desktop yourself so the backend reloads'; return }
    Write-Step 'Restarting the gateway'
    if ($DryRun) { Write-Note "[dry-run] $HermesBin gateway restart -y"; return }
    & $HermesBin gateway restart -y *> $null
    if ($LASTEXITCODE -eq 0) { Write-Ok 'gateway restarted' }
    else { Write-Warn 'gateway restart failed (no service installed?) - start Hermes Desktop and it loads the plugin' }
}

# ---- uninstall ------------------------------------------------------------

if ($Uninstall) {
    Write-Step "Removing API Balance from $Home_"
    if (-not $DryRun -and -not $Yes) {
        $answer = Read-Host "Remove $PkgDir and $ChipDir? [y/N]"
        if ($answer -notmatch '^(y|yes)$') { Fail 'cancelled' }
    }
    if ($HermesBin -and (Test-Path -LiteralPath $PkgDir)) {
        # Handles plugins.enabled bookkeeping and install metadata.
        & $HermesBin plugins remove $PluginId *> $null
    }
    Invoke-Step "Remove-Item $PkgDir -Recurse -Force"  { if (Test-Path -LiteralPath $PkgDir)  { Remove-Item -LiteralPath $PkgDir  -Recurse -Force } }
    Invoke-Step "Remove-Item $ChipDir -Recurse -Force" { if (Test-Path -LiteralPath $ChipDir) { Remove-Item -LiteralPath $ChipDir -Recurse -Force } }
    Write-Ok 'removed'
    Restart-Gateway
    Write-Host ''
    Write-Host 'Hermes Desktop: the chip disappears once the gateway is back. If it lingers,'
    Write-Host 'run Ctrl+K -> Reload desktop plugins.'
    exit 0
}

# ---- install --------------------------------------------------------------

try {
    if (-not $Src) {
        Write-Step "Fetching $Repo@$Ref"
        $Src = Get-RepoSource
        Write-Ok "downloaded to $Src"
    }

    $manifest = Get-Content -LiteralPath (Join-Path $Src 'agent-plugin/plugin.yaml') -Raw
    $Version = 'unknown'
    if ($manifest -match '(?m)^version:\s*"?([^"\r\n]+)"?') { $Version = $Matches[1].Trim() }

    Write-Step "Installing API Balance $Version into $Home_"

    Invoke-Step "New-Item $PkgDir" { New-Item -ItemType Directory -Path $PkgDir -Force | Out-Null }
    Invoke-Step "New-Item $ChipDir" { New-Item -ItemType Directory -Path $ChipDir -Force | Out-Null }

    # Backend half: mirror agent-plugin\ into the package dir. robocopy keeps the
    # target clean and leaves a .git from `hermes plugins install` alone.
    $robocopy = Get-Command robocopy -ErrorAction SilentlyContinue
    if ($robocopy) {
        Invoke-Step "robocopy $Src\agent-plugin $PkgDir" {
            robocopy (Join-Path $Src 'agent-plugin') $PkgDir /MIR /XD .git __pycache__ /NFL /NDL /NJH /NJS /NP | Out-Null
            if ($LASTEXITCODE -ge 8) { Fail "robocopy failed with exit code $LASTEXITCODE" }
            $global:LASTEXITCODE = 0
        }
    } else {
        Invoke-Step "Copy-Item $Src\agent-plugin\* $PkgDir" {
            Copy-Item -Path (Join-Path $Src 'agent-plugin/*') -Destination $PkgDir -Recurse -Force
            Get-ChildItem -LiteralPath $PkgDir -Directory -Filter '__pycache__' -Recurse |
                Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
    Write-Ok "backend  -> $PkgDir"

    # Desktop half: a standalone chip under desktop-plugins\ loads enabled by
    # default; the .hermes-package.json marker would flip it to opt-in.
    Invoke-Step "Copy-Item plugin.js -> $ChipDir" {
        Copy-Item -LiteralPath (Join-Path $Src 'desktop-plugin/plugin.js') -Destination (Join-Path $ChipDir 'plugin.js') -Force
        $marker = Join-Path $ChipDir '.hermes-package.json'
        if (Test-Path -LiteralPath $marker) { Remove-Item -LiteralPath $marker -Force }
    }
    Write-Ok "chip     -> $(Join-Path $ChipDir 'plugin.js')"

    # A plugins\<id>\desktop\ copy would make the loader adopt the folder and
    # leave the chip off until the user toggles it.
    $strayDesktop = Join-Path $PkgDir 'desktop'
    if (Test-Path -LiteralPath $strayDesktop) {
        Write-Warn "removing $strayDesktop (the chip belongs in desktop-plugins, not in the package)"
        Invoke-Step "Remove-Item $strayDesktop -Recurse -Force" { Remove-Item -LiteralPath $strayDesktop -Recurse -Force }
    }

    Write-Step 'Enabling the plugin'
    if ($HermesBin) {
        if ($DryRun) {
            Write-Note "[dry-run] $HermesBin plugins enable $PluginId"
        } else {
            $output = & $HermesBin plugins enable $PluginId 2>&1
            if ($LASTEXITCODE -eq 0) {
                Write-Ok 'enabled in plugins.enabled'
            } else {
                Write-Warn 'could not enable automatically:'
                $output | ForEach-Object { Write-Note "$_" }
                Write-Note "enable it yourself: hermes plugins enable $PluginId"
            }
        }
    } else {
        Write-Warn "no hermes CLI found - add '$PluginId' to plugins.enabled in $(Join-Path $Home_ 'config.yaml') yourself"
    }

    # Post-check: both halves on disk before we restart anything.
    if (-not $DryRun) {
        if (-not (Test-Path -LiteralPath (Join-Path $PkgDir 'plugin.yaml'))) { Fail 'backend half is missing after install' }
        if (-not (Test-Path -LiteralPath (Join-Path $PkgDir 'dashboard/plugin_api.py'))) { Fail 'backend route file is missing after install' }
        if (-not (Test-Path -LiteralPath (Join-Path $ChipDir 'plugin.js'))) { Fail 'desktop chip is missing after install' }
    }

    Restart-Gateway

    Write-Host ''
    if ($DryRun) {
        Write-Note 'Dry run: nothing was changed.'
        return
    }
    Write-Ok "API Balance $Version installed"
    Write-Host ''
    Write-Host 'Next:'
    Write-Host '  1. The chip appears at the right of the status bar (provider + remaining tokens).'
    Write-Host '  2. Click it to refresh; hover for provider, model and spend details.'
    Write-Host '  3. Nothing shows? Restart Hermes Desktop, or Ctrl+K -> Reload desktop plugins.'
    Write-Host '  4. A provider without a balance endpoint is hidden on purpose - no fake zeros.'
}
finally {
    if ($Script:TmpDir -and (Test-Path -LiteralPath $Script:TmpDir)) {
        Remove-Item -LiteralPath $Script:TmpDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}