[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Install', 'Uninstall', 'AssertAbsent')]
    [string]$Action,
    [string]$PackageDir,
    [string]$Cli,
    [string]$LogPath,
    [switch]$IfInstalled
)

$ErrorActionPreference = 'Stop'
$oldModulePath = $env:PSModulePath
$env:PSModulePath = [IO.Path]::Combine($PSHOME, 'Modules')
# Resolve defaults after Windows PowerShell 5.1 initializes $PSScriptRoot.
if (-not $PackageDir) { $PackageDir = Join-Path $PSScriptRoot 'virtual-display' }
if (-not $Cli) { $Cli = Join-Path $PSScriptRoot 'kubedesk.exe' }
$instance = 'ROOT\KubeDeskVirtualDisplay\0000'
$name = 'KubeDeskVirtualDisplay'
$pnputil = Join-Path ([Environment]::SystemDirectory) 'pnputil.exe'
$certificateKey = 'HKLM:\SOFTWARE\KubeDesk\VirtualDisplay'
$certificateValue = 'SigningThumbprints'
$certificateSubject = 'CN=KubeDesk Virtual Display Driver (this computer only)'

function Get-VirtualDisplayDevice([switch]$PresentOnly) {
    # -PresentOnly:$false would select only devices that are not present.
    if ($PresentOnly) {
        Get-PnpDevice -PresentOnly -InstanceId $instance -ErrorAction SilentlyContinue
    } else {
        Get-PnpDevice -InstanceId $instance -ErrorAction SilentlyContinue
    }
}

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
    $ErrorActionPreference = 'Continue'
    & $pnputil @args 2>&1 | ForEach-Object { Write-Host "$_" }
    if ($LASTEXITCODE -ne 0) { throw "PnPUtil $($args[0]) returned $LASTEXITCODE" }
}

function Remove-Driver {
    $removed = $true
    if (Get-VirtualDisplayDevice) {
        try {
            Invoke-PnpUtil /remove-device $instance
        } catch {
            $removed = $false
            Write-Host "Could not remove the virtual display device. $_"
        }
    }
    foreach ($driver in @(Get-VirtualDisplayPackages)) {
        try {
            Invoke-PnpUtil /delete-driver $driver.Driver /uninstall
        } catch {
            $removed = $false
            Write-Host "Could not delete virtual display driver $($driver.Driver). $_"
        }
    }
    if (-not $removed) { throw 'Retry removal of the virtual display device and driver packages.' }
}

function Set-ManagedCertificates([string[]]$Thumbprints) {
    if ($Thumbprints.Count -gt 0) {
        if (-not (Test-Path -LiteralPath $certificateKey)) {
            New-Item -Path $certificateKey -Force | Out-Null
        }
        New-ItemProperty -LiteralPath $certificateKey -Name $certificateValue -PropertyType MultiString -Value $Thumbprints -Force | Out-Null
    } elseif (Test-Path -LiteralPath $certificateKey) {
        Remove-ItemProperty -LiteralPath $certificateKey -Name $certificateValue
    }
    $script:managedThumbprints = $Thumbprints
}

function Remove-ManagedCertificates([string[]]$Thumbprints) {
    $failed = @()
    foreach ($thumbprint in $Thumbprints) {
        if ($thumbprint -notmatch '^[0-9A-F]{40}$' -or $thumbprint -notin $script:managedThumbprints) { continue }
        $removed = $true
        foreach ($store in 'My', 'TrustedPublisher', 'Root') {
            try {
                $path = "Cert:\LocalMachine\$store\$thumbprint"
                if (Test-Path -LiteralPath $path) {
                    if ($store -eq 'My') {
                        Remove-Item -LiteralPath $path -DeleteKey
                    } else {
                        Remove-Item -LiteralPath $path
                    }
                }
            } catch {
                $removed = $false
                Write-Host "Certificate cleanup failed in $store for $thumbprint. $_"
            }
        }
        if (-not $removed) {
            $failed += $thumbprint
            continue
        }
        try {
            Set-ManagedCertificates @($script:managedThumbprints | Where-Object { $_ -ne $thumbprint })
            Write-Host "Removed local virtual display certificate $thumbprint."
        } catch {
            $failed += $thumbprint
            Write-Host "Could not update the record for certificate $thumbprint. $_"
        }
    }
    if ($failed.Count -gt 0) { throw 'Retry cleanup for the recorded virtual display certificates.' }
}

