Var RemovalServicePid

Function un.PreflightRemoval
  # Compare against a directory prefix including the separator, even for /D installs.
  StrCpy $R2 "$INSTDIR"
  System::Call 'kernel32::GetLongPathNameW(w "$INSTDIR", w .r0, i ${NSIS_MAX_STRLEN}) i.r1'
  ${If} $1 > 0
  ${AndIf} $1 < ${NSIS_MAX_STRLEN}
    StrCpy $R2 $0
  ${EndIf}
  StrCpy $0 $R2 1 -1
  ${If} $0 != "\"
    StrCpy $R2 "$R2\"
  ${EndIf}
  StrLen $R3 $R2
  ReadRegStr $0 HKLM "${KD_UNINSTALL_KEY}" "DesktopExecutable"
  ${un.GetFileName} "$0" $R4

retry:
  Call un.ReadRemovalServicePid
  ${If} $RemovalServicePid == -1
    Goto process_check_failed
  ${EndIf}
  StrCpy $R6 1
  ${If} $WaitApp == 1
    StrCpy $R6 0
  ${EndIf}
  System::Call 'kernel32::GetTickCount() i.R7'
  ${Do}
    Call un.ScanInstalledProcesses
    ${If} $R5 == 0
      Return
    ${EndIf}
    ${If} $R5 == 2
      Goto process_check_failed
    ${EndIf}
    System::Call 'kernel32::GetTickCount() i.r0'
    IntOp $0 $0 - $R7
    ${If} $0 >= 10000
      ${ExitDo}
    ${EndIf}
    # Send one close request per attempt. The app may be asking for confirmation.
    StrCpy $R6 0
    Sleep 250
  ${Loop}

  MessageBox MB_RETRYCANCEL|MB_ICONEXCLAMATION "Please close ${KD_PRODUCT_NAME}, then retry." /SD IDCANCEL IDRETRY retry
  Push "reason:files_in_use"
  Call un.WriteStatus
  Push "error:Please close ${KD_PRODUCT_NAME}, then retry."
  Call un.WriteStatus
  FileClose $StatusFile
  SetErrorLevel 32 # ERROR_SHARING_VIOLATION
  Quit

process_check_failed:
  MessageBox MB_OK|MB_ICONSTOP "Unable to check for running ${KD_PRODUCT_NAME} programs." /SD IDOK
  !insertmacro Fail "un." "process_check" "Unable to inspect running processes."
FunctionEnd

# The service stop handles this process and the workers it starts.
Function un.ReadRemovalServicePid
  StrCpy $RemovalServicePid -1
  System::Call 'advapi32::OpenSCManagerW(p 0, p 0, i 1) p.r0' # SC_MANAGER_CONNECT
  ${If} $0 == 0
    Return
  ${EndIf}
  System::Call 'advapi32::OpenServiceW(p r0, w "${KD_APP_ID}.agent", i 4) p.r1 ?e' # SERVICE_QUERY_STATUS
  Pop $2
  System::Call 'advapi32::CloseServiceHandle(p r0)'
  ${If} $1 == 0
    ${If} $2 == 1060 # ERROR_SERVICE_DOES_NOT_EXIST
      StrCpy $RemovalServicePid 0
    ${EndIf}
    Return
  ${EndIf}
  System::Alloc 36 # SERVICE_STATUS_PROCESS
  Pop $0
  ${If} $0 != 0
    System::Call 'advapi32::QueryServiceStatusEx(p r1, i 0, p r0, i 36, *i 0) i.r2'
    ${If} $2 != 0
      System::Call '*$0(i, i, i, i, i, i, i, i .r2)'
      StrCpy $RemovalServicePid $2
    ${EndIf}
    System::Free $0
  ${EndIf}
  System::Call 'advapi32::CloseServiceHandle(p r1)'
FunctionEnd

