<#
.SYNOPSIS
    Points the Microsoft sign-in hostnames at this machine, for the local lab.

.DESCRIPTION
    Adds entries to the Windows hosts file so the Microsoft hostnames the
    plugin talks to resolve to the loopback address, where the mock identity
    provider is listening:

        login.microsoftonline.com
        graph.microsoft.com
        graph.microsoftonline.com

    Keeping the real hostnames means the plugin's tenant, client and redirect
    settings need no changes for the lab. The only thing that changes is where
    the name resolves to.

    The script is idempotent. A hostname already mapped to the target address
    is left alone, and the file is only written when something is missing. A
    timestamped backup of the hosts file is taken before the first change, and
    the DNS resolver cache is flushed at the end.

    It needs an elevated PowerShell window: the hosts file is only writable by
    an administrator.

.PARAMETER Address
    The address the hostnames should resolve to. Loopback by default.

.PARAMETER HostNames
    The hostnames to map. Override only if your mock provider answers on
    different names.

.EXAMPLE
    .\setup\hosts.ps1

.EXAMPLE
    .\setup\hosts.ps1 -Address 127.0.0.1

.NOTES
    Undo: delete the lines between the two "mattermost-oauth-state-lab" marker
    comments, or restore the backup file the script printed. See setup/README.md.
#>
[CmdletBinding()]
param(
    [string]$Address = '127.0.0.1',
    [string[]]$HostNames = @(
        'login.microsoftonline.com',
        'graph.microsoft.com',
        'graph.microsoftonline.com'
    )
)

$ErrorActionPreference = 'Stop'

# --- Refuse to run without elevation -------------------------------------
$currentIdentity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($currentIdentity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host 'This script needs an elevated PowerShell window.' -ForegroundColor Red
    Write-Host 'Right-click PowerShell, choose "Run as Administrator", then run it again.'
    exit 1
}

$hostsPath = Join-Path $env:SystemRoot 'System32\drivers\etc\hosts'
if (-not (Test-Path -LiteralPath $hostsPath)) {
    Write-Host "Could not find the hosts file at $hostsPath" -ForegroundColor Red
    exit 1
}

$startMarker = '# --- mattermost-oauth-state-lab (managed block, safe to delete) ---'
$endMarker   = '# --- end mattermost-oauth-state-lab ---'

$lines = @(Get-Content -LiteralPath $hostsPath)

# --- Work out what is missing --------------------------------------------
$missing = New-Object System.Collections.Generic.List[string]

foreach ($name in $HostNames) {
    $alreadyMapped = $false
    foreach ($line in $lines) {
        $trimmed = $line.Trim()
        if ($trimmed.Length -eq 0 -or $trimmed.StartsWith('#')) { continue }

        $parts = $trimmed -split '\s+'
        if ($parts.Count -ge 2 -and $parts[0] -eq $Address) {
            if ($parts[1..($parts.Count - 1)] -contains $name) {
                $alreadyMapped = $true
                break
            }
        }
    }

    if ($alreadyMapped) {
        Write-Host ("already present : {0} -> {1}" -f $name, $Address) -ForegroundColor DarkGray
    }
    else {
        Write-Host ("will add        : {0} -> {1}" -f $name, $Address) -ForegroundColor Yellow
        $missing.Add($name)
    }
}

if ($missing.Count -eq 0) {
    Write-Host ''
    Write-Host 'Nothing to do: every hostname already points at the lab.' -ForegroundColor Green
    exit 0
}

# --- Back up, then append the managed block ------------------------------
$backupPath = "$hostsPath.lab-backup-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
Copy-Item -LiteralPath $hostsPath -Destination $backupPath -Force
Write-Host ''
Write-Host "Backup of the hosts file: $backupPath"

$block = @()
$block += ''
$block += $startMarker
foreach ($name in $missing) {
    $block += "$Address`t$name"
}
$block += $endMarker

Add-Content -LiteralPath $hostsPath -Value $block -Encoding ASCII
Write-Host 'Entries added to the hosts file.' -ForegroundColor Green

# --- Flush the resolver cache so the new entries take effect -------------
Write-Host 'Flushing the DNS resolver cache...'
ipconfig /flushdns | Out-Null

# --- Report what the names resolve to now --------------------------------
Write-Host ''
Write-Host 'Resolution check:'
foreach ($name in $HostNames) {
    $addresses = @()
    try {
        $addresses = @([System.Net.Dns]::GetHostAddresses($name) | ForEach-Object { $_.IPAddressToString })
    }
    catch {
        $addresses = @()
    }

    if ($addresses -contains $Address) {
        Write-Host ("  ok    {0} -> {1}" -f $name, ($addresses -join ', ')) -ForegroundColor Green
    }
    else {
        $shown = if ($addresses.Count -gt 0) { $addresses -join ', ' } else { 'no answer' }
        Write-Host ("  check {0} -> {1}" -f $name, $shown) -ForegroundColor Yellow
    }
}

Write-Host ''
Write-Host 'Done. To undo, delete the lines between the two lab markers, or restore the backup above.'
