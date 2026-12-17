#Requires -Version 5.1
# SPDX-License-Identifier: Apache-2.0
[CmdletBinding()]
param(
    [Parameter(Mandatory, Position = 0)]
    [ValidateSet('Start', 'Stop', 'Decode')]
    [string]$Action,
    [string]$OutputDir = (Join-Path (Get-Location).Path 'virtual-display-trace')
)

$ErrorActionPreference = 'Stop'
$session = 'KubeDeskVirtualDisplay'
$provider = '{16A871A8-7493-4746-B169-8FF66132EB47}'
$OutputDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDir)
$etl = Join-Path $OutputDir 'virtual-display.etl'
$xml = Join-Path $OutputDir 'virtual-display.xml'
$logman = Join-Path $env:WINDIR 'System32/logman.exe'
$tracerpt = Join-Path $env:WINDIR 'System32/tracerpt.exe'

function Invoke-TraceTool {
    param([string]$Exe, [string[]]$Arguments)
    # Windows PowerShell 5.1 treats redirected native stderr as an error record.
    $ErrorActionPreference = 'Continue'
    & $Exe @Arguments 2>&1 | ForEach-Object { Write-Host "$_" }
    if ($LASTEXITCODE -ne 0) {
        throw "$(Split-Path -Leaf $Exe) exited with code $LASTEXITCODE."
    }
}

if ($Action -eq 'Start') {
    [IO.Directory]::CreateDirectory($OutputDir) | Out-Null
    if (Test-Path -LiteralPath $etl) {
        throw "A trace already exists at '$etl'. Choose a new output directory."
    }
    Invoke-TraceTool $logman @('create', 'trace', $session, '-ets', '-o', $etl, '-ow',
                              '-f', 'bincirc', '-max', '32', '-p', $provider,
                              '0xffffffffffffffff', '0x4')
    Write-Output "Trace recording to $etl"
    return
}

if ($Action -eq 'Stop') {
    Invoke-TraceTool $logman @('stop', $session, '-ets')
}
if (-not (Test-Path -LiteralPath $etl -PathType Leaf)) {
    throw "Trace file '$etl' is missing. Use the same output directory as Start."
}
Invoke-TraceTool $tracerpt @($etl, '-o', $xml, '-of', 'XML', '-lr', '-y')
Write-Output "Trace saved to $etl and $xml"