# Returns 0 (clear), 1 (in use), or 2 (snapshot failed) in $R5.
Function un.ScanInstalledProcesses
  StrCpy $R5 0
  System::Call 'kernel32::CreateToolhelp32Snapshot(i 2, i 0) p.r0' # TH32CS_SNAPPROCESS
  ${If} $0 == -1
    StrCpy $R5 2
    Return
  ${EndIf}
  # PROCESSENTRY32W in the x86 Unicode uninstaller is 36 bytes plus 260 WCHARs.
  System::Alloc 556
  Pop $1
  ${If} $1 == 0
    System::Call 'kernel32::CloseHandle(p r0)'
    StrCpy $R5 2
    Return
  ${EndIf}
  System::Call '*$1(i 556)'
  System::Call 'kernel32::Process32FirstW(p r0, p r1) i.r2 ?e'
  Pop $3
  ${While} $2 != 0
    System::Call '*$1(i, i, i .R0, p, i, i, i .r9, i, i, &w260 .r4)'
    ${If} $4 == "kubedesk-agent.exe"
    ${AndIf} $RemovalServicePid != 0
      ${If} $R0 == $RemovalServicePid
      ${OrIf} $9 == $RemovalServicePid
        Goto next_process
      ${EndIf}
    ${EndIf}
    System::Call 'kernel32::OpenProcess(i 0x1000, i 0, i R0) p.r5' # PROCESS_QUERY_LIMITED_INFORMATION
    StrCpy $6 0
    ${If} $5 != 0
      System::Call 'kernel32::QueryFullProcessImageNameW(p r5, i 0, w .R1, *i ${NSIS_MAX_STRLEN}) i.r6'
      ${If} $6 != 0
        System::Call 'kernel32::GetLongPathNameW(w R1, w .r7, i ${NSIS_MAX_STRLEN}) i.r8'
        ${If} $8 > 0
        ${AndIf} $8 < ${NSIS_MAX_STRLEN}
          StrCpy $R1 $7
        ${EndIf}
        StrCpy $7 $R1 $R3
        System::Call 'kernel32::CompareStringOrdinal(w r7, i -1, w R2, i -1, i 1) i.r8'
        StrCpy $7 $R1 "" $R3
        ${If} $8 == 2 # CSTR_EQUAL
        ${AndIf} $7 != "uninstall.exe"
          # NSIS can still have a launcher at the installed uninstall.exe path.
          StrCpy $R5 1
          ${If} $R6 == 1
            Call un.RequestProcessClose
          ${EndIf}
        ${EndIf}
      ${EndIf}
      System::Call 'kernel32::CloseHandle(p r5)'
    ${EndIf}
    ${If} $6 == 0
    ${AndIf} $4 != ""
      # An inaccessible process with an installed executable's name may be ours.
      ${If} $4 == "${KD_DESKTOP_EXE}"
      ${OrIf} $4 == $R4
      ${OrIf} $4 == "kubedesk.exe"
      ${OrIf} $4 == "kubedesk-agent.exe"
        StrCpy $R5 1
      ${EndIf}
    ${EndIf}
next_process:
    System::Call 'kernel32::Process32NextW(p r0, p r1) i.r2 ?e'
    Pop $3
  ${EndWhile}
  System::Free $1
  System::Call 'kernel32::CloseHandle(p r0)'
  ${If} $3 != 18 # ERROR_NO_MORE_FILES
    StrCpy $R5 2
  ${EndIf}
FunctionEnd

# Ask the process in $R0 to close from this interactive desktop. Prefer the
# runner's main-window property so session windows do not receive extra closes.
Function un.RequestProcessClose
  ${un.GetBaseName} "$R1" $9
  System::Call 'user32::GetDesktopWindow() p.r7'
  StrCpy $R8 0
  StrCpy $R9 0
  ${Do}
    System::Call 'user32::FindWindowExW(p r7, p R8, p 0, p 0) p.R8'
    ${If} $R8 == 0
      ${ExitDo}
    ${EndIf}
    System::Call 'user32::GetWindowThreadProcessId(p R8, *i 0 .r8)'
    ${If} $8 != $R0
      ${Continue}
    ${EndIf}
    System::Call 'user32::GetPropW(p R8, w "$9.Desktop") p.r8'
    ${If} $8 != 0
      StrCpy $R9 $R8
      ${ExitDo}
    ${EndIf}
    ${If} $R9 == 0
      System::Call 'user32::GetWindow(p R8, i 4) p.r8' # GW_OWNER
      ${If} $8 == 0
        System::Call 'user32::IsWindowVisible(p R8) i.r8'
        ${If} $8 != 0
          StrCpy $R9 $R8
        ${EndIf}
      ${EndIf}
    ${EndIf}
  ${Loop}
  ${If} $R9 != 0
    System::Call 'user32::GetWindowThreadProcessId(p R9, *i 0 .r8)'
    ${If} $8 == $R0
      System::Call 'user32::PostMessageW(p R9, i 0x10, p 0, p 0)' # WM_CLOSE
    ${EndIf}
  ${EndIf}
FunctionEnd
