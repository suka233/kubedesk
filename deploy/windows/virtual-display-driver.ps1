[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Install', 'Uninstall', 'AssertAbsent')]
    [string]$Action,
    [string]$PackageDir = (Join-Path $PSScriptRoot 'virtual-display'),
    [string]$Cli = (Join-Path $PSScriptRoot 'kubedesk.exe'),
    [string]$LogPath
)

$ErrorActionPreference = 'Stop'
$instance = 'ROOT\KubeDeskVirtualDisplay\0000'
$name = 'KubeDeskVirtualDisplay'
$pnputil = Join-Path $env:WINDIR 'System32/pnputil.exe'

function Get-VirtualDisplayPackages {
    Get-WindowsDriver -Online | Where-Object {
        $_.ProviderName -eq 'KubeDesk' -and $_.ClassName -eq 'Display' -and
            [IO.Path]::GetFileName($_.OriginalFileName) -eq "$name.inf" -and
            $_.Driver -match '^oem[0-9]+\.inf$'
    }
}

function Invoke-PnpUtil {
    & $pnputil @args
    if ($LASTEXITCODE -ne 0) { throw "PnPUtil $($args[0]) returned $LASTEXITCODE" }
}

if ($LogPath) { Start-Transcript -LiteralPath $LogPath -Append | Out-Null }
try {
    switch ($Action) {
        'Install' {
            $inf = (Resolve-Path -LiteralPath (Join-Path $PackageDir "$name.inf")).Path
            $catalog = Join-Path $PackageDir "$name.cat"
            if (-not (Test-Path -LiteralPath $catalog -PathType Leaf)) {
                throw 'The virtual display driver catalog is missing.'
            }
            $signature = Get-AuthenticodeSignature -LiteralPath $catalog
            if ($signature.Status -ne 'Valid') {
                throw "The virtual display catalog signature could not be verified: $($signature.StatusMessage)"
            }
            Invoke-PnpUtil /add-driver $inf
            & $Cli virtual-display install-device $inf
            if ($LASTEXITCODE -ne 0) { throw "Registering the virtual display adapter returned $LASTEXITCODE" }
            $ready = $false
            for ($attempt = 0; $attempt -lt 20; $attempt++) {
                & $Cli virtual-display list 2>$null
                if ($LASTEXITCODE -eq 0) {
                    $ready = $true
                    break
                }
                Start-Sleep -Milliseconds 500
            }
            if (-not $ready) {
                & $Cli virtual-display list
                if ($LASTEXITCODE -ne 0) {
                    throw 'The virtual display adapter is unavailable. Check Device Manager and SetupAPI.dev.log.'
                }
            }
        }
        'Uninstall' {
            if (Get-PnpDevice -InstanceId $instance -ErrorAction SilentlyContinue) {
                Invoke-PnpUtil /remove-device $instance
            }
            foreach ($driver in @(Get-VirtualDisplayPackages)) {
                Invoke-PnpUtil /delete-driver $driver.Driver /uninstall
            }
        }
        'AssertAbsent' {
            if ((Get-PnpDevice -InstanceId $instance -ErrorAction SilentlyContinue) -or (Get-VirtualDisplayPackages)) {
                throw 'A virtual display device or driver package is already installed.'
            }
        }
    }
} finally {
    if ($LogPath) { Stop-Transcript | Out-Null }
}
