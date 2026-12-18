Unicode true
Target x86-unicode
!include "MUI2.nsh"
!include "StrFunc.nsh"
!include "x64.nsh"
!include "WinVer.nsh"
!ifndef KD_DEFINES
  !error "Build with just windows-installer"
!endif
!include "${KD_DEFINES}"
!define MUI_ICON "${__FILEDIR__}/../../apps/desktop/windows/runner/resources/app_icon.ico"
!define MUI_UNICON "${MUI_ICON}"
!define KD_UNINSTALL_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\${KD_APP_ID}"
!define KD_URL_KEY "Software\Classes\kubedesk"
!define KD_APP_EXE "$INSTDIR\desktop\${KD_DESKTOP_EXE}"
!define KD_URL_COMMAND '$\"${KD_APP_EXE}$\" --open $\"%1$\"'
!define KD_URL_LEGACY_COMMAND '$\"${KD_APP_EXE}$\" $\"%1$\"'
!define KD_FIREWALL '"$WINDIR\Sysnative\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$INSTDIR\firewall.ps1"'
!define KD_VIRTUAL_DISPLAY '"$WINDIR\Sysnative\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$INSTDIR\virtual-display-driver.ps1"'
!define KD_AGENT '"$INSTDIR\kubedesk-agent.exe"'
${Using:StrFunc} StrStr

Name "${KD_PRODUCT_NAME}"
OutFile "${KD_OUTPUT_FILE}"
InstallDir "$PROGRAMFILES64\${KD_PRODUCT_NAME}"
RequestExecutionLevel user
SetCompressor lzma
CRCCheck force
# Shown in file properties, and in the UAC prompt once the file is signed.
VIProductVersion "${KD_FILE_VERSION}"
VIAddVersionKey /LANG=1033 "ProductName" "${KD_PRODUCT_NAME}"
VIAddVersionKey /LANG=1033 "FileDescription" "${KD_PRODUCT_NAME} Setup"
VIAddVersionKey /LANG=1033 "CompanyName" "${KD_PRODUCT_NAME}"
VIAddVersionKey /LANG=1033 "LegalCopyright" "${KD_PRODUCT_NAME}"
VIAddVersionKey /LANG=1033 "FileVersion" "${KD_VERSION}"
VIAddVersionKey /LANG=1033 "ApplicationId" "${KD_APP_ID}"
VIAddVersionKey /LANG=1033 "InstallProtocol" "1"
VIAddVersionKey /LANG=1033 "ProductVersion" "${KD_VERSION}"
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "English"
!insertmacro MUI_LANGUAGE "SimpChinese"

!include "setup.nsh"
!include /CHARSET=UTF8 "messages.nsh"
!include "portable.nsh"
!include "temporary.nsh"
!insertmacro SetupFunctions ""
!insertmacro SetupFunctions "un."

Var ServiceArgs
Var ServiceData
!include "upgrade.nsh"
!include "uninstall-preflight.nsh"

