; Built by .github/workflows/build.yml:
;   iscc /DAppVersion=1.2.0 /DBundle=<release folder> /DOut=<dir> hon.iss
; Installs per user, so neither installing nor self-updating needs admin rights.
; Never change AppId: it is how Windows knows a new version replaces this one.

#ifndef AppVersion
  #error Pass /DAppVersion=x.y.z
#endif

[Setup]
AppId={{71F2D162-CB18-4135-B8E4-8E383E937093}
AppName=Hon
AppVersion={#AppVersion}
AppVerName=Hon {#AppVersion}
AppPublisher=Hon contributors
AppPublisherURL=https://github.com/mtgims/hon
AppSupportURL=https://github.com/mtgims/hon/issues
AppUpdatesURL=https://github.com/mtgims/hon/releases
VersionInfoVersion={#AppVersion}
DefaultDirName={localappdata}\Programs\Hon
DisableProgramGroupPage=yes
DisableDirPage=auto
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir={#Out}
OutputBaseFilename=hon-windows-x64-setup
SetupIconFile=..\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\hon.exe
UninstallDisplayName=Hon
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern

[Tasks]
Name: desktopicon; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

; Files a newer version no longer ships must not linger.
[InstallDelete]
Type: filesandordirs; Name: "{app}\data"

[Files]
Source: "{#Bundle}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

; hon:// links ("Add to Hon" buttons on extension repos' pages; lib/core/links.dart).
[Registry]
Root: HKCU; Subkey: "Software\Classes\hon"; ValueType: string; ValueName: ""; ValueData: "URL:Hon"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\hon"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\hon\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: """{app}\hon.exe"",0"
Root: HKCU; Subkey: "Software\Classes\hon\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\hon.exe"" ""%1"""

[Icons]
Name: "{autoprograms}\Hon"; Filename: "{app}\hon.exe"
Name: "{autodesktop}\Hon"; Filename: "{app}\hon.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\hon.exe"; Description: "{cm:LaunchProgram,Hon}"; Flags: nowait postinstall skipifsilent
