!include "LogicLib.nsh"
!include "FileFunc.nsh"

Var Install
Var AppInstall
Var DesktopShortcut
Var NoService
Var CleanCache
Var TemporaryHost
Var CleanTemporaryHost
Var MigrationDir
Var GuestLink
Var Purge
Var WaitApp
Var StatusTag
Var StatusFile
Var ElevatedExe
Var ElevatedArgs
Var ElevationError
Var ArgumentCount

# Both processes use the same restricted status filename. Tokens are GUIDs,
# never paths supplied to an elevated process.
!macro SetupFunctions PREFIX
Function ${PREFIX}ParseArguments
  System::Call 'kernel32::GetCommandLineW() p.r0'
  System::Call 'shell32::CommandLineToArgvW(p r0, *i .r1) p.r2'
  StrCpy $3 $2
  ${If} $2 == 0
    SetErrorLevel 1
    Quit
  ${EndIf}
  StrCpy $ArgumentCount $1
  ${DoWhile} $1 > 1
    IntOp $1 $1 - 1
    IntOp $2 $2 + ${NSIS_PTR_SIZE}
    System::Call '*$2(p .r4)'
    System::Call 'kernel32::lstrcpynW(w .r5, p r4, i ${NSIS_MAX_STRLEN})'
    StrCpy $6 $5 3
    ${If} $6 == "/D="
    ${OrIf} $6 == "_?="
      # NSIS consumes the rest of the command line as an unquoted path.
      ${ExitDo}
    ${EndIf}
    StrCpy $6 $5 8
    StrCpy $7 $5 9
    StrCpy $8 $5 16
    StrCpy $9 $5 12
    ${If} $5 == "/install"
    ${OrIf} $5 S== "/S"
      StrCpy $Install 1
    ${ElseIf} $5 == "/APP-INSTALL"
      StrCpy $Install 1
      StrCpy $AppInstall 1
    ${ElseIf} $5 == "/DESKTOP"
      StrCpy $DesktopShortcut 1
    ${ElseIf} $5 == "/NOSERVICE"
      StrCpy $NoService 1
    ${ElseIf} $5 == "/CLEAN-CACHE"
      StrCpy $CleanCache 1
    ${ElseIf} $9 == "/ADMIN-MODE="
      StrCpy $TemporaryHost 1
      StrCpy $StatusTag $5 "" 12
    ${ElseIf} $5 == "/CLEAN-ADMIN"
      StrCpy $CleanTemporaryHost 1
    ${ElseIf} $5 == "/PURGE"
      StrCpy $Purge 1
    ${ElseIf} $6 == "/STATUS="
      StrCpy $StatusTag $5 "" 8
    ${ElseIf} $7 == "/MIGRATE="
      StrCpy $MigrationDir $5 "" 9
    ${ElseIf} $8 == "kubedesk://guest"
      StrCpy $GuestLink $5
    ${ElseIf} $5 == "/WAIT-APP"
      StrCpy $WaitApp 1
    ${EndIf}
  ${Loop}
  System::Call 'kernel32::LocalFree(p r3)'
FunctionEnd

Function ${PREFIX}StatusToken
  System::Alloc 16
  Pop $0
  ${If} $StatusTag == ""
    System::Call 'ole32::CoCreateGuid(p r0) i.r1'
  ${Else}
    StrLen $1 $StatusTag
    StrCpy $2 $StatusTag 1
    ${If} $1 != 38
    ${OrIf} $2 != "{"
      SetErrorLevel 1
      Quit
    ${EndIf}
    System::Call 'ole32::CLSIDFromString(w "$StatusTag", p r0) i.r1'
  ${EndIf}
  ${If} $1 == 0
    System::Call 'ole32::StringFromGUID2(p r0, w .r2, i 39) i.r1'
  ${EndIf}
  System::Free $0
  ${If} $1 != 39
    MessageBox MB_OK|MB_ICONSTOP "$(SetupRequestFailed)" /SD IDOK
    SetErrorLevel 1
    Quit
  ${EndIf}
  StrCpy $StatusTag $2
FunctionEnd

