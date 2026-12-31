{ The desktop runner checks this mutex before taking its per-session lock.
  Unlike uninstall, release it before the completion page can launch the panel. }
function LockPanels(Attributes: THandle; InitialOwner: Boolean; Name: String): THandle;
  external 'CreateMutexW@kernel32.dll stdcall';
function ReleasePanels(Handle: THandle): Boolean;
  external 'CloseHandle@kernel32.dll stdcall';

function AppFile(const Name: String): String;
begin
  Result := ExpandConstant('{app}\') + Name;
end;

procedure UnlockPanels;
begin
  if PanelGuard <> 0 then
    ReleasePanels(PanelGuard);
  PanelGuard := 0;
end;

procedure MoveFileChecked(const FromName, ToName: String);
begin
  if not RenameFile(AppFile(FromName), AppFile(ToName)) then
    RaiseException(FmtMessage(CustomMessage('UpgradeBlocked'), [AppFile(FromName)]));
end;

procedure RemoveFileChecked(const Name: String);
begin
  if FileExists(AppFile(Name)) and not DeleteFile(AppFile(Name)) then
    RaiseException(FmtMessage(CustomMessage('UpgradeBlocked'), [AppFile(Name)]));
end;

function RollbackUpgrade: String;
var
  Error, Details: String;
begin
  Details := '';
  Log('Restoring previous Ackwrap installation');
  { A failed service operation must not leave a same-version panel hidden. }
  if PanelSaved and not RenameFile(AppFile('Panel\{#Version}-previous'), AppFile('Panel\{#Version}')) then
    Details := FmtMessage(CustomMessage('UpgradeBlocked'), [AppFile('Panel\{#Version}')]) + #13#10;
  try
    if StartedNew then
    begin
      if OldState = 'absent' then
        Error := ServiceCommand('service-remove')
      else
        Error := ServiceCommand('service-stop');
      if Error <> '' then
        RaiseException(Error);
    end;
    if CronetInstalled then
      RemoveFileChecked('libcronet.dll');
    if CronetSaved then
      MoveFileChecked('libcronet.dll.previous', 'libcronet.dll');
    if DriverInstalled then
      RemoveFileChecked('wintun.dll');
    if DriverSaved then
      MoveFileChecked('wintun.dll.previous', 'wintun.dll');
    if BackendSaved then
    begin
      RemoveFileChecked('ackwrap.exe');
      MoveFileChecked('ackwrap.exe.previous', 'ackwrap.exe');
    end;
    if OldState = 'running' then
    begin
      Error := ServiceCommand('service-install');
      if Error <> '' then
        RaiseException(Error);
    end;
  except
    Details := Details + GetExceptionMessage;
  end;
  Result := '';
  if Details <> '' then
  begin
    Result := FmtMessage(CustomMessage('RestoreFailed'), [ExpandConstant('{app}'), Details]);
    Log(Result);
  end;
  Upgrading := False;
  UnlockPanels();
end;

procedure StageFile(const Source, Target: String);
begin
  ExtractTemporaryFile(Source);
  if not CopyFile(ExpandConstant('{tmp}\') + Source, AppFile(Target), True) then
    RaiseException(FmtMessage(CustomMessage('UpgradeBlocked'), [AppFile(Target)]));
end;

function PanelComplete(const Dir: String): Boolean;
begin
  Result := FileExists(Dir + '\ackwrap_desktop.exe') and FileExists(Dir + '\flutter_windows.dll') and
    FileExists(Dir + '\data\app.so') and FileExists(Dir + '\data\icudtl.dat') and
    DirExists(Dir + '\data\flutter_assets');
end;

function CanInstallLinks: Boolean;
begin
  Result := PanelComplete(AppFile('Panel\{#Version}'));
end;

function OldPanel(const Path: String): Boolean;
var
  Dir, Version: String;
begin
  Dir := ExtractFileDir(Path);
  Version := ExtractFileName(Dir);
  Result := (CompareText(ExtractFileName(Path), 'ackwrap_desktop.exe') = 0) and
    (CompareText(ExtractFileDir(Dir), AppFile('Panel')) = 0) and
    (CompareText(Version, '{#Version}') <> 0) and (Version <> '') and
    (Pos(Copy(Version, 1, 1), '0123456789') > 0) and PanelComplete(Dir);
end;

{ Only retarget existing managed entries. Do not enable panel autostart. }
procedure UpdateRunKey(Root: Integer; const Target: String);
var
  Key, Command, Path, Args: String;
begin
  Key := 'Software\Microsoft\Windows\CurrentVersion\Run';
  Args := ' --managed-service';
  if RegQueryStringValue(Root, Key, 'Ackwrap', Command) and
      (CompareText(Copy(Command, Length(Command) - Length(Args) + 1, Length(Args)), Args) = 0) then
  begin
    Path := RemoveQuotes(Copy(Command, 1, Length(Command) - Length(Args)));
    if OldPanel(Path) and not RegWriteStringValue(Root, Key, 'Ackwrap', '"' + Target + '"' + Args) then
      RaiseException(FmtMessage(CustomMessage('UpgradeBlocked'), [Key]));
  end;
end;

procedure UpdateLink(const Folder, Target: String);
var
  FileName: String;
  Shell, Link: Variant;
begin
  FileName := ExpandConstant(Folder) + '\Ackwrap.lnk';
  if not FileExists(FileName) then
    Exit;
  Shell := CreateOleObject('WScript.Shell');
  Link := Shell.CreateShortcut(FileName);
  if (Link.Arguments = '--managed-service') and OldPanel(Link.TargetPath) then
  begin
    Link.TargetPath := Target;
    Link.WorkingDirectory := ExtractFileDir(Target);
    Link.Save();
  end;
end;

procedure UpdateLaunchers;
var
  Target: String;
begin
  Target := AppFile('Panel\{#Version}\ackwrap_desktop.exe');
  UpdateRunKey(HKLM, Target);
  UpdateRunKey(HKCU, Target);
  UpdateLink('{commonstartup}', Target);
  UpdateLink('{userstartup}', Target);
  UpdateLink('{commondesktop}', Target);
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Error: String;
  StagedBackend, StagedDriver, StagedCronet: Boolean;
begin
  Result := '';
  if Upgrading then
    Exit;
  if FileExists(AppFile('ackwrap.exe.previous')) or FileExists(AppFile('wintun.dll.previous')) or
      FileExists(AppFile('libcronet.dll.previous')) or
      DirExists(AppFile('Panel\{#Version}-previous')) or CheckForMutexes('Global\AckwrapUninstall') then
  begin
    Result := FmtMessage(CustomMessage('UpgradeBlocked'), [ExpandConstant('{app}')]);
    Exit;
  end;
  { The legacy uninstaller may have removed the executable before SCM
    finished, leaving a service, a tray process or a versioned panel. }
  if not FileExists(AppFile('ackwrap.exe')) and not DirExists(AppFile('Panel')) and
      not RegKeyExists(HKLM, 'SYSTEM\CurrentControlSet\Services\Ackwrap') then
    Exit;

  { Finish extraction before interrupting the old service. Move files on the
    same volume, and leave the old panel and shortcuts intact until ready. }
  OldState := '';
  BackendSaved := False;
  DriverSaved := False;
  DriverInstalled := False;
  CronetSaved := False;
  CronetInstalled := False;
  PanelSaved := False;
  PanelSessions := '';
  StartedNew := False;
  try
    try
      StageFile('ackwrap.exe', 'ackwrap-setup.exe');
      StagedBackend := True;
      StageFile('wintun.dll', 'wintun-setup.dll');
      StagedDriver := True;
      StageFile('libcronet.dll', 'libcronet-setup.dll');
      StagedCronet := True;
      PanelGuard := LockPanels(0, False, 'Global\AckwrapUninstall');
      if PanelGuard = 0 then
        RaiseException(SysErrorMessage(DLLGetLastError));
      Upgrading := True;
      Log('Closing installed panels and stopping the old Ackwrap service');
      Error := RunBackend(AppFile('ackwrap-setup.exe'), 'service-prepare-upgrade');
      if Error <> '' then
        RaiseException(Error);
      if (OldState <> 'running') and (OldState <> 'stopped') and (OldState <> 'absent') then
        RaiseException(FmtMessage(CustomMessage('UpgradeBlocked'), [AppFile('ackwrap.exe')]));

      if FileExists(AppFile('ackwrap.exe')) then
      begin
        MoveFileChecked('ackwrap.exe', 'ackwrap.exe.previous');
        BackendSaved := True;
      end;
      if FileExists(AppFile('wintun.dll')) then
      begin
        MoveFileChecked('wintun.dll', 'wintun.dll.previous');
        DriverSaved := True;
      end;
      if FileExists(AppFile('libcronet.dll')) then
      begin
        MoveFileChecked('libcronet.dll', 'libcronet.dll.previous');
        CronetSaved := True;
      end;
      MoveFileChecked('libcronet-setup.dll', 'libcronet.dll');
      StagedCronet := False;
      CronetInstalled := True;
      MoveFileChecked('wintun-setup.dll', 'wintun.dll');
      StagedDriver := False;
      DriverInstalled := True;
      MoveFileChecked('ackwrap-setup.exe', 'ackwrap.exe');
      StagedBackend := False;
      StartedNew := True;
      Error := ServiceCommand('service-install');
      if Error <> '' then
        RaiseException(Error);

      { A repair install can replace the very same version. }
      if DirExists(AppFile('Panel\{#Version}')) then
      begin
        MoveFileChecked('Panel\{#Version}', 'Panel\{#Version}-previous');
        PanelSaved := True;
      end;
    except
      Result := GetExceptionMessage;
      if Upgrading then
      begin
        Error := RollbackUpgrade();
        if Error <> '' then
          Result := Result + #13#10 + Error;
      end;
    end;
  finally
    if StagedBackend then
      DeleteFile(AppFile('ackwrap-setup.exe'));
    if StagedDriver then
      DeleteFile(AppFile('wintun-setup.dll'));
    if StagedCronet then
      DeleteFile(AppFile('libcronet-setup.dll'));
  end;
end;

procedure FinishUpgrade;
var
  Error: String;
begin
  if not PanelComplete(AppFile('Panel\{#Version}')) then
  begin
    ServiceInstallError := FmtMessage(CustomMessage('UpgradeBlocked'), [AppFile('Panel\{#Version}')]);
    if PanelSaved and DirExists(AppFile('Panel\{#Version}')) then
      RenameFile(AppFile('Panel\{#Version}'), AppFile('Panel\{#Version}-incomplete'));
    Error := RollbackUpgrade();
    if Error <> '' then
      ServiceInstallError := ServiceInstallError + #13#10 + Error;
    Exit;
  end;
  Upgrading := False;
  try
    if BackendSaved then
      RemoveFileChecked('ackwrap.exe.previous');
    if DriverSaved then
      RemoveFileChecked('wintun.dll.previous');
    if CronetSaved then
      RemoveFileChecked('libcronet.dll.previous');
    UpdateLaunchers();
    Error := ServiceCommand('service-cleanup-panels');
  except
    Error := GetExceptionMessage;
  end;
  UnlockPanels();
  if WizardSilent and (PanelSessions <> '') then
  begin
    if ServiceCommand('service-reopen-panels ' + PanelSessions) <> '' then
      Log('Could not reopen the Ackwrap panel. Open it from the Start menu.');
  end;
  if Error <> '' then
  begin
    Log(Error);
    SuppressibleMsgBox(FmtMessage(CustomMessage('CleanupFailed'), [Error]), mbError, MB_OK, IDOK);
  end;
end;
