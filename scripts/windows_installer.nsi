; 掌上锡院 Windows 安装包（NSIS 3）
; 用法：makensis /DAPP_VERSION=1.0.2 scripts\windows_installer.nsi
Unicode true
!include "MUI2.nsh"
!tempfile PAYLOAD_INCLUDE
!system 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File "windows_payload.ps1" -OutputFile "${PAYLOAD_INCLUDE}"' = 0
!include "${PAYLOAD_INCLUDE}"
!delfile "${PAYLOAD_INCLUDE}"

!ifndef APP_VERSION
  !define APP_VERSION "1.0.2"
!endif

!define APP_NAME "掌上锡院"
!define APP_EXE "xiyuan_pocket.exe"
!define APP_PUBLISHER "掌上锡院（非官方）"
!define APP_ID "XiyuanPocket"

Name "${APP_NAME}"
!ifndef SETUP_FILE
  !define SETUP_FILE "..\dist\${APP_NAME}_${APP_VERSION}_x64_setup.exe"
!endif
OutFile "${SETUP_FILE}"
InstallDir "$PROGRAMFILES64\${APP_NAME}"
InstallDirRegKey HKLM "Software\${APP_ID}" "InstallDir"
RequestExecutionLevel admin
SetCompressor /SOLID lzma

!define MUI_ABORTWARNING
!define MUI_FINISHPAGE_RUN "$INSTDIR\${APP_EXE}"
!define MUI_FINISHPAGE_RUN_TEXT "立即运行${APP_NAME}"

!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH

!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES

!insertmacro MUI_LANGUAGE "SimpChinese"

Section "安装" SecMain
  SetRegView 64
  !insertmacro InstallPayload
  SetOutPath "$INSTDIR\licenses"
  File /nonfatal /oname=LICENSE "..\LICENSE"
  File /nonfatal /oname=OCS-Desktop-LICENSE.txt "..\third_party\ocs-desktop\LICENSE"
  File /nonfatal /oname=OCS-Desktop-UPSTREAM.json "..\third_party\ocs-desktop\UPSTREAM.json"
  File /nonfatal /oname=OCS-Desktop-README.md "..\third_party\ocs-desktop\README.md"


  WriteRegStr HKLM "Software\${APP_ID}" "InstallDir" "$INSTDIR"
  WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\${APP_ID}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\${APP_ID}" "DisplayName" "${APP_NAME}"
  WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\${APP_ID}" "DisplayVersion" "${APP_VERSION}"
  WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\${APP_ID}" "Publisher" "${APP_PUBLISHER}"
  WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\${APP_ID}" "DisplayIcon" "$INSTDIR\${APP_EXE}"
  WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\${APP_ID}" "UninstallString" "$INSTDIR\uninstall.exe"
  WriteRegDWORD HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\${APP_ID}" "NoModify" 1
  WriteRegDWORD HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\${APP_ID}" "NoRepair" 1

  CreateDirectory "$SMPROGRAMS\${APP_NAME}"
  CreateShortCut "$SMPROGRAMS\${APP_NAME}\${APP_NAME}.lnk" "$INSTDIR\${APP_EXE}" "" "$INSTDIR\${APP_EXE}" 0
  CreateShortCut "$SMPROGRAMS\${APP_NAME}\卸载 ${APP_NAME}.lnk" "$INSTDIR\uninstall.exe"
  CreateShortCut "$DESKTOP\${APP_NAME}.lnk" "$INSTDIR\${APP_EXE}" "" "$INSTDIR\${APP_EXE}" 0

  WriteUninstaller "$INSTDIR\uninstall.exe"
SectionEnd

Section "Uninstall"
  SetRegView 64
  SetOutPath "$TEMP"
  Delete "$DESKTOP\${APP_NAME}.lnk"
  Delete "$SMPROGRAMS\${APP_NAME}\${APP_NAME}.lnk"
  Delete "$SMPROGRAMS\${APP_NAME}\卸载 ${APP_NAME}.lnk"
  RMDir "$SMPROGRAMS\${APP_NAME}"
  DeleteRegKey HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\${APP_ID}"
  DeleteRegKey HKLM "Software\${APP_ID}"
  !insertmacro UninstallPayload
  Delete "$INSTDIR\licenses\LICENSE"
  Delete "$INSTDIR\licenses\OCS-Desktop-LICENSE.txt"
  Delete "$INSTDIR\licenses\OCS-Desktop-UPSTREAM.json"
  Delete "$INSTDIR\licenses\OCS-Desktop-README.md"
  RMDir "$INSTDIR\licenses"
  Delete "$INSTDIR\uninstall.exe"
  RMDir "$INSTDIR"
SectionEnd
