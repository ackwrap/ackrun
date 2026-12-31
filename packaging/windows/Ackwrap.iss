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
SetupMutex=Global\AckwrapSetup
CloseApplications=no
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
english.ConfirmUninstall=Uninstall %1? This will close the desktop panel, including open SSH sessions, and stop the background service. You can choose whether to keep local data in the next step.
chinesesimplified.ConfirmUninstall=确定要卸载 %1 吗？卸载时会关闭桌面端和所有 SSH 会话，并停止后台服务。下一步可选择是否保留本地数据。

[CustomMessages]
english.UpgradeNotice=Save your work before upgrading. Setup will close the installed panel, tray and SSH sessions, then restart the service. Proxy traffic may be interrupted briefly. Your settings and data will be kept.
chinesesimplified.UpgradeNotice=请先保存工作。升级会退出已安装的面板、托盘和 SSH 会话，并重启后台服务。代理连接可能短暂中断。配置和本地数据将保留。
english.UpgradeBlocked=Cannot replace %1. Close applications using the file and retry. Keep any remaining backup files for recovery.
chinesesimplified.UpgradeBlocked=无法替换 %1。请关闭占用文件的程序后重试。如有残留备份，请保留以便恢复。
english.RestoreFailed=Could not fully restore the previous installation. Keep the backup files in %1.%n%n%2
chinesesimplified.RestoreFailed=未能完整恢复旧版，请保留 %1 中的备份文件。%n%n%2
english.CleanupFailed=The update is installed. Some previous files could not be removed. Close any open panel files and run Setup again.%n%n%1
chinesesimplified.CleanupFailed=新版已安装，部分旧文件未清理。请关闭占用面板文件的程序后重新运行安装包。%n%n%1
english.LaunchPanel=Open Ackwrap
chinesesimplified.LaunchPanel=打开 Ackwrap
english.InstallIncomplete=Ackwrap setup could not finish
chinesesimplified.InstallIncomplete=Ackwrap 安装未完成
english.ServicePortInUse=Windows could not assign a local management port to the Ackwrap service. Check the service log and try again.
chinesesimplified.ServicePortInUse=Windows 无法为 Ackwrap 后台服务分配本机管理端口。请查看服务日志后重试。
english.ServiceFailed=The Ackwrap service operation %1 failed (code %2).%n%n%3%n%nService log: %4
chinesesimplified.ServiceFailed=Ackwrap 后台服务操作 %1 失败（错误码 %2）。%n%n%3%n%n服务日志：%4
english.UninstallBlocked=Windows could not remove the Ackwrap service. No application files have been removed. Close any open service properties windows and retry. If the installation is damaged, run the latest installer over it first.%n%n%1
chinesesimplified.UninstallBlocked=Windows 未能移除 Ackwrap 后台服务，程序文件仍保留。请关闭服务属性窗口后重试。若安装文件缺失，可直接覆盖安装最新版后再卸载。%n%n%1
english.PanelCloseFailed=Ackwrap could not close the installed panel. Exit Ackwrap from the tray and retry. Application files and data are unchanged.%n%n%1
chinesesimplified.PanelCloseFailed=未能关闭已安装的面板。请从托盘退出 Ackwrap 后重试。程序文件和数据均已保留。%n%n%1
english.UninstallOptions=Uninstall Ackwrap
chinesesimplified.UninstallOptions=卸载 Ackwrap
english.RemoveData=Also delete local Ackwrap data
chinesesimplified.RemoveData=同时清理 Ackwrap 本地数据
english.RemoveDataHint=Leave unchecked to keep your data for reinstall. Checking this permanently deletes shared subscriptions, nodes, rules, credentials and logs, plus this account's panel preferences and AI profiles.
chinesesimplified.RemoveDataHint=不勾选可在重装后继续使用原有数据。勾选后将永久删除本机所有用户共享的订阅、节点、规则、凭据和日志，以及当前账户的面板偏好和 AI 配置。
english.UninstallButton=Uninstall
chinesesimplified.UninstallButton=卸载
english.RemoveDataFailed=Some data could not be deleted from %1.%n%nClose any files in this folder and retry, or choose Cancel to leave the remaining data in place.
chinesesimplified.RemoveDataFailed=未能完全清理以下目录：%n%1%n%n请关闭占用文件的程序后重试，或点击“取消”保留剩余数据。

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
; Keep these first for ExtractTemporaryFile with solid compression.
Source: "{#Backend}"; DestDir: "{app}"; DestName: "ackwrap.exe"; Flags: ignoreversion; Check: not UpgradePrepared
Source: "{#Driver}\wintun.dll"; DestDir: "{app}"; Flags: ignoreversion; Check: not UpgradePrepared
Source: "{#Cronet}"; DestDir: "{app}"; Flags: ignoreversion; Check: not UpgradePrepared
Source: "{#Driver}\Wintun-LICENSE.txt"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\..\LICENSE"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\..\backend\internal\ai\gateway\AI-Gateway-LICENSE.txt"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\..\sing-box\LICENSE"; DestDir: "{app}"; DestName: "sing-box-LICENSE.txt"; Flags: ignoreversion
Source: "{#Panel}\*"; DestDir: "{app}\Panel\{#Version}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{commonprograms}\Ackwrap"; Filename: "{app}\Panel\{#Version}\ackwrap_desktop.exe"; Parameters: "--managed-service"; Check: CanInstallLinks
Name: "{commondesktop}\Ackwrap"; Filename: "{app}\Panel\{#Version}\ackwrap_desktop.exe"; Parameters: "--managed-service"; Tasks: desktopicon; Check: CanInstallLinks

