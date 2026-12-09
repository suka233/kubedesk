Var InteractiveUpgrade
Var RestoreService
Var RecoveryDetail

!define KD_UPGRADE_AGENT '"$PLUGINSDIR\kubedesk-agent.exe"'

!macro FailUpgrade REASON MESSAGE
  Call RestoreUpgradeService
  Call DiscardStagedPayload
  !insertmacro Fail "" "${REASON}" "${MESSAGE}$RecoveryDetail"
!macroend

!macro InstallPayloadFile PATH
  StrCpy $R0 "${PATH}"
  Call ReplacePayloadFile
!macroend

Function OfferInteractiveUpgrade
  IfSilent offer_done
  ${GetParameters} $0
  StrCmp $0 "" 0 offer_done
  System::Call 'shell32::IsUserAnAdmin() i.r0'
  StrCmp $0 0 0 offer_done
  ReadRegStr $1 HKLM "${KD_UNINSTALL_KEY}" "InstallLocation"
  StrCmp $1 "" offer_done
  IfFileExists "$1\uninstall.exe" 0 offer_done
  # NSIS strips /D= from $CMDLINE. Use the original count from ParseArguments.
  StrCmp $ArgumentCount 1 0 offer_dialog
  ReadRegDWORD $0 HKLM "${KD_UNINSTALL_KEY}" "InstallComplete"
  StrCmp $0 1 0 offer_dialog
  # An older setup may have reinstalled over a newer one and kept the marker.
  ReadRegStr $0 HKLM "${KD_UNINSTALL_KEY}" "InstallerOffer"
  StrCmp $0 "" offer_dialog
  ReadRegStr $2 HKLM "${KD_UNINSTALL_KEY}" "DisplayVersion"
  StrCmp $0 $2 0 offer_dialog
  ReadRegStr $0 HKLM "${KD_UNINSTALL_KEY}" "DesktopExecutable"
  IfFileExists "$0" 0 offer_dialog
  ClearErrors
  Exec '"$0" --installer-offer "$EXEPATH"'
  IfErrors offer_dialog
  SetErrorLevel 0
  Quit
offer_dialog:
  ClearErrors
  # The desktop single-instance mutex is shared with the portable app.
  MessageBox MB_YESNO|MB_ICONQUESTION|MB_DEFBUTTON2 "$(OfferUpgrade)" /SD IDNO IDNO offer_done
  StrCpy $INSTDIR $1
  StrCpy $Install 1
  StrCpy $InteractiveUpgrade 1
  ReadRegStr $0 HKLM "SOFTWARE\${KD_APP_ID}\Agent" "Executable"
  ${If} $0 != "$INSTDIR\kubedesk-agent.exe"
    StrCpy $NoService 1
  ${EndIf}
offer_done:
FunctionEnd

Function FinishInteractiveUpgrade
  ${If} $3 == 0
    SetOutPath "$INSTDIR\desktop"
    ClearErrors
    Exec '"${KD_APP_EXE}" --wait-for-instance'
    ${If} ${Errors}
      MessageBox MB_OK|MB_ICONEXCLAMATION "$(OpenAfterUpgrade)" /SD IDOK
    ${EndIf}
  ${ElseIf} $ElevationError == 0
    StrCpy $0 "$(UpgradeFailed)"
    IfFileExists "$WINDIR\Temp\${KD_APP_ID}-$StatusTag.status" 0 +2
    StrCpy $0 "$0$\r$\n$(UpgradeStatusFile)"
    MessageBox MB_OK|MB_ICONSTOP "$0" /SD IDOK
  ${EndIf}
FunctionEnd

Function StageInstallPayload
  ClearErrors
  CreateDirectory "$INSTDIR\desktop"
  ${If} ${Errors}
    !insertmacro Fail "" "copy_failed" "Unable to create the desktop program directory."
  ${EndIf}
  System::Call 'kernel32::GetFileAttributesW(w "$INSTDIR\desktop") i.r0 ?e'
  Pop $1
  ${If} $0 == -1
    !insertmacro Fail "" "copy_failed" "Unable to inspect the desktop program directory (Windows error $1)."
  ${EndIf}
  IntOp $0 $0 & 0x400 # FILE_ATTRIBUTE_REPARSE_POINT
  ${If} $0 != 0
    !insertmacro Fail "" "invalid_directory" "The desktop program directory is a reparse point."
  ${EndIf}
  SetOutPath "$INSTDIR"
  ClearErrors
  InitPluginsDir
  # Keep the running helper separate from the files we move and delete.
  File /oname=$PLUGINSDIR\kubedesk-agent.exe "${KD_STAGE_DIR}\kubedesk-agent.exe"
  IfErrors 0 +2
  Abort
  nsExec::Exec '${KD_UPGRADE_AGENT} cleanup-staging "$INSTDIR\desktop"'
  Pop $0
  ${If} $0 != 0
    !insertmacro Fail "" "copy_failed" "Unable to remove previous staging directories (exit $0)."
  ${EndIf}
  # Stage on the destination volume. An extraction error leaves the service running.
  StrCpy $2 "$INSTDIR\desktop\.setup-$StatusTag"
  System::Call 'kernel32::CreateDirectoryW(w r2, p 0) i.r0 ?e'
  Pop $1
  ${If} $0 == 0
    !insertmacro Fail "" "copy_failed" "Unable to create the staging directory (Windows error $1)."
  ${EndIf}
  StrCpy $PayloadDir $2
  Call ExtractPayload
  WriteUninstaller "$PayloadDir\uninstall.exe"
  ${If} ${Errors}
    Abort
  ${EndIf}
  SetOutPath "$INSTDIR"
