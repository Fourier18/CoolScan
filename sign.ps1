# Self-signs bin\CoolScan.exe with a local code-signing certificate and trusts it on THIS machine only.
# - The private key never leaves the user certificate store (non-exportable).
# - Trusting the certificate is a security-setting change on this PC: anything signed with this
#   certificate will be treated as trusted here. Use it for this one app only.
# - Importing into the Trusted Root store makes Windows show a confirmation dialog: click Yes.
$ErrorActionPreference = 'Stop'
$exe     = Join-Path $PSScriptRoot 'bin\CoolScan.exe'
$subject = 'CN=CoolScan local signing'

$cert = Get-ChildItem Cert:\CurrentUser\My -CodeSigningCert | Where-Object { $_.Subject -eq $subject -and $_.NotAfter -gt (Get-Date) } | Select-Object -First 1
if (-not $cert) {
  $cert = New-SelfSignedCertificate -Type CodeSigningCert -Subject $subject `
            -CertStoreLocation Cert:\CurrentUser\My -KeyExportPolicy NonExportable `
            -KeyUsage DigitalSignature -NotAfter (Get-Date).AddYears(5)
  Write-Host "Created certificate $($cert.Thumbprint)"
}

# Public part only (RawData holds no private key), trusted for this user.
$pub = New-Object Security.Cryptography.X509Certificates.X509Certificate2 (,$cert.RawData)
foreach ($name in 'TrustedPublisher','Root') {
  $st = New-Object Security.Cryptography.X509Certificates.X509Store $name,'CurrentUser'
  $st.Open('ReadWrite')
  if (-not ($st.Certificates | Where-Object Thumbprint -eq $cert.Thumbprint)) { $st.Add($pub); Write-Host "Trusted in CurrentUser\$name" }
  $st.Close()
}

$sig = Set-AuthenticodeSignature -FilePath $exe -Certificate $cert -HashAlgorithm SHA256
Write-Host "Signature status: $($sig.Status) - $($sig.StatusMessage)"
