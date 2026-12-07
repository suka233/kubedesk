!define TEMP_HOST_NAME "${KD_APP_ID}.temporary"
!define TEMP_HOST_DIR "$PROGRAMFILES64\${TEMP_HOST_NAME}"
!define TEMP_HOST_MUTEX "Global\${KD_APP_ID}.Temporary"

Var TemporaryStep

!macro TemporaryLog MESSAGE
  ${If} $StatusFile != ""
    Push "info:${MESSAGE}"
    Call WriteStatus
  ${EndIf}
!macroend

!macro TemporaryStep STEP
  StrCpy $TemporaryStep "${STEP}"
  !insertmacro TemporaryLog "${STEP}"
!macroend

Function OfferTemporaryCleanup
  System::Call 'kernel32::GetFileAttributesW(w "${TEMP_HOST_DIR}") i.r0'
  ${If} $0 == -1
    Return
  ${EndIf}
  # A live supervisor also holds a reference, even if its launcher was killed.
  System::Call 'kernel32::OpenMutexW(i 0x100000, i 0, w "${TEMP_HOST_MUTEX}") p.r0 ?e'
  Pop $1
  ${If} $0 != 0
    System::Call 'kernel32::CloseHandle(p r0)'
    Return
  ${EndIf}
  ${If} $1 != 2
    Return
  ${EndIf}
  StrCpy $ElevatedExe $EXEPATH
  StrCpy $ElevatedArgs "/CLEAN-ADMIN"
  Call RunElevated
FunctionEnd

Function RemoveTemporaryFiles
  ClearErrors
  System::Call 'kernel32::GetFileAttributesW(w "${TEMP_HOST_DIR}") i.r0 ?e'
  Pop $1
  ${If} $0 == -1
    ${If} $1 != 2
    ${AndIf} $1 != 3
      SetErrors
    ${EndIf}
    Return
  ${EndIf}
  IntOp $1 $0 & 0x410
  ${If} $1 <> 16
    SetErrors
    Return
  ${EndIf}
  SetOutPath "$WINDIR"
  Delete "${TEMP_HOST_DIR}\kubedesk-agent.exe"
  Delete "${TEMP_HOST_DIR}\supervisor.exe"
  ${If} ${Errors}
    Return
  ${EndIf}
  IfFileExists "${TEMP_HOST_DIR}\data\." 0 +2
  RMDir /r "${TEMP_HOST_DIR}\data"
  RMDir "${TEMP_HOST_DIR}"
FunctionEnd

Function RunTemporaryHost
  SetSilent silent
  ${IfNot} ${RunningX64}
    SetErrorLevel 1
    Quit
  ${EndIf}
  ${If} $TemporaryHost == 1
    Call StatusToken
  ${EndIf}
  System::Call 'shell32::IsUserAnAdmin() i.r0'
  ${If} $0 == 0
    StrCpy $ElevatedExe $EXEPATH
    StrCpy $ElevatedArgs "/CLEAN-ADMIN"
    ${If} $TemporaryHost == 1
      StrCpy $ElevatedArgs "/ADMIN-MODE=$StatusTag"
    ${EndIf}
    Call RunElevated
    SetErrorLevel $3
    Quit
  ${EndIf}

  ${If} $CleanTemporaryHost == 1
    Call StatusToken
  ${EndIf}
  Call TryOpenStatus
  !insertmacro TemporaryLog "elevated launcher started"
  !insertmacro TemporaryStep "acquire temporary launcher mutex"
  System::Call 'kernel32::CreateMutexW(p 0, i 1, w "${TEMP_HOST_MUTEX}") p.r0 ?e'
  Pop $1
  ${If} $0 == 0
  ${OrIf} $1 == 183
    !insertmacro TemporaryLog "temporary launcher mutex unavailable, Windows error $1"
    SetErrorLevel 170
    Quit
  ${EndIf}
  # Handle an interruption between CreateService and DeleteService. A service
  # already marked for deletion disappears when it stops and handles close.
  System::Call 'kernel32::GetFileAttributesW(w "${TEMP_HOST_DIR}") i.r0'
  ${If} $0 != -1
    !insertmacro TemporaryStep "clean up an interrupted temporary service"
    ${DisableX64FSRedirection}
    nsExec::Exec '"$SYSDIR\sc.exe" stop "${TEMP_HOST_NAME}"'
    Pop $0
    nsExec::Exec '"$SYSDIR\sc.exe" delete "${TEMP_HOST_NAME}"'
    Pop $0
    ${EnableX64FSRedirection}
    !insertmacro TemporaryLog "temporary service deletion returned $0"
    ${If} $0 != 0
    ${AndIf} $0 != 1060
    ${AndIf} $0 != 1072
      Goto temporary_failed
    ${EndIf}
    Call RemoveTemporaryFiles
    IfErrors temporary_failed
  ${EndIf}
  ${If} $CleanTemporaryHost == 1
    !insertmacro TemporaryLog "temporary cleanup complete"
    SetErrorLevel 0
    Quit
  ${EndIf}
  !insertmacro TemporaryStep "check native Visual C++ runtime"
  ${DisableX64FSRedirection}
  IfFileExists "$SYSDIR\VCRUNTIME140.dll" temporary_runtime_ready
  ${EnableX64FSRedirection}
  Goto temporary_failed
