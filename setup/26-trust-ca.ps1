<#
.SYNOPSIS
    Trusts the lab CA certificate for the current user, so the browser accepts
    the mock identity provider's HTTPS certificate.

.DESCRIPTION
    Imports a CA certificate into the current user's Trusted Root
    Certification Authorities store. That store is what Windows and the
    browser use to decide whether a server certificate is genuine, so adding
    the lab CA here is what makes the mock provider's HTTPS certificate valid
    on this machine.

    The certificate has to exist before this runs. Generating it is described
    in mock-idp/README.md.

    This is a real trust change on this machine. It is fine for a lab on your
    own laptop, and it must be removed when the lab is finished. Removal is
    one command, printed at the end of this script and written down in
    setup/README.md.

    The import goes to CurrentUser, not LocalMachine, so it affects this
    Windows account only and not every account on the machine.

.PARAMETER CertificatePath
    Path to the CA certificate file. setup/gen-cert.ps1 writes it as
    certs\mattermost-lab-ca.crt, in PEM; .cer and .crt both work.

.EXAMPLE
    .\setup\trust-ca.ps1 -CertificatePath .\certs\mattermost-lab-ca.crt

.NOTES
    Undo:
      Get-ChildItem Cert:\CurrentUser\Root |
        Where-Object { $_.Subject -like '*Mattermost Lab CA*' } |
        Remove-Item
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$CertificatePath
)

$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath $CertificatePath)) {
    throw "Certificate not found: $CertificatePath"
}

$resolvedPath = (Resolve-Path -LiteralPath $CertificatePath).Path

# setup/gen-cert.ps1 writes PEM. The X509Certificate2 constructor reads PEM as
# well as DER; Import-Certificate is the fallback for anything it refuses.
try {
    $certificate = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2($resolvedPath)
}
catch {
    Write-Host 'Reading the file directly failed, trying Import-Certificate...' -ForegroundColor Yellow
    $certificate = Import-Certificate -FilePath $resolvedPath -CertStoreLocation 'Cert:\CurrentUser\Root'
    Write-Host ('Imported {0}' -f $certificate.Thumbprint) -ForegroundColor Green
}

# --- Show what is about to be trusted ------------------------------------
Write-Host ''
Write-Host 'Certificate to import:'
Write-Host ("  Subject     {0}" -f $certificate.Subject)
Write-Host ("  Issuer      {0}" -f $certificate.Issuer)
Write-Host ("  Thumbprint  {0}" -f $certificate.Thumbprint)
Write-Host ("  Valid from  {0}" -f $certificate.NotBefore)
Write-Host ("  Valid to    {0}" -f $certificate.NotAfter)

$isCertificateAuthority = $false
foreach ($extension in $certificate.Extensions) {
    if ($extension -is [System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]) {
        $isCertificateAuthority = $extension.CertificateAuthority
    }
}

if (-not $isCertificateAuthority) {
    Write-Host ''
    Write-Host 'Warning: this certificate does not carry the CA basic constraint.' -ForegroundColor Yellow
    Write-Host 'A certificate used to sign the mock provider must be a CA. Check that you'
    Write-Host 'passed the CA certificate and not the server certificate.'
}

# --- Import into the current user's trusted root store -------------------
$store = New-Object System.Security.Cryptography.X509Certificates.X509Store('Root', 'CurrentUser')
$store.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadWrite)

try {
    $existing = $store.Certificates | Where-Object { $_.Thumbprint -eq $certificate.Thumbprint }

    if ($existing) {
        Write-Host ''
        Write-Host 'This certificate is already in the trusted root store. Nothing to do.' -ForegroundColor Green
    }
    else {
        # Windows may show a security warning dialog here. Accept it.
        $store.Add($certificate)
        Write-Host ''
        Write-Host 'Certificate added to Cert:\CurrentUser\Root.' -ForegroundColor Green
    }
}
finally {
    $store.Close()
}

# --- The part that matters ----------------------------------------------
Write-Host ''
Write-Host 'REMEMBER TO REMOVE THIS CERTIFICATE WHEN THE LAB IS FINISHED.' -ForegroundColor Red
Write-Host 'While it is trusted, anything signed by this CA is accepted by this'
Write-Host 'Windows account, including a certificate someone else generated with a'
Write-Host 'leaked copy of the CA key.'
Write-Host ''
Write-Host 'To remove it, run in a normal PowerShell window:'
Write-Host ''
Write-Host '  Get-ChildItem Cert:\CurrentUser\Root |'
Write-Host "    Where-Object { `$_.Thumbprint -eq '$($certificate.Thumbprint)' } |"
Write-Host '    Remove-Item'
Write-Host ''
Write-Host 'Or find it by name in certmgr.msc under Trusted Root Certification'
Write-Host 'Authorities > Certificates, and delete it there.'
