param(
  [Parameter(Mandatory=$true)][int]$ParentProcess,
  [Parameter(Mandatory=$true)][string]$Version
)
$ErrorActionPreference = 'Stop'
$Installer = Join-Path $PSScriptRoot 'setup.exe'
$Result = Join-Path $PSScriptRoot 'outcome.json'
$PendingResult = Join-Path $PSScriptRoot 'outcome.tmp'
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
  $Start = [Diagnostics.ProcessStartInfo]::new()
  $Start.FileName = $Installer
  # The signed NSIS installer reads the existing install location from HKLM.
  $Start.Arguments = '/S'
  $Start.UseShellExecute = $false
  $Start.WorkingDirectory = $PSScriptRoot
  $Process = [Diagnostics.Process]::Start($Start)
  try {
    $Process.WaitForExit()
    $Outcome.exit_code = $Process.ExitCode
  } finally {
    $Process.Dispose()
  }
  if ($Outcome.exit_code -ne 0) { throw "Installer exited with $($Outcome.exit_code)" }
  $Outcome.succeeded = $true
} catch {
  $Outcome.error = $_.Exception.Message
} finally {
  Remove-Item -LiteralPath $Installer, $PSCommandPath -Force -ErrorAction SilentlyContinue
  [IO.File]::WriteAllText($PendingResult, ($Outcome | ConvertTo-Json -Compress))
  Move-Item -LiteralPath $PendingResult -Destination $Result
}
