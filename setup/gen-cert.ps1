<#
.SYNOPSIS
    Generates the lab certificate authority and the mock identity provider's
    server certificate.

.DESCRIPTION
    Creates four files in -OutDir (certs\ by default):

      mattermost-lab-ca.crt   the CA certificate, PEM. This is the file
                              setup/trust-ca.ps1 imports.
      mattermost-lab-ca.key   the CA private key, PEM. Used to sign the server
                              certificate and for nothing else.
      server.crt              the server certificate, PEM, with
                              login.microsoftonline.com, graph.microsoft.com
                              and graph.microsoftonline.com as subject
                              alternative names.
      server.key              the server private key, PEM.

    mock_idp.py loads its certificate from the absolute paths /certs/server.crt
    and /certs/server.key, so the folder holding these files has to be mounted
    at /certs when the provider runs. The docker command for that is printed at
    the end of this script and written down in mock-idp/README.md.

    The private keys are for this machine only. They are covered by .gitignore
    and must never be committed or shared.

    Needs OpenSSL. Git for Windows ships a copy, and this script looks there if
    openssl is not on the PATH.

.PARAMETER OutDir
    Where to write the files. Defaults to the certs folder at the repository
    root.

.PARAMETER Days
    Validity of the CA and the server certificate, in days.

.PARAMETER CaCommonName
    Common name of the CA. setup/README.md refers to it by this name.

.PARAMETER Force
    Overwrite files that already exist.

.EXAMPLE
    .\setup\gen-cert.ps1

.EXAMPLE
    .\setup\gen-cert.ps1 -OutDir C:\lab\certs -Force

.NOTES
    The CA key and the server key are secrets. Keep them out of the repository,
    out of chat, and off any machine but this one.
#>
[CmdletBinding()]
param(
    [string]$OutDir = (Join-Path (Split-Path -Parent $PSScriptRoot) 'certs'),
    [int]$Days = 825,
    [string]$CaCommonName = 'Mattermost Lab CA',
    [switch]$Force
)

$ErrorActionPreference = 'Stop'

$OutDir = [System.IO.Path]::GetFullPath($OutDir)

# --- Find OpenSSL ---------------------------------------------------------
function Resolve-OpenSsl {
    $onPath = Get-Command openssl -ErrorAction SilentlyContinue
    if ($onPath) { return $onPath.Source }

    $candidates = @(
        (Join-Path $env:ProgramFiles 'Git\usr\bin\openssl.exe'),
        (Join-Path ${env:ProgramFiles(x86)} 'Git\usr\bin\openssl.exe'),
        (Join-Path $env:LOCALAPPDATA 'Programs\Git\usr\bin\openssl.exe')
    )
    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate)) { return $candidate }
    }
    return $null
}

$openssl = Resolve-OpenSsl
if (-not $openssl) {
    Write-Host 'OpenSSL was not found.' -ForegroundColor Red
    Write-Host 'Install Git for Windows (which includes it) or OpenSSL itself, then run this again.'
    Write-Host 'Git for Windows: https://git-scm.com/download/win'
    exit 1
}

Write-Host "Using OpenSSL: $openssl"

# --- Target files ---------------------------------------------------------
$caKeyPath    = Join-Path $OutDir 'mattermost-lab-ca.key'
$caCertPath   = Join-Path $OutDir 'mattermost-lab-ca.crt'
$serverKeyPath = Join-Path $OutDir 'server.key'
$serverCertPath = Join-Path $OutDir 'server.crt'
$csrPath      = Join-Path $OutDir 'server.csr'
$extPath      = Join-Path $OutDir 'server.ext'
$serialPath   = Join-Path $OutDir 'mattermost-lab-ca.srl'

$existing = @($caKeyPath, $caCertPath, $serverKeyPath, $serverCertPath) | Where-Object { Test-Path -LiteralPath $_ }
if ($existing.Count -gt 0 -and -not $Force) {
    Write-Host 'These files already exist:' -ForegroundColor Yellow
    $existing | ForEach-Object { Write-Host "  $_" }
    Write-Host 'Pass -Force to overwrite them. Overwriting the CA means any machine that'
    Write-Host 'already trusts the old one has to import the new one again.'
    exit 1
}

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
Write-Host "Writing to: $OutDir"
Write-Host ''