Function .onInit
  Call ParseArguments
  SetRegView 64
  ${If} $TemporaryHost == 1
  ${OrIf} $CleanTemporaryHost == 1
    Call RunTemporaryHost
  ${EndIf}
  ${If} $Install != 1
    ${If} $CleanCache == 1
      Call CleanPortableCache
      SetErrorLevel 0
      Quit
    ${EndIf}
    ${IfNot} ${RunningX64}
      SetErrorLevel 1
      Quit
    ${EndIf}
    Call OfferInteractiveUpgrade
    ${If} $Install != 1
      SetSilent silent
      Call OfferTemporaryCleanup
      ReadRegDWORD $0 HKLM "${KD_UNINSTALL_KEY}" "InstallComplete"
      ReadRegStr $1 HKLM "${KD_UNINSTALL_KEY}" "DisplayVersion"
      ${If} $0 == 1
      ${AndIf} $1 == "${KD_VERSION}"
        System::Call 'shell32::IsUserAnAdmin() i.r0'
        ${If} $0 == 0
          Call CleanPortableCache
        ${EndIf}
      ${EndIf}
      Call RunPortable
    ${EndIf}
  ${EndIf}

  ${If} $InteractiveUpgrade != 1
    SetSilent silent
  ${EndIf}
  Call StatusToken
  SetShellVarContext current
  ${If} $MigrationDir == ""
  ${AndIf} $NoService != 1
    IfFileExists "$APPDATA\${KD_PRODUCT_NAME}\core\identity.key" 0 +2
    StrCpy $MigrationDir "$APPDATA\${KD_PRODUCT_NAME}\core"
  ${EndIf}
  System::Call 'shell32::IsUserAnAdmin() i.r0'
  ${If} $0 == 0
    ${If} $AppInstall == 1
      SetErrorLevel 1223
      Quit
    ${EndIf}
    ${GetParameters} $0
    StrCpy $ElevatedExe $EXEPATH
    StrCpy $ElevatedArgs "/install /STATUS=$StatusTag $0"
    ${If} $MigrationDir != ""
      StrCpy $ElevatedArgs '/install /STATUS=$StatusTag "/MIGRATE=$MigrationDir" $0'
    ${EndIf}
    ${If} $InteractiveUpgrade == 1
    ${AndIf} $NoService == 1
      StrCpy $ElevatedArgs "$ElevatedArgs /NOSERVICE"
    ${EndIf}
    # NSIS consumes /D= before exposing its arguments to the script.
    ${If} $INSTDIR != "$PROGRAMFILES64\${KD_PRODUCT_NAME}"
      StrCpy $ElevatedArgs "$ElevatedArgs /D=$INSTDIR"
    ${EndIf}
    Call RunElevated
    Push $3
    ${If} $3 == 0
      Call CleanPortableCache
    ${EndIf}
    Pop $3
    ${If} $InteractiveUpgrade == 1
      Call FinishInteractiveUpgrade
    ${EndIf}
    SetErrorLevel $3
    Quit
  ${EndIf}
  ${If} $AppInstall == 1
    Call WaitForInstallApproval
  ${EndIf}
  Call OpenStatus
  Call LockInstallation
  ${IfNot} ${RunningX64}
    !insertmacro Fail "" "unsupported_windows" "A 64-bit Windows installation is required."
  ${EndIf}
  ${If} $MigrationDir != ""
    ${StrStr} $0 $MigrationDir '$\"'
    StrCpy $1 $MigrationDir 1 -1
    ${If} $0 != ""
    ${OrIf} $1 == "\"
      !insertmacro Fail "" "invalid_directory" "Invalid portable data directory."
    ${EndIf}
    StrCpy $ServiceArgs '--migrate-from "$MigrationDir"'
  ${EndIf}
FunctionEnd

Function WaitForInstallApproval
  # A request started by the app needs its grant even after UAC accepted it.
  # If the app cancelled or quit before granting, exit before any changes.
  System::Call 'kernel32::OpenEventW(i 0x100000, i 0, w "Local\${KD_APP_ID}.Install.$StatusTag") p.r0'
  StrCpy $1 1
  ${If} $0 != 0
    System::Call 'kernel32::WaitForSingleObject(p r0, i 30000) i.r1'
    System::Call 'kernel32::CloseHandle(p r0)'
  ${EndIf}
  ${If} $1 != 0
    SetErrorLevel 1223
    Quit
  ${EndIf}
FunctionEnd

Section "Install"
  SetShellVarContext all
  StrCpy $ServiceData "$APPDATA\${KD_PRODUCT_NAME}"
  ReadRegStr $0 HKLM "SOFTWARE\${KD_APP_ID}\Agent" "DataDirectory"
  ${If} $0 != ""
    StrCpy $ServiceData $0
  ${EndIf}
  ReadRegStr $0 HKLM "${KD_UNINSTALL_KEY}" "InstallLocation"
  ${If} $0 != ""
    # Upgrades use the recorded program directory, including older installs
    # that were deployed with /D=.
    StrCpy $INSTDIR $0
  ${EndIf}
  Call ValidateDirectory
  Push "copying"
  Call WriteStatus
  ${DisableX64FSRedirection}
  IfFileExists "$SYSDIR\VCRUNTIME140.dll" runtime_ready
  ${EnableX64FSRedirection}
  !insertmacro Fail "" "runtime_missing" "The Microsoft Visual C++ x64 runtime (VCRUNTIME140.dll) is required."
