param(
    [Parameter(Mandatory = $true)][ValidateSet('Add', 'Remove')][string]$Action,
    [Parameter(Mandatory = $true)][string]$BrandFile,
    [string]$Program
)
$ErrorActionPreference = 'Stop'
try {
    $brand = Get-Content -LiteralPath $BrandFile -Raw | ConvertFrom-Json
    $name = "$($brand.application_id).agent.udp"
    $rules = @(Get-NetFirewallRule -PolicyStore PersistentStore | Where-Object { $_.Name -eq $name })
    if ($rules.Count -gt 0) { $rules | Remove-NetFirewallRule }
    if ($Action -eq 'Add') {
        if (-not (Test-Path -LiteralPath $Program -PathType Leaf)) { throw 'Agent executable is missing' }
        New-NetFirewallRule -PolicyStore PersistentStore -Name $name -DisplayName "$($brand.product_name) UDP" -Direction Inbound -Action Allow -Protocol UDP -Program $Program -Profile Any | Out-Null
    }
    exit 0
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
}
