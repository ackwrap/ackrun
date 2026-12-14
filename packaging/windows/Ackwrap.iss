[Setup]
AppId={{31A368EF-4767-4C5D-8F0D-4D4CB7DCCA00}
AppName=Ackwrap
AppPublisher=Ackwrap
AppPublisherURL=https://github.com/ackwrap/ackrun
AppSupportURL=https://github.com/ackwrap/ackrun/issues
AppVersion={#Version}
WizardStyle=modern dynamic
DisableWelcomePage=no
DefaultDirName={autopf}\Ackwrap
DisableDirPage=yes
AlwaysShowDirOnReadyPage=yes
DisableProgramGroupPage=yes
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir={#OutputDir}
OutputBaseFilename=ackwrap_{#Version}_windows_amd64
SetupIconFile=..\..\desktop\windows\runner\resources\app_icon.ico
LicenseFile={#LicenseNotice}
UninstallDisplayIcon={app}\Panel\{#Version}\ackwrap_desktop.exe
CloseApplications=force
CloseApplicationsFilter=ackwrap_desktop.exe
RestartApplications=no
Compression=lzma2
SolidCompression=yes

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"
Name: "chinesesimplified"; MessagesFile: "{#Chinese}"

[Messages]
english.WelcomeLabel2=Setup will install the Ackwrap desktop panel, the background service with sing-box, and the Wintun driver.%n%nAdministrator permission is required to register the Windows service. It keeps running when you close the panel.
chinesesimplified.WelcomeLabel2=安装程序将安装 Ackwrap 桌面面板、内置 sing-box 的后台服务和 Wintun 驱动。%n%n注册 Windows 服务需要管理员权限。关闭面板后，后台服务继续运行。
english.LicenseLabel3=Read the licenses for Ackwrap and the bundled components. Accept the terms to continue.
chinesesimplified.LicenseLabel3=请阅读 Ackwrap 及随包组件的许可证。接受条款后可继续安装。
english.FinishedLabel=Ackwrap is installed. Open it from the Start menu or use the option below.
chinesesimplified.FinishedLabel=Ackwrap 已安装。可从开始菜单打开，也可以勾选下方选项立即打开。

[CustomMessages]
english.LaunchPanel=Open Ackwrap
chinesesimplified.LaunchPanel=打开 Ackwrap
english.InstallIncomplete=Ackwrap setup could not finish
chinesesimplified.InstallIncomplete=Ackwrap 安装未完成
english.ServicePortInUse=Windows could not assign a local management port to the Ackwrap service. Check the service log and try again.
chinesesimplified.ServicePortInUse=Windows 无法为 Ackwrap 后台服务分配本机管理端口。请查看服务日志后重试。
english.ServiceFailed=The Ackwrap service operation %1 failed (code %2).%n%n%3%n%nService log: %4
chinesesimplified.ServiceFailed=Ackwrap 后台服务操作 %1 失败（错误码 %2）。%n%n%3%n%n服务日志：%4
english.UninstallBlocked=Ackwrap could not finish closing the desktop panel or removing the background service. No application files have been removed. Close Ackwrap from the tray and retry.%n%n%1
chinesesimplified.UninstallBlocked=未能完全退出 Ackwrap 桌面端或移除后台服务，已暂停卸载，程序文件仍保留。请从托盘退出 Ackwrap 后重试。%n%n%1

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
Source: "{#Backend}"; DestDir: "{app}"; DestName: "ackwrap.exe"; Flags: ignoreversion
Source: "{#Driver}\wintun.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Driver}\Wintun-LICENSE.txt"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\..\LICENSE"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\..\sing-box\LICENSE"; DestDir: "{app}"; DestName: "sing-box-LICENSE.txt"; Flags: ignoreversion
Source: "{#Panel}\*"; DestDir: "{app}\Panel\{#Version}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{commonprograms}\Ackwrap"; Filename: "{app}\Panel\{#Version}\ackwrap_desktop.exe"; Parameters: "--managed-service"
Name: "{commondesktop}\Ackwrap"; Filename: "{app}\Panel\{#Version}\ackwrap_desktop.exe"; Parameters: "--managed-service"; Tasks: desktopicon

[Run]
Filename: "{app}\Panel\{#Version}\ackwrap_desktop.exe"; Parameters: "--managed-service"; Description: "{cm:LaunchPanel}"; Flags: postinstall nowait skipifsilent runasoriginaluser; Check: CanLaunchPanel

[UninstallDelete]
Type: filesandordirs; Name: "{app}\PanelConnections"

[Code]
var
  ServiceInstallError: String;

function CanLaunchPanel: Boolean;
begin
  Result := ServiceInstallError = '';
end;

function ServiceCommand(const Operation: String): String;
var
  ExitCode: Integer;
  Output: TExecOutput;
  Details: String;
begin
  Result := '';
  ExitCode := -1;
  Details := '';
  try
    if ExecAndCaptureOutput(ExpandConstant('{app}\ackwrap.exe'), Operation, '', SW_HIDE,
        ewWaitUntilTerminated, ExitCode, Output) then
    begin
      if ExitCode = 0 then
        Exit;
      if (Operation = 'service-install') and (ExitCode = 2) then
      begin
        Result := CustomMessage('ServicePortInUse');
        Exit;
      end;
      if GetArrayLength(Output.StdErr) > 0 then
        Details := Output.StdErr[GetArrayLength(Output.StdErr) - 1];
    end
    else
      Details := SysErrorMessage(ExitCode);
  except
    Details := GetExceptionMessage;
  end;
  if Operation = 'service-remove' then
  begin
    Result := FmtMessage(CustomMessage('UninstallBlocked'), [Details]);
    Exit;
  end;
  Result := FmtMessage(CustomMessage('ServiceFailed'), [Operation, IntToStr(ExitCode), Details,
    ExpandConstant('{sys}\config\systemprofile\Ackwrap\service.log')]);
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  Result := '';
  if FileExists(ExpandConstant('{app}\ackwrap.exe')) then
    Result := ServiceCommand('service-stop');
end;

procedure CurStepChanged(Step: TSetupStep);
begin
  if Step = ssPostInstall then
  begin
    ServiceInstallError := ServiceCommand('service-install');
    if ServiceInstallError <> '' then
      Log(ServiceInstallError);
  end;
end;

procedure CurPageChanged(PageID: Integer);
begin
  if (PageID = wpFinished) and (ServiceInstallError <> '') then
  begin
    WizardForm.FinishedHeadingLabel.Caption := CustomMessage('InstallIncomplete');
    WizardForm.FinishedLabel.Caption := ServiceInstallError;
    WizardForm.FinishedLabel.Height := WizardForm.FinishedPage.ClientHeight -
      WizardForm.FinishedLabel.Top;
  end;
end;

function GetCustomSetupExitCode: Integer;
begin
  Result := 0;
  if ServiceInstallError <> '' then
    Result := 10;
end;

procedure CurUninstallStepChanged(Step: TUninstallStep);
var
  Error: String;
begin
  if Step = usUninstall then
  begin
    { Hold until the uninstaller exits, including while files are removed. }
    CreateMutex('Global\AckwrapUninstall');
    Log('Closing the installed Ackwrap panels before stopping and removing the service');
    Error := ServiceCommand('service-remove');
    if Error <> '' then
      RaiseException(Error);
  end;
end;
