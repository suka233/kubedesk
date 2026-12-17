#!/bin/sh
set -eu

if [ "$#" -ne 3 ]; then
    echo "Usage: sh build-cross.sh XWIN_ROOT WDK_CONTENT_ROOT OUTPUT_DIR" >&2
    exit 2
fi
xwin=$1
wdk=$2
output=$3
source=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
kit=10.0.26100.0
umdf=2.31
iddcx=1.4
mkdir -p "$output"

"${CLANG_CL:-clang-cl}" --target=x86_64-pc-windows-msvc /nologo /c /O2 /MT /std:c++17 /EHsc /W4 /WX \
    -Wno-duplicate-decl-specifier \
    /DUNICODE /D_UNICODE /DWIN32_LEAN_AND_MEAN /DWINVER=0x0a00 /D_WIN32_WINNT=0x0a00 \
    /DUMDF_USING_NTSTATUS /DUMDF_VERSION_MAJOR=2 /DUMDF_VERSION_MINOR=31 \
    /DIDDCX_VERSION_MAJOR=1 /DIDDCX_VERSION_MINOR=4 /DNTDDI_VERSION=0x0a000008 \
    /imsvc"$xwin/crt/include" /imsvc"$xwin/sdk/include/ucrt" /imsvc"$xwin/sdk/include/um" \
    /imsvc"$xwin/sdk/include/shared" /imsvc"$wdk/Include/$kit/shared" \
    /imsvc"$wdk/Include/wdf/umdf/$umdf" /imsvc"$wdk/Include/$kit/um/iddcx/$iddcx" \
    /Fo"$output/" -- "$source/driver.cpp" "$source/mode.cpp"

"${LLD_LINK:-lld-link}" /nologo /dll /subsystem:windows,10.00 /machine:x64 \
    /out:"$output/KubeDeskVirtualDisplay.dll" \
    /libpath:"$xwin/crt/lib/x86_64" /libpath:"$xwin/sdk/lib/ucrt/x86_64" \
    /libpath:"$xwin/sdk/lib/um/x86_64" "$output/driver.obj" "$output/mode.obj" \
    "$wdk/Lib/wdf/umdf/x64/$umdf/WdfDriverStubUm.lib" \
    "$wdk/Lib/$kit/um/x64/iddcx/$iddcx/iddcxstub.lib" \
    kernel32.lib ntdll.lib advapi32.lib d3d11.lib dxgi.lib
