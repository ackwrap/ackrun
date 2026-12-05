[Setup]
AppId={{31A368EF-4767-4C5D-8F0D-4D4CB7DCCA00}
AppName=Ackwrap
AppPublisher=Ackwrap
AppVersion={#Version}
DefaultDirName={autopf}\Ackwrap
DisableDirPage=yes
DisableProgramGroupPage=yes
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir={#OutputDir}
OutputBaseFilename=ackwrap_{#Version}_windows_amd64
SetupIconFile=..\..\desktop\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\Panel\{#Version}\ackwrap_desktop.exe
CloseApplications=no
RestartApplications=no
Compression=lzma2
SolidCompression=yes

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"
Name: "chinesesimplified"; MessagesFile: "{#Chinese}"

[CustomMessages]
english.ServiceFailed=Could not manage the Ackwrap service (code %1). Check the service log and try again.
chinesesimplified.ServiceFailed=无法管理 Ackwrap 后台服务（错误码 %1）。请查看服务日志后重试。

[Files]
Source: "{#Backend}"; DestDir: "{app}"; DestName: "ackwrap.exe"; Flags: ignoreversion
Source: "{#Driver}\wintun.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Driver}\Wintun-LICENSE.txt"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\..\LICENSE"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Panel}\*"; DestDir: "{app}\Panel\{#Version}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{commonprograms}\Ackwrap"; Filename: "{app}\Panel\{#Version}\ackwrap_desktop.exe"

[Code]
function ServiceCommand(const Operation: String): String;
var
  ExitCode: Integer;
begin
  Result := '';
  if not Exec(ExpandConstant('{app}\ackwrap.exe'), Operation, '', SW_HIDE,
      ewWaitUntilTerminated, ExitCode) or (ExitCode <> 0) then
    Result := FmtMessage(CustomMessage('ServiceFailed'), [IntToStr(ExitCode)]);
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  Result := '';
  if FileExists(ExpandConstant('{app}\ackwrap.exe')) then
    Result := ServiceCommand('service-stop');
end;

procedure CurStepChanged(Step: TSetupStep);
var
  Error: String;
begin
  if Step = ssPostInstall then
  begin
    Error := ServiceCommand('service-install');
    if Error <> '' then
      RaiseException(Error);
  end;
end;

procedure CurUninstallStepChanged(Step: TUninstallStep);
var
  Error: String;
begin
  if Step = usUninstall then
  begin
    Error := ServiceCommand('service-remove');
    if Error <> '' then
      RaiseException(Error);
  end;
end;