runtime_ready:
  ${EnableX64FSRedirection}
  ClearErrors
  WriteRegStr HKLM "${KD_UNINSTALL_KEY}" "InstallLocation" "$INSTDIR"
  ${If} ${Errors}
    !insertmacro Fail "" "registry" "Unable to create the installation registration."
  ${EndIf}
  Call StageInstallPayload
  ClearErrors
  WriteRegDWORD HKLM "${KD_UNINSTALL_KEY}" "InstallComplete" 0
  ${If} ${Errors}
    !insertmacro FailUpgrade "registry" "Unable to create the installation registration."
  ${EndIf}
  Call StopServiceForUpgrade
  Call CloseInstalledDesktop
  !insertmacro InstallPayloadFiles
  !insertmacro InstallPayloadFile "uninstall.exe"
  # Keep the previous service executable available until all other files are in place.
  !insertmacro InstallPayloadFile "kubedesk-agent.exe"
  Call DiscardStagedPayload
  ClearErrors
  # Record recovery information before touching the service.
  WriteRegStr HKLM "${KD_UNINSTALL_KEY}" "DisplayName" "${KD_PRODUCT_NAME}"
  WriteRegStr HKLM "${KD_UNINSTALL_KEY}" "DisplayVersion" "${KD_VERSION}"
  WriteRegStr HKLM "${KD_UNINSTALL_KEY}" "DesktopExecutable" "${KD_APP_EXE}"
  WriteRegStr HKLM "${KD_UNINSTALL_KEY}" "UninstallString" '$\"$INSTDIR\uninstall.exe$\"'
  WriteRegStr HKLM "${KD_UNINSTALL_KEY}" "QuietUninstallString" '$\"$INSTDIR\uninstall.exe$\" /S'
  WriteRegDWORD HKLM "${KD_UNINSTALL_KEY}" "NoModify" 1
  WriteRegDWORD HKLM "${KD_UNINSTALL_KEY}" "NoRepair" 1
  ${If} ${Errors}
    !insertmacro Fail "" "registry" "Unable to create uninstall information."
  ${EndIf}

  ${If} $NoService != 1
    Push "service"
    Call WriteStatus
    ClearErrors
    nsExec::Exec '${KD_AGENT} install --data-dir "$ServiceData" $ServiceArgs'
    Pop $0
    !insertmacro CheckExit "" "service_install" "Service installation failed. Close the portable app if running outside the installer and retry."
    ClearErrors
    nsExec::Exec '${KD_FIREWALL} -Action Add -BrandFile "$INSTDIR\brand.json" -Program "$INSTDIR\kubedesk-agent.exe"'
    Pop $0
    ${If} ${Errors}
    ${OrIf} $0 != 0
      nsExec::Exec '${KD_AGENT} uninstall'
      Pop $1
      !insertmacro Fail "" "firewall" "Firewall configuration failed. Files are retained for recovery."
    ${EndIf}
    ClearErrors
    nsExec::Exec '${KD_AGENT} start'
    Pop $0
    ${If} ${Errors}
    ${OrIf} $0 != 0
      nsExec::Exec '${KD_FIREWALL} -Action Remove -BrandFile "$INSTDIR\brand.json"'
      Pop $1
      nsExec::Exec '${KD_AGENT} uninstall'
      Pop $1
      !insertmacro Fail "" "service_start" "Service startup failed. Files are retained for recovery."
    ${EndIf}
  ${Else}
    ReadRegStr $0 HKLM "SOFTWARE\${KD_APP_ID}\Agent" "Executable"
    ${If} $0 == "$INSTDIR\kubedesk-agent.exe"
      ClearErrors
      nsExec::Exec '${KD_FIREWALL} -Action Remove -BrandFile "$INSTDIR\brand.json"'
      Pop $0
      !insertmacro CheckExit "" "firewall" "Unable to remove the previous service firewall rule."
      ClearErrors
      nsExec::Exec '${KD_AGENT} uninstall'
      Pop $0
      !insertmacro CheckExit "" "service_remove" "Unable to remove the previous service."
    ${EndIf}
  ${EndIf}

  ClearErrors
  WriteRegStr HKLM "${KD_URL_KEY}" "" "URL:${KD_PRODUCT_NAME}"
  WriteRegStr HKLM "${KD_URL_KEY}" "URL Protocol" ""
  WriteRegStr HKLM "${KD_URL_KEY}\shell\open\command" "" '${KD_URL_COMMAND}'
  ${If} ${Errors}
    !insertmacro Fail "" "registry" "Unable to register the desktop URL protocol."
  ${EndIf}
  SetOutPath "$INSTDIR\desktop"
  CreateDirectory "$SMPROGRAMS\${KD_PRODUCT_NAME}"
  CreateShortcut "$SMPROGRAMS\${KD_PRODUCT_NAME}\${KD_PRODUCT_NAME}.lnk" "${KD_APP_EXE}"
  CreateShortcut "$SMPROGRAMS\${KD_PRODUCT_NAME}\Uninstall.lnk" "$INSTDIR\uninstall.exe"
  ${If} $DesktopShortcut == 1
    CreateShortcut "$DESKTOP\${KD_PRODUCT_NAME}.lnk" "${KD_APP_EXE}"
  ${EndIf}
  ${If} ${Errors}
    !insertmacro Fail "" "shortcuts" "Unable to create shortcuts."
  ${EndIf}
  ClearErrors
  ExecWait '$\"${KD_APP_EXE}$\" --register-notification-shortcut $\"$SMPROGRAMS\${KD_PRODUCT_NAME}\${KD_PRODUCT_NAME}.lnk$\"' $0
  ${If} ${Errors}
  ${OrIf} $0 != 0
    !insertmacro Fail "" "shortcuts" "Unable to register the Start menu notification shortcut."
  ${EndIf}
  # Names the version whose app accepts opened installers. Older setups leave it stale.
  WriteRegStr HKLM "${KD_UNINSTALL_KEY}" "InstallerOffer" "${KD_VERSION}"
  ${IfNot} ${Errors}
    WriteRegDWORD HKLM "${KD_UNINSTALL_KEY}" "InstallComplete" 1
  ${EndIf}
  ${If} ${Errors}
    !insertmacro Fail "" "registry" "Unable to complete the installation registration."
  ${EndIf}
  !ifdef KD_VIRTUAL_DISPLAY_DRIVER
    ReadRegDWORD $0 HKLM "${KD_UNINSTALL_KEY}" "VirtualDisplayPackage"
    ${If} $0 == 1
      nsExec::ExecToLog '${KD_VIRTUAL_DISPLAY} -Action Install -IfInstalled -LogPath "$INSTDIR\virtual-display-install.log"'
      Pop $0
      ${If} $0 != 0
        DetailPrint "Virtual display installation failed ($0). See virtual-display-install.log."
      ${EndIf}
    ${EndIf}
    ClearErrors
    WriteRegDWORD HKLM "${KD_UNINSTALL_KEY}" "VirtualDisplayPackage" 1
  !endif
  Push "done"
  Call WriteStatus
  FileClose $StatusFile
  SetErrorLevel 0
