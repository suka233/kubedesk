param(
  [Parameter(Mandatory=$true)][string]$Installer,
  [Parameter(Mandatory=$true)][string]$InstallDirectory,
  [Parameter(Mandatory=$true)][string]$Application,
  [Parameter(Mandatory=$true)][string]$ApplicationId,
  [Parameter(Mandatory=$true)][int]$ParentProcess,
  [Parameter(Mandatory=$true)][string]$Version
)
$ErrorActionPreference = 'Stop'
$Log = [IO.Path]::ChangeExtension($Installer, '.log')
$StagingDirectory = Split-Path -Parent $Installer
$Result = Join-Path (Split-Path -Parent $StagingDirectory) 'install-outcome.json'
$PendingResult = Join-Path $StagingDirectory 'install-outcome.json'
$Outcome = @{
  succeeded = $false
  cancelled = $false
  error = ''
  exit_code = $null
  version = $Version
}
try {
  Wait-Process -Id $ParentProcess -Timeout 120 -ErrorAction SilentlyContinue
  if (Get-Process -Id $ParentProcess -ErrorAction SilentlyContinue) { throw 'Application did not exit' }
  $Arguments = '/S'
  # The service registration is present even when the service is stopped.
  if (-not (Test-Path -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Services\${ApplicationId}.agent")) {
    $Arguments += ' /NOSERVICE'
  }
  # NSIS requires /D= last and the path without quotes, including spaces.
  $Start = [Diagnostics.ProcessStartInfo]::new()
  $Start.FileName = $Installer
  $Start.Arguments = "$Arguments /D=$InstallDirectory"
  $Start.UseShellExecute = $true
  $Start.Verb = 'RunAs'
  try {
    # Preserve the Win32 error code. Windows PowerShell can wrap it as message text.
    $Process = [Diagnostics.Process]::Start($Start)
  } catch {
    $Cause = $_.Exception.GetBaseException()
    if ($Cause -is [ComponentModel.Win32Exception]) {
      $Outcome.exit_code = $Cause.NativeErrorCode
      $Outcome.cancelled = $Cause.NativeErrorCode -eq 1223
      if (-not $Outcome.cancelled) {
        throw "Unable to start installer (Windows error $($Cause.NativeErrorCode)): $($Cause.Message)"
      }
    }
    throw
  }
  try {
    $Process.WaitForExit()
    $Outcome.exit_code = $Process.ExitCode
  } finally {
    $Process.Dispose()
  }
  if ($Outcome.exit_code -ne 0) { throw "Installer exited with $($Outcome.exit_code)" }
  $Outcome.succeeded = $true
  'Update installed' | Set-Content -LiteralPath $Log
} catch {
  if (-not $Outcome.cancelled -and -not $Outcome.succeeded) {
    $Outcome.error = $_.Exception.Message
  }
  $_ | Out-String | Set-Content -LiteralPath $Log
} finally {
  try {
    [IO.File]::WriteAllText($PendingResult, ($Outcome | ConvertTo-Json -Compress))
    Move-Item -LiteralPath $PendingResult -Destination $Result -Force
  } finally {
    try {
      # Ask for the foreground: Windows flashes the taskbar button if it refuses.
      if (Test-Path -LiteralPath $Application) { Start-Process -FilePath $Application -ArgumentList '--wait-for-instance' }
    } finally {
      Remove-Item -LiteralPath $Installer, $PendingResult, $PSCommandPath -Force -ErrorAction SilentlyContinue
    }
  }
}
