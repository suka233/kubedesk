[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Cli,
    [Parameter(Mandatory)] [string] $Controller,
    [ValidateSet('h264', 'h265', 'vp9')] [string] $Codec = 'h264',
    [ValidatePattern('^[0-9]+x[0-9]+$')] [string] $Size = '1920x1080',
    [ValidateRange(10, 86400)] [int] $DurationSeconds = 600,
    [ValidateRange(1, 60)] [double] $MinRasterFps = 54,
    [ValidateRange(1, 4096)] [int] $MaxGrowthMiB = 128
)

$ErrorActionPreference = 'Stop'
$cliPath = (Resolve-Path -LiteralPath $Cli).Path
$controllerPath = (Resolve-Path -LiteralPath $Controller).Path
$run = Join-Path ([System.IO.Path]::GetTempPath()) ('texture-soak-' + [guid]::NewGuid())
$viewerData = Join-Path $run 'viewer'
New-Item -ItemType Directory -Path $viewerData | Out-Null
$hostOutput = Join-Path $run 'host.stdout'
$status = Join-Path $viewerData 'soak-status.txt'
$csv = Join-Path $run 'gpu-process-memory.csv'
Write-Host "Soak results in $run"

function Test-Running($Process, [string] $Name) {
    $Process.Refresh()
    if ($Process.HasExited) {
        throw "$Name exited with code $($Process.ExitCode). See $run. Close other controller instances before starting the soak."
    }
}

function Read-Status {
    if (Test-Path -LiteralPath $status) {
        Get-Content -LiteralPath $status -Raw
    }
}

function Get-GpuMemory([int] $ProcessId, [double] $Elapsed, [string] $Phase) {
    # The WMI class uses invariant property names on localized installations.
    $instances = @(Get-CimInstance -ClassName Win32_PerfFormattedData_GPUPerformanceCounters_GPUProcessMemory |
        Where-Object { $_.Name -like "pid_${ProcessId}_*" })
    if ($instances.Count -eq 0 -and $Phase -eq 'streaming') {
        throw "GPU Process Memory returned no instances for PID $ProcessId."
    }
    [pscustomobject]@{
        timestamp_utc = [DateTime]::UtcNow.ToString('o')
        elapsed_seconds = [Math]::Round($Elapsed, 3)
        phase = $Phase
        pid = $ProcessId
        instances = $instances.Count
        dedicated_bytes = [long](($instances | Measure-Object -Property DedicatedUsage -Sum).Sum)
        shared_bytes = [long](($instances | Measure-Object -Property SharedUsage -Sum).Sum)
    }
}

