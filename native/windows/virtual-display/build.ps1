[CmdletBinding()]
param(
    [string]$OutputDir = "target/windows-virtual-display",
    [string]$WdkContentRoot
)

$ErrorActionPreference = 'Stop'
if (-not [IO.Path]::IsPathRooted($OutputDir)) {
    $OutputDir = Join-Path (Get-Location).Path $OutputDir
}
$OutputDir = [IO.Path]::GetFullPath($OutputDir)
$work = Join-Path $OutputDir 'build'
$package = Join-Path $OutputDir 'package'
New-Item -ItemType Directory -Force $work, $package | Out-Null

function Invoke-Checked {
    param([string]$Exe, [string[]]$Arguments)
    & $Exe @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Exe exited with code $LASTEXITCODE" }
}

if (-not (Get-Command cl.exe -ErrorAction SilentlyContinue) -or $env:VSCMD_ARG_TGT_ARCH -ne 'x64') {
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
    $vs = & $vswhere -latest -products '*' -version '[17.0,18.0)' `
        -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    if (-not $vs) { throw 'Install Visual Studio 2022 Build Tools with C++ x64 tools and the Windows SDK.' }
    $developer = Join-Path $vs 'Common7/Tools/VsDevCmd.bat'
    $variables = & $env:ComSpec /d /c "call `"$developer`" -no_logo -arch=x64 -host_arch=x64 >nul && set"
    if ($LASTEXITCODE -ne 0) { throw 'Could not initialize the Visual Studio C++ environment.' }
    foreach ($line in $variables) {
        if ($line -match '^(PATH|INCLUDE|LIB|LIBPATH|WindowsSdkDir|WindowsSDKVersion)=(.*)$') {
            [Environment]::SetEnvironmentVariable($Matches[1], $Matches[2], 'Process')
        }
    }
}

$kit = '10.0.26100.0'
$umdf = '2.31'
$iddcx = '1.4'
if ($WdkContentRoot) {
    $WdkContentRoot = (Resolve-Path -LiteralPath $WdkContentRoot).Path
} else {
    $wdkVersion = '10.0.26100.6584'
    $wdkName = 'microsoft.windows.wdk.x64'
    $wdk = Join-Path $work "wdk-$wdkVersion"
    $WdkContentRoot = Join-Path $wdk 'c'
    if (-not (Test-Path -LiteralPath (Join-Path $wdk "$wdkName.nuspec"))) {
        $zip = Join-Path $work "wdk-$wdkVersion.zip"
        Invoke-WebRequest -UseBasicParsing -Uri "https://api.nuget.org/v3-flatcontainer/$wdkName/$wdkVersion/$wdkName.$wdkVersion.nupkg" -OutFile $zip
        Expand-Archive -LiteralPath $zip -DestinationPath $wdk -Force
    }
}

$driver = Join-Path $package 'KubeDeskVirtualDisplay.dll'
$inf = Join-Path $package 'KubeDeskVirtualDisplay.inf'
$cat = Join-Path $package 'KubeDeskVirtualDisplay.cat'
$driverObject = Join-Path $work 'driver.obj'
$modeObject = Join-Path $work 'mode.obj'
$testObject = Join-Path $work 'mode_test.obj'
$test = Join-Path $work 'mode-test.exe'
$common = @('/nologo', '/c', '/O2', '/MT', '/std:c++17', '/EHsc', '/W4', '/WX')
$flags = $common + @(
    '/DUNICODE', '/D_UNICODE', '/DWIN32_LEAN_AND_MEAN', '/DWINVER=0x0a00', '/D_WIN32_WINNT=0x0a00',
    '/DUMDF_USING_NTSTATUS', '/DUMDF_VERSION_MAJOR=2', '/DUMDF_VERSION_MINOR=31',
    '/DIDDCX_VERSION_MAJOR=1', '/DIDDCX_VERSION_MINOR=4', '/DNTDDI_VERSION=0x0a000008',
    # Treat WDK headers as system headers, as build-cross.sh does with /imsvc. Newer MSVC
    # releases warn about padding inside wdfrequest.h, and /WX would turn that into an error.
    '/external:W0', "/external:I$WdkContentRoot/Include/$kit/shared",
    "/external:I$WdkContentRoot/Include/wdf/umdf/$umdf", "/external:I$WdkContentRoot/Include/$kit/um/iddcx/$iddcx"
)
Invoke-Checked cl.exe ($flags + @("/Fo$driverObject", (Join-Path $PSScriptRoot 'driver.cpp')))
Invoke-Checked cl.exe ($common + @("/Fo$modeObject", (Join-Path $PSScriptRoot 'mode.cpp')))
Invoke-Checked link.exe @(
    '/nologo', '/dll', '/machine:x64', '/subsystem:windows,10.00', "/out:$driver",
    "/implib:$work/KubeDeskVirtualDisplay.lib", $driverObject, $modeObject,
    "$WdkContentRoot/Lib/wdf/umdf/x64/$umdf/WdfDriverStubUm.lib",
    "$WdkContentRoot/Lib/$kit/um/x64/iddcx/$iddcx/iddcxstub.lib",
    'kernel32.lib', 'ntdll.lib', 'advapi32.lib', 'd3d11.lib', 'dxgi.lib'
)

Invoke-Checked cl.exe ($common + @("/Fo$testObject", (Join-Path $PSScriptRoot 'mode_test.cpp')))
Invoke-Checked link.exe @('/nologo', "/out:$test", $modeObject, $testObject)
Invoke-Checked $test @()
$edid = & $test --edid-3840x2400-144
$fixture = (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'mode-3840x2400-144.hex') -Raw).Trim()
if ($LASTEXITCODE -ne 0 -or $edid -cne $fixture) { throw 'The generated EDID differs from the Rust test fixture.' }

Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'KubeDeskVirtualDisplay.inf') -Destination $inf -Force
if (Test-Path -LiteralPath $cat) { Remove-Item -LiteralPath $cat }
$inf2cat = Join-Path $WdkContentRoot "bin/$kit/x86/Inf2Cat.exe"
Invoke-Checked $inf2cat @("/driver:$package", '/os:10_VB_X64,10_CO_X64,10_NI_X64,10_GE_X64', '/uselocaltime')
if (-not (Test-Path -LiteralPath $cat)) { throw 'Inf2Cat did not produce the driver catalog.' }
Write-Output "Unsigned driver package: $package"