SectionEnd

Function ValidateDirectory
  ${GetRoot} "$INSTDIR" $R0
  StrCmp "$INSTDIR" "$R0" directory_invalid
  StrCmp "$INSTDIR" "$R0\" directory_invalid
  System::Call 'kernel32::GetDriveTypeW(w "$R0\") i.r0'
  StrCmp $0 3 0 directory_invalid
  # Check the chosen path and its ancestors for junctions before extraction.
  StrCpy $R1 "$INSTDIR"
  ${DoWhile} $R1 != ""
    ${If} $R1 == "$R0"
      ${ExitDo}
    ${EndIf}
    System::Call 'kernel32::GetFileAttributesW(w "$R1") i.r0'
    ${If} $0 != -1
      IntOp $0 $0 & 0x400
      StrCmp $0 0 +2
      Goto directory_invalid
    ${EndIf}
    ${GetParent} "$R1" $R1
  ${Loop}
  ReadRegStr $R0 HKLM "${KD_UNINSTALL_KEY}" "InstallLocation"
  StrCmp "$R0" "$INSTDIR" directory_valid
  ReadRegStr $R0 HKLM "SOFTWARE\${KD_APP_ID}\Agent" "Executable"
  StrCmp "$R0" "$INSTDIR\kubedesk-agent.exe" directory_valid
  ClearErrors
  FindFirst $R0 $R1 "$INSTDIR\*"
  IfErrors directory_valid
  ${DoWhile} $R1 != ""
    ${If} $R1 != "."
    ${AndIf} $R1 != ".."
      FindClose $R0
      Goto directory_invalid
    ${EndIf}
    FindNext $R0 $R1
  ${Loop}
  FindClose $R0
