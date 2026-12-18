; Pancake Studio installer (Inno Setup 6)
; Build with: ISCC.exe installer\PancakeStudio.iss

#define MyAppName "Pancake Studio"
#define MyAppVersion "1.1.0"
#define MyAppPublisher "TTVNerdWord"
#define MyAppURL "https://ttvnerdword.github.io/pancake-studio/"
#define MyAppSupportURL "https://github.com/TTVNerdWord/pancake-studio/issues"
#define MyAppUpdatesURL "https://github.com/TTVNerdWord/pancake-studio/releases"

[Setup]
AppId={{2B87D57B-AB74-4EB9-8B3A-A5A3C22ED416}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppVerName={#MyAppName} {#MyAppVersion}
AppPublisher={#MyAppPublisher}
AppPublisherURL={#MyAppURL}
AppSupportURL={#MyAppSupportURL}
AppUpdatesURL={#MyAppUpdatesURL}
VersionInfoVersion=1.1.0.0
VersionInfoCompany={#MyAppPublisher}
VersionInfoDescription={#MyAppName} installer
VersionInfoProductName={#MyAppName}
VersionInfoProductVersion={#MyAppVersion}
DefaultDirName={autopf}\Pancake Studio
DefaultGroupName={#MyAppName}
DisableProgramGroupPage=yes
AllowNoIcons=yes
PrivilegesRequired=lowest
OutputDir=..\dist
OutputBaseFilename=PancakeStudio-Setup
SetupIconFile=..\pancake-studio.ico
UninstallDisplayIcon={app}\pancake-studio.ico
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
MinVersion=10.0

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: checkedonce

[Files]
Source: "..\Pancake Studio.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\Pancake Studio.cmd"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\Pancake Studio.vbs"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\ipa-tool.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\pancake-config.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\pancake-studio.ico"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\README.md"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\LICENSE"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\1 - UNPACK ipa.cmd"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\2 - REPACK ipa.cmd"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\3 - AUTO REPACK while editing.cmd"; DestDir: "{app}"; Flags: ignoreversion
; Keep a user's existing config (including vscodePath) when reinstalling.
Source: "..\pancake.config.json"; DestDir: "{app}"; Flags: onlyifdoesntexist

[Icons]
Name: "{autoprograms}\Pancake Studio"; Filename: "{win}\System32\wscript.exe"; Parameters: """{app}\Pancake Studio.vbs"""; WorkingDir: "{app}"; IconFilename: "{app}\pancake-studio.ico"; Comment: "Pick an .ipa, unpack and edit, repack on save, send via Taildrop"
Name: "{autodesktop}\Pancake Studio"; Filename: "{win}\System32\wscript.exe"; Parameters: """{app}\Pancake Studio.vbs"""; WorkingDir: "{app}"; IconFilename: "{app}\pancake-studio.ico"; Comment: "Pick an .ipa, unpack and edit, repack on save, send via Taildrop"; Tasks: desktopicon

[Run]
Filename: "{win}\System32\wscript.exe"; Parameters: """{app}\Pancake Studio.vbs"""; WorkingDir: "{app}"; Description: "{cm:LaunchProgram,Pancake Studio}"; Flags: nowait postinstall skipifsilent
