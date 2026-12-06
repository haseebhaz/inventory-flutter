; Windows installer (Inno Setup), built by GitHub Actions.
; Per-user install into %LOCALAPPDATA%\Inventory: no admin password needed, and the
; app can update itself there. Creates Desktop + Start menu shortcuts and opens the app.
#define MyVer GetEnv("APPVER")

[Setup]
AppId={{02DC1E23-20CB-409B-B85C-E239191CE5FD}
AppName=Carawan Inventory
AppVersion={#MyVer}
AppVerName=Carawan Inventory {#MyVer}
AppPublisher=Al Carawan Bakery and Sweets LLC
DefaultDirName={localappdata}\Inventory
DisableDirPage=yes
DisableProgramGroupPage=yes
DisableReadyPage=yes
PrivilegesRequired=lowest
OutputDir=..
OutputBaseFilename=Inventory_Setup_v{#MyVer}
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\inventory.exe
UninstallDisplayName=Carawan Inventory
Compression=lzma2
SolidCompression=yes
CloseApplications=yes
RestartApplications=no
WizardStyle=modern

[InstallDelete]
; the old code folder (from versions before the "appdata" folder) is not used any more
Type: filesandordirs; Name: "{app}\data"

[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{userprograms}\Carawan Inventory"; Filename: "{app}\inventory.exe"
Name: "{userdesktop}\Carawan Inventory"; Filename: "{app}\inventory.exe"

[Run]
Filename: "{app}\inventory.exe"; Description: "Open Carawan Inventory"; Flags: nowait postinstall skipifsilent
; automatic update (silent install started by the app): open the app again afterwards
Filename: "{app}\inventory.exe"; Flags: nowait; Check: WizardSilent
