[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$PackageDir,
    [Parameter(Mandatory)][string]$Cli,
    [switch]$TestPrimary
)

$ErrorActionPreference = 'Stop'
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = [Security.Principal.WindowsPrincipal]::new($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Run the check from an elevated PowerShell on the physical console.'
}
$PackageDir = (Resolve-Path -LiteralPath $PackageDir).Path
$Cli = (Resolve-Path -LiteralPath $Cli).Path
$manage = Join-Path $PSScriptRoot 'virtual-display-driver.ps1'
& $manage -Action AssertAbsent
try {
    & $manage -Action Install -PackageDir $PackageDir -Cli $Cli
    $verifyArgs = @('virtual-display', 'verify')
    if ($TestPrimary) { $verifyArgs += '--primary' }
    & $Cli @verifyArgs
    if ($LASTEXITCODE -ne 0) { throw "The virtual display capture check returned $LASTEXITCODE" }
} finally {
    & $manage -Action Uninstall
    & $manage -Action AssertAbsent
}
Write-Output 'Installed, captured, resized, removed and uninstalled the virtual display.'