function Add-PublicCertificate($Certificate, [string]$StoreName) {
    $store = [Security.Cryptography.X509Certificates.X509Store]::new($StoreName, 'LocalMachine')
    try {
        $store.Open('ReadWrite')
        $store.Add($Certificate)
    } finally {
        $store.Dispose()
    }
}

function New-SignedCatalog([string]$Path, [string]$KeyName) {
    $providerName = 'Microsoft Software Key Storage Provider'
    $provider = [Security.Cryptography.CngProvider]::new($providerName)
    $keyOptions = [Security.Cryptography.CngKeyOpenOptions]::MachineKey
    $certificate = $null
    try {
        Write-Host "Creating local virtual display signing key $KeyName."
        $options = @{
            Type = 'Custom'
            Subject = $certificateSubject
            CertStoreLocation = 'Cert:\LocalMachine\My'
            Provider = $providerName
            Container = $KeyName
            KeyAlgorithm = 'RSA'
            KeyLength = 2048
            HashAlgorithm = 'SHA256'
            KeyExportPolicy = 'NonExportable'
            KeyUsage = 'DigitalSignature'
            KeyUsageProperty = 'Sign'
            NotAfter = (Get-Date).AddYears(10)
            TextExtension = @('2.5.29.19={critical}{text}ca=0', '2.5.29.37={text}1.3.6.1.5.5.7.3.3')
        }
        $certificate = New-SelfSignedCertificate @options
        $script:newThumbprint = $certificate.Thumbprint
        Write-Host "Created local virtual display certificate $script:newThumbprint."
        Set-ManagedCertificates @($script:managedThumbprints + $script:newThumbprint)
        $originalHash = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
        $signature = Set-AuthenticodeSignature -LiteralPath $Path -Certificate $certificate -HashAlgorithm SHA256 -IncludeChain Signer
        if ((Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -eq $originalHash) {
            throw "Could not sign the virtual display catalog. $($signature.StatusMessage)"
        }
        $public = [Security.Cryptography.X509Certificates.X509Certificate2]::new($certificate.RawData)
        try {
            $script:exitCode = 20
            Add-PublicCertificate $public 'Root'
            Add-PublicCertificate $public 'TrustedPublisher'
            $signature = Get-AuthenticodeSignature -LiteralPath $Path
            if ($signature.SignerCertificate -and $signature.SignerCertificate.Thumbprint -ne $script:newThumbprint) {
                $script:exitCode = 21
                throw 'The signed catalog returned an unexpected signer.'
            }
            if ($signature.Status -ne 'Valid') {
                throw "Windows rejected the local virtual display certificate. $($signature.StatusMessage)"
            }
            $script:exitCode = 21
        } finally {
            $public.Dispose()
        }
    } finally {
        try {
            if ($certificate) {
                $certificate.Dispose()
                Remove-Item -LiteralPath "Cert:\LocalMachine\My\$script:newThumbprint" -DeleteKey
            }
        } finally {
            # Also handle a key created before the certificate cmdlet returned.
            if ([Security.Cryptography.CngKey]::Exists($KeyName, $provider, $keyOptions)) {
                $key = [Security.Cryptography.CngKey]::Open($KeyName, $provider, $keyOptions)
                try { $key.Delete() } finally { $key.Dispose() }
            }
        }
        Write-Host "Removed local virtual display signing key $KeyName."
    }
}

$exitCode = if ($Action -eq 'Uninstall') { 22 } else { 21 }
$lock = $null
$locked = $false
$transcript = $false
$newThumbprint = $null
$managedThumbprints = @()
$driverChanged = $false
$temporaryCatalog = $null
$backupCatalog = $null
$catalogReplaced = $false
$success = $false
try {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        $exitCode = 11
        throw 'Virtual display setup requires administrator privileges.'
    }
    $lockSecurity = [Security.AccessControl.MutexSecurity]::new()
    foreach ($sid in 'S-1-5-18', 'S-1-5-32-544') {
        $account = [Security.Principal.SecurityIdentifier]::new($sid)
        $rule = [Security.AccessControl.MutexAccessRule]::new($account, 'FullControl', 'Allow')
        $lockSecurity.AddAccessRule($rule)
    }
    $created = $false
    $lock = [Threading.Mutex]::new($false, 'Global\KubeDeskVirtualDisplaySetup', [ref]$created, $lockSecurity)
    try { $locked = $lock.WaitOne(0) } catch [Threading.AbandonedMutexException] { $locked = $true }
    if (-not $locked) {
        $exitCode = 12
        throw 'Another virtual display setup operation is in progress.'
    }
    if ($LogPath) {
        Start-Transcript -LiteralPath $LogPath -Append | Out-Null
        $transcript = $true
    }
    if (Test-Path -LiteralPath $certificateKey) {
        $record = Get-ItemProperty -LiteralPath $certificateKey
        $managedThumbprints = @($record.$certificateValue | Where-Object { $_ })
    }
    switch ($Action) {
        'Install' {
            if ($IfInstalled -and -not (Get-VirtualDisplayDevice -PresentOnly)) { break }
            $inf = Join-Path $PackageDir "$name.inf"
            $catalog = Join-Path $PackageDir "$name.cat"
            foreach ($path in $inf, $catalog, (Join-Path $PackageDir "$name.dll"), $Cli) {
                if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
                    $exitCode = 10
                    throw "The bundled virtual display driver is unavailable. Missing $path."
                }
            }
            $inf = (Resolve-Path -LiteralPath $inf).Path
            $catalog = (Resolve-Path -LiteralPath $catalog).Path
            $signature = Get-AuthenticodeSignature -LiteralPath $catalog
            if ($signature.Status -eq 'Valid' -and (Invoke-Cli virtual-display check-package $inf) -eq 0) {
                $signer = $signature.SignerCertificate.Thumbprint
                Write-Host "Using the trusted virtual display catalog signer $signer."
            } else {
                $operationId = [Guid]::NewGuid().ToString('N')
                $temporaryCatalog = "$catalog.$operationId.cat"
                $backupCatalog = "$catalog.$operationId.bak"
                Copy-Item -LiteralPath $catalog -Destination $temporaryCatalog
                New-SignedCatalog $temporaryCatalog "$name-$operationId"
                [IO.File]::Replace($temporaryCatalog, $catalog, $backupCatalog)
                $catalogReplaced = $true
                $verdict = Invoke-Cli virtual-display check-package $inf
                if ($verdict -eq 20) { $exitCode = 20 }
                if ($verdict -ne 0) {
                    throw 'SetupAPI rejected the signed catalog for the virtual display INF.'
                }
                $signer = $newThumbprint
            }

            # Replace the staged package even when two app versions ship the same DriverVer.
            Remove-Driver
            $driverChanged = $true
            Remove-ManagedCertificates @($managedThumbprints | Where-Object { $_ -ne $signer })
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
            try {
                Remove-Driver
            } finally {
                Remove-ManagedCertificates $managedThumbprints
            }
        }
        'AssertAbsent' {
            if ((Get-VirtualDisplayDevice) -or (Get-VirtualDisplayPackages) -or $managedThumbprints.Count -gt 0) {
                throw 'A virtual display device, driver package or local certificate is already installed.'
            }
        }
    }
    $success = $true
    $exitCode = 0
} catch {
    Write-Host "Virtual display $Action failed (exit $exitCode). $_"
    if ($Action -eq 'Install') {
        if ($driverChanged) {
            try { Remove-Driver } catch { Write-Host "Driver rollback failed. $_" }
        }
        try {
            if ($driverChanged) {
                Remove-ManagedCertificates $managedThumbprints
            } elseif ($newThumbprint) {
                Remove-ManagedCertificates @($newThumbprint)
            }
        } catch { Write-Host "Certificate rollback failed. $_" }
        if ($catalogReplaced) {
            try {
                [IO.File]::Replace($backupCatalog, $catalog, [NullString]::Value)
                $catalogReplaced = $false
            } catch { Write-Host "Catalog rollback failed. Backup: $backupCatalog. $_" }
        }
    }
} finally {
    try {
        if ($temporaryCatalog -and (Test-Path -LiteralPath $temporaryCatalog)) {
            Remove-Item -LiteralPath $temporaryCatalog
        }
        if ($success -and $backupCatalog -and (Test-Path -LiteralPath $backupCatalog)) {
            Remove-Item -LiteralPath $backupCatalog
        }
    } catch {
        Write-Host "Temporary catalog cleanup failed. $_"
        if ($exitCode -eq 0) { $exitCode = 21 }
    } finally {
        if ($transcript) { Stop-Transcript -ErrorAction SilentlyContinue | Out-Null }
        if ($locked) { $lock.ReleaseMutex() }
        if ($lock) { $lock.Dispose() }
        $env:PSModulePath = $oldModulePath
    }
}
exit $exitCode
