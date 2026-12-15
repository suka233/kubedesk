param(
    [Parameter(Mandatory)][string] $DiagnosticExe,
    [Parameter(Mandatory)][string] $Fixture,
    [ValidateSet('h264', 'hevc')][string] $Codec = 'h264'
)

$ErrorActionPreference = 'Stop'
$app = Get-Process KubeDesk -ErrorAction SilentlyContinue
if ($app) {
    $app | Select-Object Id, SessionId, ProcessName | Format-Table -AutoSize
} else {
    Write-Output 'KubeDesk: none'
}

$exe = (Resolve-Path -LiteralPath $DiagnosticExe).ProviderPath
$env:KD_DECODE_FIXTURE = (Resolve-Path -LiteralPath $Fixture).ProviderPath
$test = "platform::decode_diagnostics::${Codec}_d3d11_decode_1080p60"
$prefix = "d3d11-decode-$Codec-$PID"
$stdout = "$prefix.stdout.log"
$stderr = "$prefix.stderr.log"
$csv = "$prefix.gpu-memory.csv"
$clock = [Diagnostics.Stopwatch]::StartNew()
$diagnostic = Start-Process -FilePath $exe -ArgumentList @($test, '--exact', '--ignored', '--nocapture') `
    -NoNewWindow -PassThru -RedirectStandardOutput $stdout -RedirectStandardError $stderr
# Keep the process handle available if a diagnostic exits before the first sample.
[void]$diagnostic.Handle

$samples = @(while (!$diagnostic.HasExited) {
    $progress = Get-Content -LiteralPath $stdout -Tail 10 |
        Select-String -Pattern '^frame=(\d+) ' | Select-Object -Last 1
    if ($progress) {
        $instances = @(Get-CimInstance -ClassName Win32_PerfFormattedData_GPUPerformanceCounters_GPUProcessMemory |
            Where-Object { $_.Name -like "pid_$($diagnostic.Id)_*" })
        if ($instances.Count -gt 0) {
            [pscustomobject]@{
                elapsed_seconds = [Math]::Round($clock.Elapsed.TotalSeconds, 3)
                frame = [int]$progress.Matches[0].Groups[1].Value
                pid = $diagnostic.Id
                instances = $instances.Count
                dedicated_bytes = [long](($instances | Measure-Object -Property DedicatedUsage -Sum).Sum)
                shared_bytes = [long](($instances | Measure-Object -Property SharedUsage -Sum).Sum)
            }
        }
    }
    Start-Sleep -Milliseconds 900
})
$diagnostic.WaitForExit()
$exitCode = $diagnostic.ExitCode

$samples | Export-Csv -NoTypeInformation -Path $csv
$samples | Format-Table -AutoSize
Get-Content -LiteralPath $stdout -Tail 9
Get-Content -LiteralPath $stderr
Write-Output "logs=$stdout,$stderr,$csv"
if ($null -eq $exitCode) {
    throw 'Could not read the diagnostic exit code.'
}
if ($exitCode -eq 0 -and $samples.Count -lt 2) {
    throw "GPU Process Memory returned fewer than two streaming samples."
}
exit $exitCode