directory_valid:
  Return
directory_invalid:
  !insertmacro Fail "" "invalid_directory" "Choose an empty dedicated directory on a local drive or the registered installation directory."
FunctionEnd

Function un.onInit
  SetRegView 64
  Call un.ParseArguments
  Call un.StatusToken
  ReadRegStr $0 HKLM "${KD_UNINSTALL_KEY}" "InstallLocation"
  ${If} $0 == ""
  ${OrIf} $0 != "$INSTDIR"
    SetErrorLevel 1
    Abort
  ${EndIf}
  System::Call 'shell32::IsUserAnAdmin() i.r0'
  ${If} $0 == 0
    StrCpy $ElevatedExe "$INSTDIR\uninstall.exe"
    StrCpy $ElevatedArgs "/STATUS=$StatusTag"
    IfSilent 0 +2
    StrCpy $ElevatedArgs "$ElevatedArgs /S"
    ${If} $Purge == 1
      StrCpy $ElevatedArgs "$ElevatedArgs /PURGE"
    ${EndIf}
    Call un.RunElevated
    SetErrorLevel $3
    Quit
  ${EndIf}
FunctionEnd

Section "Uninstall"
  Call un.OpenStatus
  Call un.LockInstallation
  ${If} $WaitApp == 1
    System::Call 'kernel32::OpenMutexW(i 0x100000, i 0, w "Local\${KD_APP_ID}.Exit.$StatusTag") p.r0'
    ${If} $0 == 0
      !insertmacro Fail "un." "app_exit" "Unable to wait for the app to exit."
    ${EndIf}
    Push "ready"
    Call un.WriteStatus
    System::Call 'kernel32::WaitForSingleObject(p r0, i 60000) i.r1'
    System::Call 'kernel32::CloseHandle(p r0)'
    ${If} $1 != 0
    ${AndIf} $1 != 128
      !insertmacro Fail "un." "app_exit" "The app did not exit in time."
    ${EndIf}
  ${EndIf}
  Call un.PreflightRemoval
  SetShellVarContext all
  SetOutPath "$WINDIR"
  IfFileExists "$INSTDIR\kubedesk-agent.exe" 0 cleanup
  ClearErrors
  nsExec::Exec '${KD_AGENT} stop'
  Pop $0
  !insertmacro CheckExit "un." "service_stop" "Unable to stop the service."
  ClearErrors
  nsExec::Exec '${KD_FIREWALL} -Action Remove -BrandFile "$INSTDIR\brand.json"'
  Pop $0
  !insertmacro CheckExit "un." "firewall" "Unable to remove the firewall rule."
  ClearErrors
  ${If} $Purge == 1
    nsExec::Exec '${KD_AGENT} uninstall --purge'
    Pop $0
  ${Else}
    nsExec::Exec '${KD_AGENT} uninstall'
    Pop $0
  ${EndIf}
  !insertmacro CheckExit "un." "service_remove" "Service removal or policy restoration failed. Files are retained for retry."