temporary_runtime_ready:
  ${EnableX64FSRedirection}

  # Create a new directory with protected permissions before extracting code.
  !insertmacro TemporaryStep "create protected temporary program directory"
  System::Call 'kernel32::GetFileAttributesW(w "$PROGRAMFILES64") i.r0'
  IntOp $1 $0 & 0x410
  ${If} $1 <> 16
    Goto temporary_failed
  ${EndIf}
  System::Call 'advapi32::ConvertStringSecurityDescriptorToSecurityDescriptorW(w "O:BAD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;;0x001200A0;;;BU)", i 1, *p .r0, p 0) i.r1'
  ${If} $1 == 0
    Goto temporary_failed
  ${EndIf}
  System::Call '*(i 12, p r0, i 0) p.r1'
  System::Call 'kernel32::CreateDirectoryW(w "${TEMP_HOST_DIR}", p r1) i.r2 ?e'
  Pop $R1
  System::Free $1
  System::Call 'kernel32::LocalFree(p r0)'
  ${If} $2 == 0
    !insertmacro TemporaryLog "CreateDirectoryW returned Windows error $R1"
    Goto temporary_failed
  ${EndIf}
  !insertmacro TemporaryStep "extract temporary supervisor image"
  ClearErrors
  SetOutPath "${TEMP_HOST_DIR}"
  IfErrors temporary_rollback
  File /oname=supervisor.exe "${KD_STAGE_DIR}\kubedesk-agent.exe"
  IfErrors temporary_rollback
  !insertmacro TemporaryStep "verify temporary supervisor image"
  System::Call 'bcrypt::BCryptOpenAlgorithmProvider(*p .r0, w "SHA256", p 0, i 0) i.r1'
  ${If} $1 != 0
    Goto temporary_rollback
  ${EndIf}
  StrCpy $HashProvider $0
  System::Alloc 32
  Pop $HashBuffer
  StrCpy $0 "${TEMP_HOST_DIR}\supervisor.exe"
  StrCpy $1 "${KD_AGENT_BYTES}"
  Call HashPayloadFile
  System::Free $HashBuffer
  System::Call 'bcrypt::BCryptCloseAlgorithmProvider(p $HashProvider, i 0)'
  ${If} $0 != "${KD_AGENT_HASH}"
    Goto temporary_rollback
  ${EndIf}
  !insertmacro TemporaryStep "run verified temporary supervisor"
  nsExec::Exec '"${TEMP_HOST_DIR}\supervisor.exe" temporary-host "$StatusTag"'
  Pop $R0
  !insertmacro TemporaryLog "temporary supervisor exited with status $R0"
  !insertmacro TemporaryStep "remove temporary program and data files"
  Call RemoveTemporaryFiles
  IfErrors temporary_failed
  ${If} $R0 != 0
    StrCpy $TemporaryStep "run verified temporary supervisor"
    Goto temporary_failed
  ${EndIf}
  !insertmacro TemporaryLog "temporary cleanup complete"
  SetErrorLevel 0
  Quit
temporary_rollback:
  Call RemoveTemporaryFiles
  ${If} ${Errors}
    !insertmacro TemporaryLog "temporary files could not be removed during rollback"
  ${EndIf}
temporary_failed:
  !insertmacro TemporaryLog "failed at $TemporaryStep"
  SetErrorLevel 1
  Quit
FunctionEnd
