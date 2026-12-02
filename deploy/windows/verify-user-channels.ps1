# Run Fixture in the signed-in console user's PowerShell, and Verify on a
# separate controller. No service policy, credentials or other user data is changed.
[CmdletBinding()]
param(
    [ValidateSet('Fixture', 'Verify', 'Unavailable', 'PolicyDenied')]
    [string]$Mode = 'Fixture',
    [string]$CliPath = '.\kubedesk.exe',
    [string]$DeviceId,
    [string]$Server,
    [string]$FixtureFile,
    [int]$EchoPort = 47391
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
Add-Type -AssemblyName System.Windows.Forms
if ([Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') {
    throw 'Run with powershell.exe -STA -File verify-user-channels.ps1 ...'
}

if ($Mode -eq 'Fixture') {
    $name = 'feature-check-' + [Guid]::NewGuid().ToString('N')
    $root = Join-Path $env:USERPROFILE $name
    New-Item -ItemType Directory -Path $root | Out-Null
    $file = Join-Path $root 'download.txt'
    [IO.File]::WriteAllText($file, 'user channel fixture', [Text.Encoding]::ASCII)
    $job = Start-Job -ArgumentList $EchoPort -ScriptBlock {
        param($port)
        $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, $port)
        $listener.Start()
        try {
            while ($true) {
                $socket = $listener.AcceptTcpClient()
                try {
                    $stream = $socket.GetStream()
                    $bytes = New-Object byte[] 65536
                    while (($count = $stream.Read($bytes, 0, $bytes.Length)) -gt 0) {
                        $stream.Write($bytes, 0, $count)
                    }
                } finally { $socket.Dispose() }
            }
        } finally { $listener.Stop() }
    }
    try {
        $fixture = [ordered]@{
            sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
            session = [Diagnostics.Process]::GetCurrentProcess().SessionId
            profile = $env:USERPROFILE
            directory = $name
            echo_port = $EchoPort
            clipboard_text = 'remote-' + $name
        }
        $json = $fixture | ConvertTo-Json
        if ($FixtureFile) { [IO.File]::WriteAllText([IO.Path]::GetFullPath($FixtureFile), $json) }
        $json
        Write-Host 'Keep this window open. Copy the JSON to the controller.'
        Write-Host 'While the controller runs clip: text publishes text; files publishes a real file; inspect reads clipboard formats; quit cleans up.'
        while ($true) {
            $action = Read-Host 'text / files / inspect / quit'
            if ($action -eq 'quit') { break }
            if ($action -eq 'text') { [Windows.Forms.Clipboard]::SetText($fixture.clipboard_text) }
            if ($action -eq 'files') {
                $paths = New-Object Collections.Specialized.StringCollection
                [void]$paths.Add($file)
                [Windows.Forms.Clipboard]::SetFileDropList($paths)
            }
            if ($action -eq 'inspect') {
                $object = [Windows.Forms.Clipboard]::GetDataObject()
                if ($null -ne $object) { $object.GetFormats() }
                if ([Windows.Forms.Clipboard]::ContainsText()) { [Windows.Forms.Clipboard]::GetText() }
            }
            if ($job.State -eq 'Failed') { Receive-Job $job; throw 'Echo listener failed' }
        }
    } finally {
        Stop-Job $job
        Remove-Job $job
        Remove-Item -LiteralPath $root -Recurse -Force
    }
    exit 0
}

if (!$DeviceId -or !$Server) { throw 'DeviceId and Server are required' }
$cli = (Resolve-Path -LiteralPath $CliPath).Path
$connection = @($DeviceId, '--server', $Server)
# Optional for unattended tests; it is never printed by this script.
if ($env:KD_TEST_PASSWORD) { $connection += @('--password', $env:KD_TEST_PASSWORD) }
function Invoke-Cli([string[]]$Items, [string]$ExpectedError = '') {
    $savedPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $output = @(& $cli @Items 2>&1 | ForEach-Object { "$_" }) -join "`n"
        $status = $LASTEXITCODE
    } finally { $ErrorActionPreference = $savedPreference }
    if ($ExpectedError) {
        if ($output -notmatch $ExpectedError) { throw "Expected $ExpectedError; exit=$status; output=$output" }
    } elseif ($status -ne 0) { throw "CLI failed ($status): $output" }
    return $output
}
if ($Mode -in @('Unavailable', 'PolicyDenied')) {
    $expected = if ($Mode -eq 'Unavailable') { 'unavailable' } else { 'not permitted' }
    if ($Mode -eq 'Unavailable') {
        Invoke-Cli (@('files', 'ls') + $connection) $expected
        Invoke-Cli (@('clip') + $connection + @('--duration', '2')) $expected
    }
    Invoke-Cli (@('term') + $connection + @('--shell', 'cmd.exe', '--command', 'echo unexpected')) $expected
    # A forward opens its remote channel only after a local TCP client connects.
    Write-Host "Also open forward as shown in the README and send a local connection; expect $expected."
    exit 0
}

