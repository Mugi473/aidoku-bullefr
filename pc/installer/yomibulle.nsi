Unicode true
!ifndef VERSION
  !error "makensis -DVERSION=x.y.z"
!endif
!include MUI2.nsh
!include LogicLib.nsh
!include WordFunc.nsh
!include FileFunc.nsh
!include Sections.nsh

!define UNKEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\BulleFR"
Name "Yomibulle"
OutFile "${OUT}"
RequestExecutionLevel user
ManifestDPIAware true
SetCompressor /SOLID lzma
BrandingText "Yomibulle ${VERSION}"
InstallDir "$LOCALAPPDATA\Programs\BulleFR"
InstallDirRegKey HKCU "Software\BulleFR" "Dossier"
VIProductVersion "${VERSION}.0"
VIAddVersionKey /LANG=1036 "ProductName" "Yomibulle"
VIAddVersionKey /LANG=1036 "FileDescription" "Installation de Yomibulle"
VIAddVersionKey /LANG=1036 "FileVersion" "${VERSION}"
VIAddVersionKey /LANG=1036 "ProductVersion" "${VERSION}"
VIAddVersionKey /LANG=1036 "LegalCopyright" "Usage personnel"

Var Ancienne ; version déjà installée, vide sinon
Var Garde
Var Titre
Var Texte

!define MUI_ICON "..\app.ico"
!define MUI_UNICON "..\app.ico"
!define MUI_WELCOMEFINISHPAGE_BITMAP "cote.bmp"
!define MUI_UNWELCOMEFINISHPAGE_BITMAP "cote.bmp"
!define MUI_ABORTWARNING
!define MUI_WELCOMEPAGE_TITLE "$Titre"
!define MUI_WELCOMEPAGE_TEXT "$Texte"
!insertmacro MUI_PAGE_WELCOME
!define MUI_PAGE_CUSTOMFUNCTION_PRE SautSiMaj
!insertmacro MUI_PAGE_COMPONENTS
!define MUI_PAGE_CUSTOMFUNCTION_PRE SautSiMaj
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!define MUI_FINISHPAGE_RUN "$INSTDIR\Yomibulle.exe"
!define MUI_FINISHPAGE_RUN_TEXT "Ouvrir Yomibulle"
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "French"

; Attend que le programme soit fermé avant de le remplacer
!macro ATTENDRE_FERMETURE NOM ETIQ
  ${If} ${FileExists} "$INSTDIR\${NOM}.exe"
    ${ETIQ}:
    ClearErrors
    FileOpen $0 "$INSTDIR\${NOM}.exe" a
    ${If} ${Errors}
      IfSilent 0 +3
        SetErrorLevel 3
        Quit
      MessageBox MB_RETRYCANCEL|MB_ICONEXCLAMATION "${NOM} est encore ouvert.$\r$\n$\r$\nFerme toutes ses fenêtres, attends une quinzaine de secondes, puis clique sur Réessayer." IDRETRY ${ETIQ}
      Quit
    ${EndIf}
    FileClose $0
  ${EndIf}
!macroend

Section "Yomibulle" SecApp
  SectionIn RO
  SetOverwrite on
  !insertmacro ATTENDRE_FERMETURE "Yomibulle" essai
  !insertmacro ATTENDRE_FERMETURE "BulleFR" essaiavant
  SetOutPath "$INSTDIR"
  ClearErrors
  File "/oname=Yomibulle.nouveau" "..\Yomibulle.exe"
  ${If} ${Errors}
    Delete "$INSTDIR\Yomibulle.nouveau"
    MessageBox MB_OK|MB_ICONSTOP "Impossible d'écrire dans ce dossier. La version précédente n'a pas été modifiée." /SD IDOK
    SetErrorLevel 2
    Abort
  ${EndIf}
  Delete "$INSTDIR\Yomibulle.exe"
  Rename "$INSTDIR\Yomibulle.nouveau" "$INSTDIR\Yomibulle.exe"
  ; BulleFR devient Yomibulle : ses raccourcis partent, ses données restent à leur place
  Delete "$INSTDIR\BulleFR.exe"
  Delete "$SMPROGRAMS\BulleFR.lnk"
  Delete "$DESKTOP\BulleFR.lnk"
  WriteUninstaller "$INSTDIR\Desinstaller.exe"
  CreateShortcut "$SMPROGRAMS\Yomibulle.lnk" "$INSTDIR\Yomibulle.exe"
  WriteRegStr HKCU "Software\BulleFR" "Dossier" "$INSTDIR"
  WriteRegStr HKCU "${UNKEY}" "DisplayName" "Yomibulle"
  WriteRegStr HKCU "${UNKEY}" "DisplayVersion" "${VERSION}"
  WriteRegStr HKCU "${UNKEY}" "Publisher" "Yomibulle"
  WriteRegStr HKCU "${UNKEY}" "DisplayIcon" "$INSTDIR\Yomibulle.exe"
  WriteRegStr HKCU "${UNKEY}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKCU "${UNKEY}" "UninstallString" '"$INSTDIR\Desinstaller.exe"'
  WriteRegStr HKCU "${UNKEY}" "QuietUninstallString" '"$INSTDIR\Desinstaller.exe" /S'
  WriteRegDWORD HKCU "${UNKEY}" "NoModify" 1
  WriteRegDWORD HKCU "${UNKEY}" "NoRepair" 1
  ${GetSize} "$INSTDIR" "/S=0K /G=0" $0 $1 $2
  WriteRegDWORD HKCU "${UNKEY}" "EstimatedSize" $0
