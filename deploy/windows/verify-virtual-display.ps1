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
function Invoke-DriverSetup {
    & $manage @args
    if ($LASTEXITCODE -ne 0) { throw "Virtual display setup returned $LASTEXITCODE." }
}
Invoke-DriverSetup -Action AssertAbsent
$catalog = Join-Path $PackageDir 'KubeDeskVirtualDisplay.cat'
$originalCatalog = [IO.File]::ReadAllBytes($catalog)
try {
    Invoke-DriverSetup -Action Install -PackageDir $PackageDir -Cli $Cli
    $verifyArgs = @('virtual-display', 'verify')
    if ($TestPrimary) { $verifyArgs += '--primary' }
    # Windows PowerShell 5.1 turns native stderr into terminating errors under 'Stop'.
    $ErrorActionPreference = 'Continue'
    & $Cli @verifyArgs 2>&1 | ForEach-Object { Write-Host "$_" }
    $code = $LASTEXITCODE
    $ErrorActionPreference = 'Stop'
    if ($code -ne 0) { throw "The virtual display capture check returned $code" }
} finally {
    try {
        Invoke-DriverSetup -Action Uninstall
        Invoke-DriverSetup -Action AssertAbsent
    } finally {
        [IO.File]::WriteAllBytes($catalog, $originalCatalog)
    }
}
Write-Output 'Installed, captured, resized, removed and uninstalled the virtual display.'