cleanup:
  ReadRegDWORD $0 HKLM "${KD_UNINSTALL_KEY}" "VirtualDisplayPackage"
  ${If} $0 == 1
    ClearErrors
    nsExec::ExecToLog '${KD_VIRTUAL_DISPLAY} -Action Uninstall -LogPath "$INSTDIR\virtual-display-install.log"'
    Pop $0
    !insertmacro CheckExit "un." "virtual_display_remove" "Unable to remove the virtual display driver. See virtual-display-install.log."
    DeleteRegValue HKLM "${KD_UNINSTALL_KEY}" "VirtualDisplayPackage"
  ${EndIf}
  ${If} ${FileExists} "${KD_APP_EXE}"
    ClearErrors
    ExecWait '$\"${KD_APP_EXE}$\" --unregister-toast-activator' $0
    ${If} ${Errors}
    ${OrIf} $0 != 0
      !insertmacro Fail "un." "shortcuts" "Unable to unregister desktop notification activation."
    ${EndIf}
  ${EndIf}
  RMDir /r "$INSTDIR\desktop"
  ${If} ${FileExists} "$INSTDIR\desktop\*.*"
    !insertmacro Fail "un." "files_in_use" "Close the installed app and retry removal."
  ${EndIf}
  Delete "$DESKTOP\${KD_PRODUCT_NAME}.lnk"
  Delete "$SMPROGRAMS\${KD_PRODUCT_NAME}\${KD_PRODUCT_NAME}.lnk"
  Delete "$SMPROGRAMS\${KD_PRODUCT_NAME}\Uninstall.lnk"
  RMDir "$SMPROGRAMS\${KD_PRODUCT_NAME}"
  ReadRegStr $0 HKCU "${KD_URL_KEY}\shell\open\command" ""
  ${If} $0 == '${KD_URL_COMMAND}'
  ${OrIf} $0 == '${KD_URL_LEGACY_COMMAND}'
    DeleteRegKey HKCU "${KD_URL_KEY}"
  ${EndIf}
  ReadRegStr $0 HKLM "${KD_URL_KEY}\shell\open\command" ""
  ${If} $0 == '${KD_URL_COMMAND}'
  ${OrIf} $0 == '${KD_URL_LEGACY_COMMAND}'
    DeleteRegKey HKLM "${KD_URL_KEY}"
  ${EndIf}

  ClearErrors
  Delete "$INSTDIR\kubedesk-agent.exe"
  Delete "$INSTDIR\kubedesk.exe"
  Delete "$INSTDIR\brand.json"
  Delete "$INSTDIR\firewall.ps1"
  Delete "$INSTDIR\verify-uninstall.ps1"
  Delete "$INSTDIR\verify-user-channels.ps1"
  Delete "$INSTDIR\agent.example.toml"
  Delete "$INSTDIR\virtual-display-driver.ps1"
  Delete "$INSTDIR\virtual-display-install.log"
  Delete "$INSTDIR\virtual-display\KubeDeskVirtualDisplay.inf"
  Delete "$INSTDIR\virtual-display\KubeDeskVirtualDisplay.cat"
  Delete "$INSTDIR\virtual-display\KubeDeskVirtualDisplay.dll"
  RMDir "$INSTDIR\virtual-display"
  ${If} ${Errors}
    !insertmacro Fail "un." "files_in_use" "Some program files could not be removed. Close the app and retry."
  ${EndIf}
  Delete "$INSTDIR\uninstall.exe"
  RMDir "$INSTDIR"
  ${If} ${FileExists} "$INSTDIR\*.*"
    !insertmacro Fail "un." "files_in_use" "Some program files could not be removed. Close the app and retry."
  ${EndIf}
  ClearErrors
  DeleteRegKey HKLM "${KD_UNINSTALL_KEY}"
  ${If} ${Errors}
    !insertmacro Fail "un." "registry" "Unable to remove the installation registration."
  ${EndIf}
  Push "done"
  Call un.WriteStatus
  FileClose $StatusFile
  SetErrorLevel 0
SectionEnd