FunctionEnd

Function .onInstFailed
  # NSIS can abort directly on extraction errors before returning to the caller.
  !insertmacro FailUpgrade "copy_failed" "Unable to extract the installation files."
FunctionEnd

Function DiscardStagedPayload
  ${If} $PayloadDir != ""
    SetOutPath "$INSTDIR"
    Push $0
    nsExec::Exec '${KD_UPGRADE_AGENT} cleanup-staging "$INSTDIR\desktop"'
    Pop $0
    ${If} $0 == 0
      StrCpy $PayloadDir ""
    ${Else}
      Push "cleanup:staging_failed"
      Call WriteStatus
    ${EndIf}
    Pop $0
  ${EndIf}
FunctionEnd

Function StopServiceForUpgrade
  IfFileExists "$INSTDIR\kubedesk-agent.exe" 0 service_ready
  System::Call 'advapi32::OpenSCManagerW(p 0, p 0, i 1) p.r0 ?e'
  Pop $1
  ${If} $0 == 0
    !insertmacro FailUpgrade "service_stop" "Unable to open the service manager (Windows error $1)."
  ${EndIf}
  System::Call 'advapi32::OpenServiceW(p r0, w "${KD_APP_ID}.agent", i 4) p.r1 ?e'
  Pop $2
  System::Call 'advapi32::CloseServiceHandle(p r0)'
  ${If} $1 == 0
    ${If} $2 != 1060 # ERROR_SERVICE_DOES_NOT_EXIST
      !insertmacro FailUpgrade "service_stop" "Unable to open the installed service (Windows error $2)."
    ${EndIf}
    Return
  ${EndIf}
  System::Alloc 28 # SERVICE_STATUS
  Pop $0
  System::Call 'advapi32::QueryServiceStatus(p r1, p r0) i.r2'
  System::Call '*$0(i, i.r4)'
  System::Free $0
  System::Call 'advapi32::CloseServiceHandle(p r1)'
  ${If} $2 == 0
    !insertmacro FailUpgrade "service_stop" "Unable to read the installed service status."
  ${EndIf}
  ${If} $4 != 1 # SERVICE_STOPPED
  ${AndIf} $4 != 3 # SERVICE_STOP_PENDING
    StrCpy $RestoreService 1
  ${EndIf}
  ClearErrors
  nsExec::Exec '${KD_AGENT} stop'
  Pop $0
  ${If} ${Errors}
  ${OrIf} $0 != 0
    !insertmacro FailUpgrade "service_stop" "Unable to stop the installed service."
  ${EndIf}
service_ready:
FunctionEnd

Function CloseInstalledDesktop
  ReadRegStr $0 HKLM "${KD_UNINSTALL_KEY}" "DesktopExecutable"
  ${GetParent} "$0" $1
  ${If} $1 == "$INSTDIR\desktop"
  ${AndIf} $0 != "${KD_APP_EXE}"
    StrCpy $1 ' "$0"'
  ${Else}
    StrCpy $1 ""
    IfFileExists "${KD_APP_EXE}" 0 desktop_closed
  ${EndIf}
  # The installer helper supports this command even when the installed agent predates it.
  ClearErrors
  nsExec::Exec '${KD_UPGRADE_AGENT} close-desktop "${KD_APP_EXE}"$1'
  Pop $0
  ${If} ${Errors}
  ${OrIf} $0 != 0
    !insertmacro FailUpgrade "app_exit" "Unable to close the installed desktop app."
  ${EndIf}
desktop_closed:
FunctionEnd

Function ReplacePayloadFile
  ${GetParent} "$INSTDIR\$R0" $0
  ClearErrors
  CreateDirectory "$0"
  ${If} ${Errors}
    !insertmacro FailUpgrade "copy_failed" "Unable to create the program directory for $R0."
  ${EndIf}
  System::Call 'kernel32::MoveFileExW(w "$PayloadDir\$R0", w "$INSTDIR\$R0", i 1) i.r0 ?e'
  Pop $R1
  ${If} $0 == 0
    StrCpy $R2 "copy_failed"
    ${If} $R1 == 32 # ERROR_SHARING_VIOLATION
    ${OrIf} $R1 == 33 # ERROR_LOCK_VIOLATION
    ${OrIf} $R1 == 1224 # ERROR_USER_MAPPED_FILE
      StrCpy $R2 "files_in_use"
    ${EndIf}
    !insertmacro FailUpgrade "$R2" "Unable to replace $R0 (Windows error $R1)."
  ${EndIf}
FunctionEnd

Function RestoreUpgradeService
  ${If} $RestoreService == 1
    ClearErrors
    nsExec::Exec '${KD_AGENT} start'
    Pop $0
    ${If} ${Errors}
    ${OrIf} $0 != 0
      Push "recovery:service_restart_failed"
      StrCpy $RecoveryDetail " The previous service could not be restarted (exit $0)."
    ${Else}
      Push "recovery:service_restarted"
    ${EndIf}
    Call WriteStatus
  ${EndIf}
FunctionEnd