function Invoke-OpenSsl {
    param([string[]]$Arguments, [string]$Step)
    & $openssl @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "OpenSSL failed during: $Step (exit code $LASTEXITCODE)"
    }
}

# --- 1. The CA ------------------------------------------------------------
Write-Host '1. Creating the CA certificate...'
Invoke-OpenSsl -Step 'CA creation' -Arguments @(
    'req', '-x509', '-newkey', 'rsa:2048', '-sha256', '-nodes',
    '-days', "$Days",
    '-keyout', $caKeyPath,
    '-out', $caCertPath,
    '-subj', "/CN=$CaCommonName",
    '-addext', 'basicConstraints=critical,CA:TRUE,pathlen:0',
    '-addext', 'keyUsage=critical,keyCertSign,cRLSign'
)
Write-Host "   $caCertPath" -ForegroundColor Green
Write-Host "   $caKeyPath" -ForegroundColor DarkGray

# --- 2. The server key and CSR -------------------------------------------
Write-Host '2. Creating the server key and certificate request...'
Invoke-OpenSsl -Step 'server key and CSR' -Arguments @(
    'req', '-newkey', 'rsa:2048', '-sha256', '-nodes',
    '-keyout', $serverKeyPath,
    '-out', $csrPath,
    '-subj', '/CN=login.microsoftonline.com'
)

# --- 3. Sign it, with the three hostnames as SANs ------------------------
Write-Host '3. Signing the server certificate...'
$extensionText = @"
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectAltName=DNS:login.microsoftonline.com,DNS:graph.microsoft.com,DNS:graph.microsoftonline.com
"@
Set-Content -LiteralPath $extPath -Value $extensionText -Encoding ASCII

Invoke-OpenSsl -Step 'server certificate signing' -Arguments @(
    'x509', '-req',
    '-in', $csrPath,
    '-CA', $caCertPath,
    '-CAkey', $caKeyPath,
    '-CAcreateserial',
    '-CAserial', $serialPath,
    '-out', $serverCertPath,
    '-days', "$Days",
    '-sha256',
    '-extfile', $extPath
)

# The request and the extension file have done their job.
Remove-Item -LiteralPath $csrPath, $extPath -Force -ErrorAction SilentlyContinue

# --- 4. Report ------------------------------------------------------------
Write-Host ''
Write-Host 'Files created:' -ForegroundColor Green
foreach ($path in @($caCertPath, $caKeyPath, $serverCertPath, $serverKeyPath)) {
    $size = (Get-Item -LiteralPath $path).Length
    Write-Host ("  {0}  ({1} bytes)" -f $path, $size)
}

$serverCert = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2($serverCertPath)
Write-Host ''
Write-Host 'Server certificate:'
Write-Host ("  Subject     {0}" -f $serverCert.Subject)
Write-Host ("  Issuer      {0}" -f $serverCert.Issuer)
Write-Host ("  Thumbprint  {0}" -f $serverCert.Thumbprint)
Write-Host ("  Valid to    {0}" -f $serverCert.NotAfter)

$sanLine = & $openssl x509 -in $serverCertPath -noout -text | Select-String -Pattern 'DNS:' | Select-Object -First 1
if ($sanLine) {
    Write-Host ("  Names       {0}" -f $sanLine.ToString().Trim())
}

Write-Host ''
Write-Host 'Next steps:'
Write-Host ''
Write-Host '  Trust the CA for this Windows account:'
Write-Host ("    .\setup\trust-ca.ps1 -CertificatePath `"$caCertPath`"")
Write-Host ''
Write-Host '  Run the mock identity provider with this folder mounted at /certs,'
Write-Host '  which is where mock_idp.py loads its certificate from:'
Write-Host ("    docker run --rm -d --name lab-idp -p 443:443 -v `"$OutDir`:/certs`" -v `"$(Join-Path (Split-Path -Parent $PSScriptRoot) 'mock-idp'):/app`" python:3.12-slim python /app/mock_idp.py")
Write-Host ''
Write-Host 'The two .key files are secrets for this machine only. They are git-ignored;'
Write-Host 'do not commit them, paste them anywhere, or copy them to another machine.'