$hostProcess = $null
$viewer = $null
$environment = @{
    KD_DATA_DIR = $viewerData
    KD_TEXTURE_SOAK_CODEC = if ($Codec -eq 'h265') { 'hevc' } else { $Codec }
    KD_TEXTURE_SOAK_MIN_FPS = $MinRasterFps.ToString([cultureinfo]::InvariantCulture)
    KD_TEXTURE_SOAK_ENDPOINT = $null
    KD_SERVER = $null
    KD_SERVER_KEY = $null
    RUST_LOG = 'info'
}
$savedEnvironment = @{}
try {
    $hostDir = Join-Path $run 'host'
    $hostProcess = Start-Process -FilePath $cliPath -PassThru -NoNewWindow `
        -ArgumentList @('--data-dir', ('"{0}"' -f $hostDir), 'serve', '--server=', '--listen',
            '127.0.0.1:0', '--pattern', '--pattern-size', $Size, '--pattern-codec', $Codec,
            '--approve', 'auto', '--permissions', 'view') `
        -RedirectStandardOutput $hostOutput -RedirectStandardError (Join-Path $run 'host.stderr')
    $startup = [System.Diagnostics.Stopwatch]::StartNew()
    while ($startup.Elapsed.TotalSeconds -lt 60) {
        Test-Running $hostProcess 'Synthetic host'
        if ((Get-Content -LiteralPath $hostOutput -Raw) -match 'listen=(127\.0\.0\.1:[1-9][0-9]*)') {
            $environment.KD_TEXTURE_SOAK_ENDPOINT = $Matches[1]
            break
        }
        Start-Sleep -Milliseconds 250
    }
    if (!$environment.KD_TEXTURE_SOAK_ENDPOINT) { throw 'The loopback host did not start.' }

    foreach ($name in $environment.Keys) {
        $savedEnvironment[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
        [Environment]::SetEnvironmentVariable($name, $environment[$name], 'Process')
    }
    $viewer = Start-Process -FilePath $controllerPath -PassThru
    $startup.Restart()
    while ((Read-Status) -ne 'ready') {
        Test-Running $viewer 'Controller'
        $state = Read-Status
        if ($state -like 'fail*') { throw $state }
        if ($startup.Elapsed.TotalSeconds -ge 120) { throw 'The controller did not reach the raster warmup.' }
        Start-Sleep -Milliseconds 250
    }

    $clock = [System.Diagnostics.Stopwatch]::StartNew()
    $samples = @(for ($at = 0; $at -le $DurationSeconds; $at += 10) {
        $delay = ($at * 1000) - $clock.ElapsedMilliseconds
        if ($delay -gt 0) { Start-Sleep -Milliseconds $delay }
        Test-Running $viewer 'Controller'
        Test-Running $hostProcess 'Synthetic host'
        $state = Read-Status
        if ($state -like 'fail*') { throw $state }
        $sample = Get-GpuMemory $viewer.Id $clock.Elapsed.TotalSeconds 'streaming'
        $sample | Export-Csv -LiteralPath $csv -Append -NoTypeInformation
        Write-Host ('{0,7:N1}s  dedicated {1,8:N1} MiB  shared {2,8:N1} MiB' -f `
            $sample.elapsed_seconds, ($sample.dedicated_bytes / 1MB), ($sample.shared_bytes / 1MB))
        $sample
    })
    $remaining = ($DurationSeconds * 1000) - $clock.ElapsedMilliseconds
    if ($remaining -gt 0) { Start-Sleep -Milliseconds $remaining }
    New-Item -ItemType File -Path (Join-Path $viewerData 'soak-stop') | Out-Null
    $startup.Restart()
    do {
        Test-Running $viewer 'Controller'
        $state = Read-Status
        if ($state -like 'fail*') { throw $state }
        if ($startup.Elapsed.TotalSeconds -ge 20) { throw 'The controller did not close the session.' }
        if ($state -notlike 'pass*') { Start-Sleep -Milliseconds 250 }
    } until ($state -like 'pass*')
    Write-Host $state
    Start-Sleep -Seconds 10
    Get-GpuMemory $viewer.Id $clock.Elapsed.TotalSeconds 'closed' |
        Export-Csv -LiteralPath $csv -Append -NoTypeInformation

    if ($samples.Count -ge 7) {
        foreach ($property in @('dedicated_bytes', 'shared_bytes')) {
            $first = ($samples | Select-Object -First 3 | Measure-Object -Property $property -Average).Average
            $last = ($samples | Select-Object -Last 3 | Measure-Object -Property $property -Average).Average
            $growth = ($last - $first) / 1MB
            Write-Host ('{0} delta {1:N1} MiB' -f $property, $growth)
            if ($growth -gt $MaxGrowthMiB) { throw "Sustained $property growth exceeded $MaxGrowthMiB MiB." }
        }
    }
} finally {
    if ($viewer -and !$viewer.HasExited) {
        New-Item -ItemType File -Path (Join-Path $viewerData 'soak-exit') | Out-Null
        if (!$viewer.WaitForExit(5000)) { Stop-Process -InputObject $viewer -ErrorAction SilentlyContinue }
    }
    if ($hostProcess -and !$hostProcess.HasExited) {
        Stop-Process -InputObject $hostProcess -ErrorAction SilentlyContinue
    }
    foreach ($name in $savedEnvironment.Keys) {
        [Environment]::SetEnvironmentVariable($name, $savedEnvironment[$name], 'Process')
    }
}
