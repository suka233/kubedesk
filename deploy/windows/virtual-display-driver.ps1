[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Install', 'Uninstall', 'AssertAbsent')]
    [string]$Action,
    [string]$PackageDir,
    [string]$Cli,
    [string]$LogPath
)

$ErrorActionPreference = 'Stop'
# Windows PowerShell 5.1 leaves $PSScriptRoot empty in parameter defaults under -File.
if (-not $PackageDir) { $PackageDir = Join-Path $PSScriptRoot 'virtual-display' }
if (-not $Cli) { $Cli = Join-Path $PSScriptRoot 'kubedesk.exe' }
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

# Windows PowerShell 5.1 turns native stderr into terminating errors under 'Stop'.
function Invoke-Cli {
    $ErrorActionPreference = 'Continue'
    & $Cli @args 2>&1 | ForEach-Object { Write-Host "$_" }
    $LASTEXITCODE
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
            $code = Invoke-Cli virtual-display install-device $inf
            if ($code -ne 0) { throw "Registering the virtual display adapter returned $code" }
            $ready = $false
            for ($attempt = 0; $attempt -lt 20; $attempt++) {
                if ((Invoke-Cli virtual-display list) -eq 0) {
                    $ready = $true
                    break
                }
                Start-Sleep -Milliseconds 500
            }
            if (-not $ready) {
                throw 'The virtual display adapter is unavailable. Check Device Manager and SetupAPI.dev.log.'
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
