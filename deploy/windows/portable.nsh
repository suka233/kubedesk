!include "${KD_PAYLOAD_CHECK}"
!define KD_PORTABLE_LAUNCHER "${KD_PRODUCT_NAME} Setup.exe"

Var RunRoot
Var PayloadDir
Var HashProvider
Var HashBuffer
Var VerifyHashes
Var LauncherDigest

Function ExtractPayload
  ClearErrors
  SetOutPath "$PayloadDir"
  File /r "${KD_STAGE_DIR}\*"
FunctionEnd

# Hash an exact-sized file by mapping it read-only and hashing it with CNG.
# $0 = path (returns hex or empty), $1 = expected length.
Function HashPayloadFile
  System::Call 'kernel32::CreateFileW(w r0, i 0x80000000, i 5, p 0, i 3, i 0x80, p 0) p.r2'
  StrCpy $0 ""
  ${If} $2 == -1
    Return
  ${EndIf}
  System::Call 'kernel32::GetFileSizeEx(p r2, *l .r3) i.r4'
  ${If} $4 != 0
  ${AndIf} $3 == $1
    StrCpy $5 0
    StrCpy $6 0
    ${If} $1 != 0
      System::Call 'kernel32::CreateFileMappingW(p r2, p 0, i 2, i 0, i 0, p 0) p.r5'
      ${If} $5 != 0
        System::Call 'kernel32::MapViewOfFile(p r5, i 4, i 0, i 0, p 0) p.r6'
      ${EndIf}
    ${EndIf}
    ${If} $6 != 0
    ${OrIf} $1 == 0
      System::Call 'bcrypt::BCryptHash(p $HashProvider, p 0, i 0, p r6, i r1, p $HashBuffer, i 32) i.r4'
      ${If} $4 == 0
        StrCpy $7 $HashBuffer
        StrCpy $8 32
        ${DoWhile} $8 > 0
          System::Call '*$7(&i1 .r9)'
          IntOp $9 $9 & 0xff
          IntFmt $9 "%02x" $9
          StrCpy $0 "$0$9"
          IntOp $7 $7 + 1
          IntOp $8 $8 - 1
        ${Loop}
      ${EndIf}
    ${EndIf}
    ${If} $6 != 0
      System::Call 'kernel32::UnmapViewOfFile(p r6)'
    ${EndIf}
    ${If} $5 != 0
      System::Call 'kernel32::CloseHandle(p r5)'
    ${EndIf}
  ${EndIf}
  System::Call 'kernel32::CloseHandle(p r2)'
FunctionEnd

Function CheckPayload
  ClearErrors
  FileOpen $0 "$PayloadDir\payload.sha256" r
  IfErrors invalid_payload
  FileRead $0 $1
  FileClose $0
  StrCmp $1 "${KD_PAYLOAD_HASH}" 0 invalid_payload
  IfFileExists "$PayloadDir\${KD_PORTABLE_LAUNCHER}" 0 invalid_payload
  !insertmacro CheckPayloadSizes
  StrCmp $VerifyHashes 1 0 payload_checked
  !insertmacro CheckPayloadHashes
payload_checked:
  ClearErrors
  Return
invalid_payload:
  SetErrors
FunctionEnd

