; Установщик «Пульта» для Windows. Ставится без прав администратора в папку пользователя.
#define AppVer GetEnv("PULT_VER")
#if AppVer == ""
  #define AppVer "1.0.0"
#endif

[Setup]
AppId={{6C1B7E52-9F3A-4C8E-B5D1-2A7F0E9C4D11}
AppName=Пульт
AppVersion={#AppVer}
AppPublisher=Пульт ИИ-чатов
AppPublisherURL=https://pult-site.laau-site.workers.dev
DefaultDirName={localappdata}\Programs\Pult
DisableDirPage=yes
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
OutputBaseFilename=Pult-Setup
SetupIconFile=pult.ico
UninstallDisplayIcon={app}\Pult.exe
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
CloseApplications=force

[Languages]
Name: "ru"; MessagesFile: "compiler:Languages\Russian.isl"
Name: "uk"; MessagesFile: "compiler:Languages\Ukrainian.isl"
Name: "en"; MessagesFile: "compiler:Default.isl"

[Files]
Source: "..\dist\Pult\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion

[Icons]
Name: "{userprograms}\Пульт"; Filename: "{app}\Pult.exe"
Name: "{userdesktop}\Пульт"; Filename: "{app}\Pult.exe"

[Run]
Filename: "{app}\Pult.exe"; Description: "Запустить Пульт"; Flags: nowait postinstall

[UninstallRun]
Filename: "{sys}\taskkill.exe"; Parameters: "/IM Pult.exe /F"; Flags: runhidden; RunOnceId: "KillPult"

[Registry]
; автозапуск программа ставит сама; при удалении убираем его
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueName: "Pult"; Flags: uninsdeletevalue dontcreatekey

[Code]
// перед установкой закрываем старую программу и её служебный процесс (обновление поверх)
function PrepareToInstall(var NeedsRestart: Boolean): String;
var Code: Integer;
begin
  Exec(ExpandConstant('{sys}	askkill.exe'), '/IM Pult.exe /F', '', SW_HIDE, ewWaitUntilTerminated, Code);
  Sleep(800);
  Result := '';
end;
