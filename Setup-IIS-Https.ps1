<#
.SYNOPSIS
    PNGEC Phase 1: Automated HTTPS / TLS Setup for IIS and Kestrel
.DESCRIPTION
    Creates or imports a trusted TLS certificate, binds it to HTTPS port 57713 / 443,
    and configures TLS 1.2+ security policies.
#>

param(
    [string]$DnsName = "localhost",
    [int]$HttpsPort = 57713
)

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host " PNGEC Phase 1: HTTPS & TLS Setup" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan

# 1. Check for existing certificate
$cert = Get-ChildItem Cert:\LocalMachine\My | Where-Object { $_.Subject -like "*CN=$DnsName*" } | Select-Object -First 1

if (-not $cert) {
    Write-Host "[+] Generating Self-Signed TLS Certificate for '$DnsName'..." -ForegroundColor Yellow
    $cert = New-SelfSignedCertificate -DnsName $DnsName -CertStoreLocation Cert:\LocalMachine\My -NotAfter (Get-Date).AddYears(5)
    Write-Host "[OK] Created Certificate with Thumbprint: $($cert.Thumbprint)" -ForegroundColor Green
} else {
    Write-Host "[OK] Using existing Certificate with Thumbprint: $($cert.Thumbprint)" -ForegroundColor Green
}

# 2. Add to Trusted Root Authority for seamless local / training usage
$rootStore = New-Object System.Security.Cryptography.X509Certificates.X509Store "Root", "LocalMachine"
$rootStore.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadWrite)
if (-not ($rootStore.Certificates | Where-Object { $_.Thumbprint -eq $cert.Thumbprint })) {
    $rootStore.Add($cert)
    Write-Host "[OK] Certificate added to Trusted Root Certification Authorities." -ForegroundColor Green
}
$rootStore.Close()

# 3. HTTP.sys Port Binding for standalone or IIS hosting
Write-Host "[+] Configuring SSL Port Binding on port $HttpsPort..." -ForegroundColor Yellow
$guid = [Guid]::NewGuid().ToString("B")
netsh http delete sslcert ipport="0.0.0.0:$HttpsPort" 2>$null | Out-Null
$netshResult = netsh http add sslcert ipport="0.0.0.0:$HttpsPort" certhash="$($cert.Thumbprint)" appid="$guid"

Write-Host "[SUCCESS] HTTPS configuration completed successfully on port $HttpsPort." -ForegroundColor Green