if (!$FixtureFile) { throw 'Verify requires the JSON emitted by Fixture' }
$fixture = Get-Content -LiteralPath $FixtureFile -Raw | ConvertFrom-Json
if ($fixture.directory -notmatch '^feature-check-[a-f0-9]{32}$') { throw 'Invalid fixture directory' }
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('feature-client-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $scratch | Out-Null
try {
    $upload = Join-Path $scratch 'upload.txt'
    [IO.File]::WriteAllText($upload, 'controller upload', [Text.Encoding]::ASCII)
    Invoke-Cli (@('files', 'put') + $connection + @($upload, $fixture.directory, '--policy', 'overwrite'))
    $listing = Invoke-Cli (@('files', 'ls') + $connection + @($fixture.directory))
    if ($listing -notmatch 'download.txt' -or $listing -notmatch 'upload.txt') { throw 'Missing user-root files' }
    Invoke-Cli (@('files', 'get') + $connection + @(($fixture.directory + '/download.txt'), $scratch, '--policy', 'overwrite'))
    if ([IO.File]::ReadAllText((Join-Path $scratch 'download.txt')) -cne 'user channel fixture') { throw 'Download content differs' }
    $returned = Join-Path $scratch 'returned'
    New-Item -ItemType Directory -Path $returned | Out-Null
    Invoke-Cli (@('files', 'get') + $connection + @(($fixture.directory + '/upload.txt'), $returned, '--policy', 'overwrite'))
    if ((Get-FileHash $upload).Hash -ne (Get-FileHash (Join-Path $returned 'upload.txt')).Hash) { throw 'Upload round-trip differs' }
    Invoke-Cli (@('files', 'ls') + $connection + @('../')) 'invalid'
    $cmd = Invoke-Cli (@('term') + $connection + @('--shell', 'cmd.exe', '--command', 'whoami /user & echo KD_HOME=%USERPROFILE%'))
    if (!$cmd.Contains($fixture.sid) -or !$cmd.Contains($fixture.profile)) { throw 'cmd identity/home mismatch' }
    $command = "Write-Output ('KD_SID=' + [Security.Principal.WindowsIdentity]::GetCurrent().User.Value); Write-Output ('KD_SESSION=' + [Diagnostics.Process]::GetCurrentProcess().SessionId)"
    $ps = Invoke-Cli (@('term') + $connection + @('--shell', 'powershell.exe', '--command', $command))
    if (!$ps.Contains('KD_SID=' + $fixture.sid) -or $ps -notmatch ('KD_SESSION=' + $fixture.session + '\b')) { throw 'PowerShell identity/session mismatch' }
    $request = @{ executable = $cli; items = @('forward') + $connection + @('-L', ('0:127.0.0.1:' + $fixture.echo_port), '--duration', '5') }
    $forward = Start-Job -ArgumentList $request -ScriptBlock {
        param($request)
        $items = $request.items
        & $request.executable @items 2>&1
        if ($LASTEXITCODE -ne 0) { throw 'forward failed' }
    }
    try {
        $deadline = [DateTime]::UtcNow.AddSeconds(60)
        do {
            $output = @(Receive-Job $forward -Keep -ErrorAction Continue) -join "`n"
            if ($output -match 'Forwarding 127\.0\.0\.1:(\d+)') { $localPort = [int]$Matches[1]; break }
            if ($forward.State -eq 'Failed' -or [DateTime]::UtcNow -gt $deadline) { throw "No forward listener: $output" }
            Start-Sleep -Milliseconds 100
        } while ($true)
        $socket = [Net.Sockets.TcpClient]::new('127.0.0.1', $localPort)
        try {
            $stream = $socket.GetStream()
            $stream.ReadTimeout = 10000
            $bytes = [Text.Encoding]::ASCII.GetBytes('forward echo')
            $stream.Write($bytes, 0, $bytes.Length)
            $received = New-Object byte[] $bytes.Length
            $count = 0
            while ($count -lt $received.Length) {
                $n = $stream.Read($received, $count, $received.Length - $count)
                if ($n -eq 0) { throw 'Forward closed before echo completed' }
                $count += $n
            }
            if ([Text.Encoding]::ASCII.GetString($received) -cne 'forward echo') { throw 'Forward echo differs' }
        } finally { $socket.Dispose() }
    } finally { Stop-Job $forward; Remove-Job $forward }
    Write-Host 'PASS files, root containment, cmd identity, PowerShell identity/session, forward bytes'
    Write-Host 'Run the following command and perform the native clipboard/Explorer checks in README.'
    Write-Host 'Clipboard checks require a separate controller desktop; loopback uses the same clipboard.'
    Invoke-Cli (@('clip') + $connection + @('--duration', '60'))
    Write-Host 'Clipboard command completed; inspect text and real pasted files before accepting it.'
} finally { Remove-Item -LiteralPath $scratch -Recurse -Force }