[Run]
Filename: "{app}\Panel\{#Version}\ackwrap_desktop.exe"; Parameters: "--managed-service"; Description: "{cm:LaunchPanel}"; Flags: postinstall nowait skipifsilent runasoriginaluser; Check: CanLaunchPanel

[UninstallDelete]
Type: files; Name: "{app}\ackwrap.exe"
Type: files; Name: "{app}\wintun.dll"
Type: files; Name: "{app}\libcronet.dll"
Type: filesandordirs; Name: "{app}\PanelConnections"

[Code]
var
  ServiceInstallError: String;
  RemoveLocalData: Boolean;
  Upgrading, BackendSaved, DriverSaved, PanelSaved, DriverInstalled, StartedNew: Boolean;
  CronetSaved, CronetInstalled: Boolean;
  OldState: String;
  PanelSessions: String;
  PanelGuard: THandle;

function UpgradePrepared: Boolean;
begin
  Result := Upgrading;
end;

function CanLaunchPanel: Boolean;
begin
  Result := ServiceInstallError = '';
end;

function RunBackend(const FileName, Operation: String): String;
var
  ExitCode: Integer;
  Output: TExecOutput;
  Details: String;
begin
  Result := '';
  ExitCode := -1;
  Details := '';
  try
    if ExecAndCaptureOutput(FileName, Operation, '', SW_HIDE,
        ewWaitUntilTerminated, ExitCode, Output) then
    begin
      if (Operation = 'service-prepare-upgrade') and (GetArrayLength(Output.StdOut) > 0) then
      begin
        OldState := Trim(Output.StdOut[0]);
        if GetArrayLength(Output.StdOut) > 1 then
          PanelSessions := Trim(Output.StdOut[1]);
      end;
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
    if Details = '' then
      Details := 'service-remove (' + IntToStr(ExitCode) + ')';
    if Pos('stop installed Ackwrap desktop panels', Details) > 0 then
      Result := FmtMessage(CustomMessage('PanelCloseFailed'), [Details])
    else
      Result := FmtMessage(CustomMessage('UninstallBlocked'), [Details]);
    Exit;
  end;
  Result := FmtMessage(CustomMessage('ServiceFailed'), [Operation, IntToStr(ExitCode), Details,
    ExpandConstant('{sys}\config\systemprofile\Ackwrap\service.log')]);
end;

function ServiceCommand(const Operation: String): String;
begin
  Result := RunBackend(ExpandConstant('{app}\ackwrap.exe'), Operation);
end;

function UpdateReadyMemo(Space, NewLine, UserInfo, DirInfo, TypeInfo, ComponentsInfo,
  GroupInfo, TasksInfo: String): String;
begin
  Result := DirInfo;
  if TasksInfo <> '' then
    Result := Result + NewLine + NewLine + TasksInfo;
  if FileExists(ExpandConstant('{app}\ackwrap.exe')) then
    Result := CustomMessage('UpgradeNotice') + NewLine + NewLine + Result;
end;

#include "upgrade.iss"

procedure CurStepChanged(Step: TSetupStep);
begin
  if Step = ssPostInstall then
  begin
    if Upgrading then
      FinishUpgrade()
    else
      ServiceInstallError := ServiceCommand('service-install');
    if ServiceInstallError <> '' then
      Log(ServiceInstallError);
  end;