SectionEnd

Section "Raccourci sur le bureau" SecBureau
  CreateShortcut "$DESKTOP\Yomibulle.lnk" "$INSTDIR\Yomibulle.exe"
SectionEnd

!insertmacro MUI_FUNCTION_DESCRIPTION_BEGIN
  !insertmacro MUI_DESCRIPTION_TEXT ${SecApp} "Le programme et son raccourci dans le menu Démarrer."
  !insertmacro MUI_DESCRIPTION_TEXT ${SecBureau} "Ajoute une icône Yomibulle sur le bureau."
!insertmacro MUI_FUNCTION_DESCRIPTION_END

Function .onInit
  StrCpy $Titre "Installer Yomibulle ${VERSION}"
  StrCpy $Texte "Cet assistant installe Yomibulle, qui traduit tes mangas et comics en français.$\r$\n$\r$\nAucun droit administrateur n'est nécessaire.$\r$\n$\r$\nClique sur Suivant pour continuer."
  ReadRegStr $Ancienne HKCU "${UNKEY}" "DisplayVersion"
  ${If} ${FileExists} "$INSTDIR\BulleFR.exe"
    StrCpy $Titre "BulleFR devient Yomibulle"
    StrCpy $Texte "Yomibulle ${VERSION} remplace BulleFR $Ancienne sur ce PC.$\r$\n$\r$\nTes clés, tes chapitres sauvegardés, tes lexiques, tes sites, tes polices et tes appareils reliés sont repris.$\r$\n$\r$\nFerme BulleFR s'il est ouvert, puis clique sur Suivant."
    ; les numéros de BulleFR (2.10…) ne se comparent pas à ceux de Yomibulle
    StrCpy $Ancienne "BulleFR"
    ${IfNot} ${FileExists} "$DESKTOP\BulleFR.lnk"
      !insertmacro UnselectSection ${SecBureau}
    ${EndIf}
    Return
  ${EndIf}
  ${IfNot} ${FileExists} "$INSTDIR\Yomibulle.exe"
    StrCpy $Ancienne ""
  ${EndIf}
  ${If} $Ancienne != ""
    StrCpy $Titre "Mettre à jour Yomibulle"
    StrCpy $Texte "Version installée : $Ancienne$\r$\nNouvelle version : ${VERSION}$\r$\n$\r$\nTes clés, tes chapitres sauvegardés, tes lexiques, tes sites et tes polices sont conservés.$\r$\n$\r$\nFerme Yomibulle s'il est ouvert, puis clique sur Suivant."
    ${VersionCompare} "$Ancienne" "${VERSION}" $0
    ${If} $0 == 0
      StrCpy $Titre "Réinstaller Yomibulle"
      StrCpy $Texte "La version ${VERSION} est déjà installée. Tu peux la réinstaller si elle a un problème.$\r$\n$\r$\nTes clés, tes chapitres sauvegardés, tes lexiques, tes sites et tes polices sont conservés.$\r$\n$\r$\nFerme Yomibulle s'il est ouvert, puis clique sur Suivant."
    ${EndIf}
    ${If} $0 == 1
      MessageBox MB_YESNO|MB_ICONQUESTION|MB_DEFBUTTON2 "Yomibulle $Ancienne est installé, et cet installateur contient la version ${VERSION}, plus ancienne.$\r$\n$\r$\nRevenir à la version ${VERSION} ?" /SD IDNO IDYES +2
      Quit
    ${EndIf}
    ; mise à jour : on respecte le choix fait pour le bureau
    ${IfNot} ${FileExists} "$DESKTOP\Yomibulle.lnk"
      !insertmacro UnselectSection ${SecBureau}
    ${EndIf}
  ${EndIf}
FunctionEnd

Function SautSiMaj
  ${If} $Ancienne != ""
    Abort
  ${EndIf}
FunctionEnd

Function un.onInit
  !insertmacro ATTENDRE_FERMETURE "Yomibulle" essai
FunctionEnd

Section "Uninstall"
  StrCpy $Garde 1
  MessageBox MB_YESNO|MB_ICONQUESTION "Garder tes données (clés, chapitres sauvegardés, lexiques, sites, polices) pour une prochaine installation ?$\r$\n$\r$\nTes exports dans Documents\BulleFR sont gardés dans tous les cas." /SD IDYES IDYES +2
  StrCpy $Garde 0
  Delete "$INSTDIR\Yomibulle.exe"
  Delete "$INSTDIR\Yomibulle.nouveau"
  Delete "$INSTDIR\Desinstaller.exe"
  RMDir "$INSTDIR"
  Delete "$SMPROGRAMS\Yomibulle.lnk"
  Delete "$DESKTOP\Yomibulle.lnk"
  DeleteRegKey HKCU "${UNKEY}"
  DeleteRegKey HKCU "Software\BulleFR"
  ${If} $Garde == 0
    RMDir /r "$LOCALAPPDATA\BulleFR"
  ${EndIf}
SectionEnd
