param(
  [Parameter(Mandatory=$true)][string]$Installer,
  [Parameter(Mandatory=$true)][string]$InstallDirectory,
  [Parameter(Mandatory=$true)][string]$Application,
  [Parameter(Mandatory=$true)][string]$ApplicationId,
  [Parameter(Mandatory=$true)][int]$ParentProcess
)
$ErrorActionPreference = 'Stop'
$Log = [IO.Path]::ChangeExtension($Installer, '.log')
try {
  Wait-Process -Id $ParentProcess -Timeout 120 -ErrorAction SilentlyContinue
  if (Get-Process -Id $ParentProcess -ErrorAction SilentlyContinue) { throw 'Application did not exit' }
  $Arguments = '/S'
  # The service registration is present even when the service is stopped.
  if (-not (Test-Path -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Services\${ApplicationId}.agent")) {
    $Arguments += ' /NOSERVICE'
  }
  # NSIS requires /D= last and the path without quotes, including spaces.
  $Process = Start-Process -FilePath $Installer -ArgumentList "$Arguments /D=$InstallDirectory" -Verb RunAs -Wait -PassThru
  if ($Process.ExitCode -ne 0) { throw "Installer exited with $($Process.ExitCode)" }
  'Update installed' | Set-Content -LiteralPath $Log
} catch {
  $_ | Out-String | Set-Content -LiteralPath $Log
} finally {
  if (Test-Path -LiteralPath $Application) { Start-Process -FilePath $Application }
  Remove-Item -LiteralPath $Installer -Force -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath $PSCommandPath -Force -ErrorAction SilentlyContinue
}