Function ${PREFIX}TryOpenStatus
  StrCpy $StatusFile ""
  # Over-the-shoulder elevation can run as a different user. Use a shared
  # directory, create a new file, and allow authenticated users to read it.
  System::Call 'advapi32::ConvertStringSecurityDescriptorToSecurityDescriptorW(w "O:BAD:P(A;;FA;;;SY)(A;;FA;;;BA)(A;;FR;;;AU)", i 1, *p .r0, p 0) i.r1'
  ${If} $1 == 0
    Return
  ${EndIf}
  System::Call '*(i 12, p r0, i 0) p.r1'
  System::Call 'kernel32::CreateFileW(w "$WINDIR\Temp\${KD_APP_ID}-$StatusTag.status", i 0x40000000, i 7, p r1, i 1, i 0x80, p 0) p.r2'
  System::Free $1
  System::Call 'kernel32::LocalFree(p r0)'
  ${If} $2 == -1
    Return
  ${EndIf}
  StrCpy $StatusFile $2
FunctionEnd

Function ${PREFIX}OpenStatus
  Call ${PREFIX}TryOpenStatus
  ${If} $StatusFile == ""
    SetErrorLevel 1
    Quit
  ${EndIf}
FunctionEnd

Function ${PREFIX}WriteStatus
  Exch $9
  FileWrite $StatusFile "$9$\r$\n"
  Pop $9
FunctionEnd

Function ${PREFIX}LockInstallation
  System::Call 'kernel32::CreateMutexW(p 0, i 1, w "Global\${KD_APP_ID}.Installer") p.r0 ?e'
  Pop $1
  ${If} $0 == 0
  ${OrIf} $1 == 183
    Push "reason:busy"
    Call ${PREFIX}WriteStatus
    Push "error:An installation or removal is already in progress."
    Call ${PREFIX}WriteStatus
    SetErrorLevel 1
    Quit
  ${EndIf}
  # The kernel releases the mutex when the process exits.
FunctionEnd

Function ${PREFIX}RunElevated
  # This installer uses the 32-bit Unicode NSIS stub. SHELLEXECUTEINFOW is
  # 60 bytes in that ABI. Keep the process handle to return its exit code.
  # Register inputs keep command-line quotes out of System's call syntax.
  StrCpy $4 $ElevatedExe
  StrCpy $5 $ElevatedArgs
  StrCpy $6 $WINDIR
  System::Call '*(i 60, i 0x540, p 0, w "runas", w r4, w r5, w r6, i 1, p 0, p 0, p 0, p 0, i 0, p 0, p 0) p.r0'
  System::Call 'shell32::ShellExecuteExW(p r0) i.r1 ?e'
  Pop $2
  # System leaves the string buffers allocated when writing struct fields.
  System::Call '*$0(i, i, p, p .r4, p .r5, p .r6, p .r7, i, p, p, p, p, i, p, p .r8)'
  System::Free $4
  System::Free $5
  System::Free $6
  System::Free $7
  System::Free $0
  StrCpy $3 1
  StrCpy $ElevationError 31 # ERROR_GEN_FAILURE
  ${If} $1 == 0
    ${If} $2 != 0
      StrCpy $ElevationError $2
    ${EndIf}
  ${ElseIf} $8 != 0
    System::Call 'kernel32::WaitForSingleObject(p r8, i -1) i.r1'
    ${If} $1 == 0 # WAIT_OBJECT_0
      System::Call 'kernel32::GetExitCodeProcess(p r8, *i .r4) i.r1'
      ${If} $1 != 0
        StrCpy $3 $4
        StrCpy $ElevationError 0
      ${EndIf}
    ${EndIf}
    System::Call 'kernel32::CloseHandle(p r8)'
  ${EndIf}
  ${If} $ElevationError == 1223 # ERROR_CANCELLED
    StrCpy $3 1223
    MessageBox MB_OK|MB_ICONINFORMATION "$(ElevationCancelled)" /SD IDOK
  ${ElseIf} $ElevationError != 0
    MessageBox MB_OK|MB_ICONSTOP "$(ElevationFailed)" /SD IDOK
  ${EndIf}
FunctionEnd
!macroend

!macro Fail PREFIX REASON MESSAGE
  Push "reason:${REASON}"
  Call ${PREFIX}WriteStatus
  Push "error:${MESSAGE}"
  Call ${PREFIX}WriteStatus
  SetErrorLevel 1
  Quit
!macroend

!macro CheckExit PREFIX REASON MESSAGE
  ${If} ${Errors}
  ${OrIf} $0 != 0
    !insertmacro Fail "${PREFIX}" "${REASON}" "${MESSAGE}"
  ${EndIf}
!macroend
