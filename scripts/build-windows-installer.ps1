<#
.SYNOPSIS
  Builds Passthrough-<version>-Setup.exe, the downloadable installer, from the folder scripts/build-windows.ps1 made.

.DESCRIPTION
  Compiles windows/installer/Passthrough.iss with Inno Setup 6 (installed with Chocolatey when it's missing) and writes
  the installer's SHA-256 beside it. When PASSTHROUGH_SIGN_PFX (and PASSTHROUGH_SIGN_PASSWORD) are set, as for
  scripts/build-windows.ps1, the installer and its uninstaller are signed too.
#>
#Requires -Version 7.2
param(
    [Parameter(Mandatory)] [string]$Version,
    [string]$Build = (Join-Path $PSScriptRoot '..\windows\artifacts\Passthrough'),
    [string]$Output = (Join-Path $PSScriptRoot '..\windows\artifacts\installer'),
    [string]$Url
)
$ErrorActionPreference = 'Stop'
if ($Version -notmatch '^\d+(\.\d+){0,2}$') { throw "The version must be digits and dots, such as 1.2.3 (got '$Version')." }
$Build = (Resolve-Path $Build).Path
if (-not (Test-Path (Join-Path $Build 'files.json'))) { throw "$Build has no files.json: build it with scripts/build-windows.ps1 first." }
New-Item -ItemType Directory -Force $Output | Out-Null
$Output = (Resolve-Path $Output).Path

function Find-Iscc {
    @("${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe", "$env:ProgramFiles\Inno Setup 6\ISCC.exe") |
        Where-Object { Test-Path $_ } | Select-Object -First 1
}
$iscc = Find-Iscc
if (-not $iscc) {
    if (-not (Get-Command choco -ErrorAction SilentlyContinue)) { throw 'Inno Setup 6 is missing: install it from https://jrsoftware.org/isdl.php' }
    choco install innosetup --yes --no-progress
    if ($LASTEXITCODE -ne 0) { throw 'Inno Setup did not install.' }
    $iscc = Find-Iscc
    if (-not $iscc) { throw 'Inno Setup installed, but ISCC.exe is not where it should be.' }
}

$arguments = @("/DAppVersion=$Version", "/DBuildDir=$Build", "/DOutputDir=$Output")
if ($Url) { $arguments += "/DAppUrl=$Url" }
$imported = $null
if ($env:PASSTHROUGH_SIGN_PFX) {
    $signtool = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\*\x64\signtool.exe" -ErrorAction SilentlyContinue |
        Sort-Object FullName -Descending | Select-Object -First 1
    if (-not $signtool) { throw 'PASSTHROUGH_SIGN_PFX is set, but signtool.exe (Windows SDK) is missing.' }
    # Signed by thumbprint from this account's certificate store, so the password never reaches ISCC's command line
    # (Inno expands and logs the sign command). Quotes are Inno's $q: ISCC doesn't read escaped quotes in /S.
    $password = ConvertTo-SecureString -String ([string]$env:PASSTHROUGH_SIGN_PASSWORD) -AsPlainText -Force
    $imported = Import-PfxCertificate -FilePath $env:PASSTHROUGH_SIGN_PFX -CertStoreLocation Cert:\CurrentUser\My -Password $password
    $thumbprint = @($imported | Where-Object HasPrivateKey)[0].Thumbprint
    if (-not $thumbprint) { throw 'PASSTHROUGH_SIGN_PFX has no certificate with a private key.' }
    $arguments += '/DSignToolName=passthrough'
    $arguments += "/Spassthrough=`$q$($signtool.FullName)`$q sign /fd sha256 /tr http://timestamp.digicert.com /td sha256 /s My /sha1 $thumbprint `$f"
}
try {
    & $iscc @arguments (Join-Path $PSScriptRoot '..\windows\installer\Passthrough.iss')
    if ($LASTEXITCODE -ne 0) { throw 'The installer did not build.' }
} finally {
    # Only what was imported above, by thumbprint. Unsigned, nothing was: piping $null would run once with $null and
    # name the whole store (Cert:\CurrentUser\My\), which Remove-Item -DeleteKey must never be given.
    foreach ($cert in @($imported)) {
        if ($cert -and $cert.Thumbprint) {
            Remove-Item -LiteralPath "Cert:\CurrentUser\My\$($cert.Thumbprint)" -DeleteKey -ErrorAction SilentlyContinue
        }
    }
}

$setup = Join-Path $Output "Passthrough-$Version-Setup.exe"
if (-not (Test-Path $setup)) { throw "Inno Setup finished, but $setup isn't there." }
$hash = (Get-FileHash -Algorithm SHA256 $setup).Hash.ToLowerInvariant()
"$hash  Passthrough-$Version-Setup.exe" | Set-Content -Encoding ascii -NoNewline "$setup.sha256"
Write-Host ('Built {0} ({1:N0} MB)' -f $setup, ((Get-Item $setup).Length / 1MB))