Function RunPortable
  SetShellVarContext current
  StrCpy $RunRoot "$LOCALAPPDATA\${KD_PRODUCT_NAME}\run"
  # Avoid concurrent validation/extraction of a version in this session.
  System::Call 'kernel32::CreateMutexW(p 0, i 0, w "Local\${KD_APP_ID}.PortablePayload") p.r0'
  ${If} $0 == 0
    Goto launch_error
  ${EndIf}
  System::Call 'kernel32::WaitForSingleObject(p r0, i 30000) i.r1'
  ${If} $1 != 0
  ${AndIf} $1 != 128
    Goto launch_error
  ${EndIf}
  System::Call 'bcrypt::BCryptOpenAlgorithmProvider(*p .r0, w "SHA256", p 0, i 0) i.r1'
  ${If} $1 != 0
    Goto launch_error
  ${EndIf}
  StrCpy $HashProvider $0
  System::Alloc 32
  Pop $HashBuffer
  StrCpy $PayloadDir "$RunRoot\${KD_VERSION}"
  Call CheckPayload
  ${If} ${Errors}
    StrCpy $PayloadDir "$RunRoot\${KD_VERSION}.extracting"
    RMDir /r "$PayloadDir"
    Call ExtractPayload
    IfErrors launch_error
    StrCpy $0 "$PayloadDir\${KD_PORTABLE_LAUNCHER}"
    System::Call 'kernel32::CopyFileW(w "$EXEPATH", w r0, i 1) i.r0'
    ${If} $0 == 0
      Goto launch_error
    ${EndIf}
    FileOpen $0 "$PayloadDir\payload.sha256" w
    IfErrors launch_error
    FileWrite $0 "${KD_PAYLOAD_HASH}"
    FileClose $0
    StrCpy $VerifyHashes 1
    Call CheckPayload
    IfErrors launch_error
    SetOutPath "$RunRoot"
    RMDir /r "$RunRoot\${KD_VERSION}"
    ClearErrors
    Rename "$PayloadDir" "$RunRoot\${KD_VERSION}"
    IfErrors launch_error
    StrCpy $PayloadDir "$RunRoot\${KD_VERSION}"
  ${EndIf}
  # Bind the running app to the package the local user launched.
  ClearErrors
  FileOpen $0 "$EXEPATH" r
  ${IfNot} ${Errors}
    FileSeek $0 0 END $1
    FileClose $0
    StrCpy $0 "$EXEPATH"
    Call HashPayloadFile
    StrCpy $LauncherDigest $0
  ${EndIf}
  System::Free $HashBuffer
  System::Call 'bcrypt::BCryptCloseAlgorithmProvider(p $HashProvider, i 0)'
  SetOutPath "$PayloadDir\desktop"
  ClearErrors
  # Quoted URLs forwarded through the Windows single-instance runner.
  ${StrStr} $0 $GuestLink '$\"'
  ${If} $0 == ""
  ${AndIf} $GuestLink != ""
    Exec '"$PayloadDir\desktop\${KD_DESKTOP_EXE}" --portable --portable-admin=$LauncherDigest "$GuestLink"'
  ${Else}
    Exec '"$PayloadDir\desktop\${KD_DESKTOP_EXE}" --portable --portable-admin=$LauncherDigest'
  ${EndIf}
  IfErrors launch_error
  SetErrorLevel 0
  Quit
launch_error:
  SetErrorLevel 1
  Quit
FunctionEnd

Function CleanPortableCache
  SetShellVarContext current
  StrCpy $RunRoot "$LOCALAPPDATA\${KD_PRODUCT_NAME}\run"
  System::Call 'kernel32::CreateMutexW(p 0, i 0, w "Local\${KD_APP_ID}.PortablePayload") p.r3'
  ${If} $3 == 0
    Return
  ${EndIf}
  System::Call 'kernel32::WaitForSingleObject(p r3, i 0) i.r2'
  ${If} $2 == 0
  ${OrIf} $2 == 128
    FindFirst $0 $1 "$RunRoot\*"
    ${DoWhile} $1 != ""
      ${If} $1 != "."
      ${AndIf} $1 != ".."
      ${AndIf} $1 != "${KD_VERSION}"
        System::Call 'kernel32::GetFileAttributesW(w "$RunRoot\$1") i.r4'
        IntOp $4 $4 & 0x410
        ${If} $4 = 16
          IfFileExists "$RunRoot\$1\payload.sha256" 0 +2
          RMDir /r "$RunRoot\$1"
        ${EndIf}
      ${EndIf}
      FindNext $0 $1
    ${Loop}
    FindClose $0
    System::Call 'kernel32::ReleaseMutex(p r3)'
  ${EndIf}
  System::Call 'kernel32::CloseHandle(p r3)'
FunctionEnd
