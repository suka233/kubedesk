param(
    [switch]$CaptureBaseline,
    [string]$BaselinePath,
    [string]$BrandFile,
    [string]$InstallDir,
    [string]$DataDirectory,
    [switch]$Purged
)
$ErrorActionPreference = 'Stop'

# Read raw bytes in the native registry view without opening a writable key.
function Initialize-PolicyReader {
Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
public static class ServicePolicyReader {
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode)]
    private static extern int RegOpenKeyEx(IntPtr root, string path, uint options, uint access, out IntPtr key);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode)]
    private static extern int RegQueryValueEx(IntPtr key, string name, IntPtr reserved, out uint type, byte[] data, ref uint length);
    [DllImport("advapi32.dll")]
    private static extern int RegCloseKey(IntPtr key);
    public static object Read() {
        IntPtr key;
        int result = RegOpenKeyEx(new IntPtr(unchecked((int)0x80000002)), @"SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System", 0, 0x20119 | 0x100, out key);
        if (result == 2) return new { present = false, kind = 0u, bytes = "" };
        if (result != 0) throw new Win32Exception(result);
        try {
            uint length = 0, kind;
            result = RegQueryValueEx(key, "SoftwareSASGeneration", IntPtr.Zero, out kind, null, ref length);
            if (result == 2) return new { present = false, kind = 0u, bytes = "" };
            if (result != 0) throw new Win32Exception(result);
            if (length > 1048576) throw new InvalidOperationException("Registry value exceeds size limit");
            byte[] data = new byte[length];
            result = RegQueryValueEx(key, "SoftwareSASGeneration", IntPtr.Zero, out kind, data, ref length);
            if (result != 0) throw new Win32Exception(result);
            Array.Resize(ref data, (int)length);
            return new { present = true, kind = kind, bytes = Convert.ToBase64String(data) };
        } finally { RegCloseKey(key); }
    }
}
'@ | Out-Null
}

function Test-MachineKey([string]$Path) {
    $root = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, [Microsoft.Win32.RegistryView]::Registry64)
    try {
        $key = $root.OpenSubKey($Path, $false)
        if ($null -eq $key) { return $false }
        $key.Dispose()
        return $true
    } finally { $root.Dispose() }
}

try {
    Initialize-PolicyReader
    if ($CaptureBaseline) {
        if (-not $BrandFile -or -not $InstallDir) { throw 'Baseline requires -BrandFile and -InstallDir' }
        $brand = Get-Content -LiteralPath $BrandFile -Raw | ConvertFrom-Json
        if (-not $DataDirectory) { $DataDirectory = Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) $brand.product_name }
        $baseline = [ordered]@{
            schema = 1
            application_id = $brand.application_id
            product_name = $brand.product_name
            install_dir = [IO.Path]::GetFullPath($InstallDir)
            data_directory = [IO.Path]::GetFullPath($DataDirectory)
            identity_sha256 = $(if (Test-Path -LiteralPath (Join-Path $DataDirectory 'identity.key')) { (Get-FileHash -LiteralPath (Join-Path $DataDirectory 'identity.key') -Algorithm SHA256).Hash } else { $null })
            sas = [ServicePolicyReader]::Read()
        }
        $baseline | ConvertTo-Json -Depth 8
        exit 0
    }
    if (-not $BaselinePath) { throw 'Verification requires -BaselinePath captured before installation' }
    $baseline = Get-Content -LiteralPath $BaselinePath -Raw | ConvertFrom-Json
    if ($baseline.schema -ne 1) { throw 'Unsupported baseline schema' }
    $serviceName = "$($baseline.application_id).agent"
    $firewallName = "$($baseline.application_id).agent.udp"
    $service = @(Get-CimInstance Win32_Service | Where-Object { $_.Name -eq $serviceName })
    $firewall = @(Get-NetFirewallRule -PolicyStore PersistentStore | Where-Object { $_.Name -eq $firewallName })
    $programs = Join-Path ([Environment]::GetFolderPath('CommonPrograms')) $baseline.product_name
    $desktop = Join-Path ([Environment]::GetFolderPath('CommonDesktopDirectory')) "$($baseline.product_name).lnk"
    $sas = [ServicePolicyReader]::Read()
    $identity = Join-Path $baseline.data_directory 'identity.key'
    $identityPresent = Test-Path -LiteralPath $identity -PathType Leaf
    $identityUnchanged = $true
    if (-not $Purged -and $baseline.identity_sha256) {
        $identityUnchanged = $identityPresent -and ((Get-FileHash -LiteralPath $identity -Algorithm SHA256).Hash -ceq $baseline.identity_sha256)
    }
    $checks = [ordered]@{
        service_absent = ($service.Count -eq 0)
        service_registry_absent = (-not (Test-MachineKey "SYSTEM\CurrentControlSet\Services\$serviceName"))
        program_directory_absent = (-not (Test-Path -LiteralPath $baseline.install_dir))
        start_menu_absent = (-not (Test-Path -LiteralPath $programs))
        desktop_shortcut_absent = (-not (Test-Path -LiteralPath $desktop))
        uninstall_registry_absent = (-not (Test-MachineKey "SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$($baseline.application_id)"))
        install_registry_absent = (-not (Test-MachineKey "SOFTWARE\$($baseline.application_id)\Agent"))
        firewall_rule_absent = ($firewall.Count -eq 0)
        sas_restored = (($sas.present -eq $baseline.sas.present) -and ($sas.kind -eq $baseline.sas.kind) -and ($sas.bytes -ceq $baseline.sas.bytes))
        device_data_expected = ((Test-Path -LiteralPath $baseline.data_directory) -ne [bool]$Purged)
        identity_expected = ($identityPresent -ne [bool]$Purged)
        identity_unchanged = $identityUnchanged
    }
    $passed = -not ($checks.Values -contains $false)
    [ordered]@{ schema = 1; passed = $passed; checks = $checks; sas_expected = $baseline.sas; sas_actual = $sas; data_purged = [bool]$Purged } | ConvertTo-Json -Depth 8
    if ($passed) { exit 0 } else { exit 1 }
} catch {
    [ordered]@{ schema = 1; passed = $false; error = $_.Exception.Message } | ConvertTo-Json -Depth 8
    exit 1
}
