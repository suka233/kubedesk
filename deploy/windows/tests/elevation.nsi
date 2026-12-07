Unicode true
Target x86-unicode
Name "Setup elevation test"
OutFile "${TEST_OUTPUT}"
RequestExecutionLevel user
SilentInstall silent

!define KD_PRODUCT_NAME "Setup elevation test"
!define KD_APP_ID "com.example.setup-test"
!define TEST_TAG "{00000000-0000-4000-8000-000000000001}"
LoadLanguageFile "${NSISDIR}/Contrib/Language files/English.nlf"
LoadLanguageFile "${NSISDIR}/Contrib/Language files/SimpChinese.nlf"
!include "../setup.nsh"
!include /CHARSET=UTF8 "../messages.nsh"
Var TestMigrationDir

# This test uses only the argument parser and the elevation helper.
!pragma warning disable 6010
!insertmacro SetupFunctions ""

Function .onInit
  StrCpy $TestMigrationDir "$EXEDIR\Example's Data, Inc\Profile"
  ${GetParameters} $0
  ${If} $0 == "/TEST-RUN"
    StrCpy $ElevatedExe $EXEPATH
    StrCpy $ElevatedArgs '/install /STATUS=${TEST_TAG} "/MIGRATE=$TestMigrationDir" /NOSERVICE'
    Call RunElevated
    ${If} $3 == 42
      StrCpy $3 0
    ${EndIf}
    SetErrorLevel $3
    Quit
  ${EndIf}

  # A child with missing or damaged arguments must exit without relaunching.
  Call ParseArguments
  SetErrorLevel 2
  ${If} $Install == 1
  ${AndIf} $StatusTag == "${TEST_TAG}"
  ${AndIf} $MigrationDir == $TestMigrationDir
  ${AndIf} $NoService == 1
    SetErrorLevel 42
  ${EndIf}
  Quit
FunctionEnd

Section
SectionEnd