end;

procedure DeinitializeSetup;
var
  Error: String;
begin
  if Upgrading then
  begin
    Error := RollbackUpgrade();
    if Error <> '' then
      SuppressibleMsgBox(Error, mbCriticalError, MB_OK, IDOK);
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

procedure ChooseUninstallOptions;
var
  Form: TSetupForm;
  CheckBox: TNewCheckBox;
  HintText: TNewStaticText;
  UninstallButton, CancelButton: TNewButton;
  Margin, ButtonWidth: Integer;
begin
  RemoveLocalData := False;
  if UninstallSilent then
    Exit;

  Margin := ScaleX(16);
  Form := CreateCustomForm(ScaleX(420), ScaleY(160), False, True);
  try
    Form.Caption := CustomMessage('UninstallOptions');
    CheckBox := TNewCheckBox.Create(Form);
    CheckBox.Parent := Form;
    CheckBox.SetBounds(Margin, ScaleY(16), Form.ClientWidth - 2 * Margin, ScaleY(20));
    CheckBox.Caption := CustomMessage('RemoveData');
    CheckBox.Checked := False;

    HintText := TNewStaticText.Create(Form);
    HintText.Parent := Form;
    HintText.AutoSize := False;
    HintText.WordWrap := True;
    HintText.SetBounds(Margin, CheckBox.Top + CheckBox.Height + ScaleY(6), CheckBox.Width, 0);
    HintText.Caption := CustomMessage('RemoveDataHint');
    HintText.AdjustHeight;

    UninstallButton := TNewButton.Create(Form);
    UninstallButton.Parent := Form;
    UninstallButton.Caption := CustomMessage('UninstallButton');
    UninstallButton.ModalResult := mrOk;
    CancelButton := TNewButton.Create(Form);
    CancelButton.Parent := Form;
    CancelButton.Caption := SetupMessage(msgButtonCancel);
    CancelButton.ModalResult := mrCancel;
    CancelButton.Cancel := True;
    CancelButton.Default := True;
    ButtonWidth := Form.CalculateButtonWidth([UninstallButton.Caption, CancelButton.Caption]);
    CancelButton.SetBounds(Form.ClientWidth - Margin - ButtonWidth,
      HintText.Top + HintText.Height + ScaleY(18), ButtonWidth, ScaleY(25));
    UninstallButton.SetBounds(CancelButton.Left - ButtonWidth - ScaleX(8),
      CancelButton.Top, ButtonWidth, CancelButton.Height);
    Form.ClientHeight := CancelButton.Top + CancelButton.Height + ScaleY(14);
    Form.ActiveControl := CancelButton;
    if Form.ShowModal() <> mrOk then
      Abort;
    RemoveLocalData := CheckBox.Checked;
  finally
    Form.Free();
  end;
end;

procedure RemoveDataDirectory(const Path: String);
begin
  while DirExists(Path) do
  begin
    if DelTree(Path, True, True, True) then
      Exit;
    Log('Could not completely remove Ackwrap data from ' + Path);
    if MsgBox(FmtMessage(CustomMessage('RemoveDataFailed'), [Path]),
        mbError, MB_RETRYCANCEL) <> IDRETRY then
      Exit;
  end;
end;

procedure CurUninstallStepChanged(Step: TUninstallStep);
var
  Error: String;
begin
  if Step = usAppMutexCheck then
    ChooseUninstallOptions()
  else if Step = usUninstall then
  begin
    { Hold until the uninstaller exits, including while files are removed. }
    CreateMutex('Global\AckwrapUninstall');
    Log('Closing the installed Ackwrap panels before stopping and removing the service');
    repeat
      Error := ServiceCommand('service-remove');
      if Error = '' then
        Break;
      Log(Error);
      if UninstallSilent then
        RaiseException(Error);
      if MsgBox(Error, mbError, MB_RETRYCANCEL) <> IDRETRY then
        Abort;
    until False;
  end
  else if (Step = usPostUninstall) and RemoveLocalData then
  begin
    { Only the managed service and the uninstalling account's own panel data. }
    RemoveDataDirectory(ExpandConstant('{sys}\config\systemprofile\Ackwrap'));
    RemoveDataDirectory(ExpandConstant('{userappdata}\Ackwrap Desktop'));
  end;
end;
