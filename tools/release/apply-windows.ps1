param(
  [Parameter(Mandatory=$true)][string]$Installer,
  [string]$InstallDirectory,
  [Parameter(Mandatory=$true)][string]$Application,
  [Parameter(Mandatory=$true)][string]$ApplicationId,
  [Parameter(Mandatory=$true)][int]$ParentProcess,
  [Parameter(Mandatory=$true)][string]$Version,
  [ValidateSet('window', 'tray', 'quit')][string]$RestartMode = 'window',
  [string]$ServiceResult,
  [switch]$SignedUpdate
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
  if ($ServiceResult) {
    $Deadline = [DateTime]::UtcNow.AddMinutes(30)
    while (-not (Test-Path -LiteralPath $ServiceResult -PathType Leaf)) {
      if ([DateTime]::UtcNow -ge $Deadline) { throw 'The update service did not report an installation result' }
      Start-Sleep -Milliseconds 500
    }
    $Outcome = Get-Content -LiteralPath $ServiceResult -Raw | ConvertFrom-Json
  } else {
    $Arguments = '/S'
    # The service registration is present even when the service is stopped.
    $HasService = Test-Path -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Services\${ApplicationId}.agent"
    if ($SignedUpdate -and $HasService) { throw 'The installed service must authorize this update' }
    if (-not $HasService) {
      $Arguments += ' /NOSERVICE'
    }
    # NSIS requires /D= last and the path without quotes, including spaces.
    $Start = [Diagnostics.ProcessStartInfo]::new()
    $Start.FileName = $Installer
    if ($InstallDirectory) { $Arguments += " /D=$InstallDirectory" }
    $Start.Arguments = $Arguments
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
  }
  if ($Outcome.succeeded) { 'Update installed' | Set-Content -LiteralPath $Log }
  else { $Outcome.error | Set-Content -LiteralPath $Log }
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
      if ($RestartMode -ne 'quit') {
        if ($Outcome.succeeded) {
          $Registration = "HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\$ApplicationId"
          $Installed = (Get-ItemProperty -LiteralPath $Registration -Name 'DesktopExecutable' -ErrorAction SilentlyContinue).DesktopExecutable
          if ($Installed) { $Application = $Installed }
        }
        $LaunchArguments = @('--wait-for-instance')
        if ($RestartMode -eq 'tray') { $LaunchArguments += '--update-start-in-tray' }
        if (Test-Path -LiteralPath $Application) {
          Start-Process -FilePath $Application -ArgumentList $LaunchArguments
        }
      }
    } finally {
      Remove-Item -LiteralPath $Installer, $PendingResult, $PSCommandPath -Force -ErrorAction SilentlyContinue
    }
  }
}
