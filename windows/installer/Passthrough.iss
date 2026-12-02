; Passthrough for Windows: the downloadable installer (Inno Setup 6).
;
; Wraps the self-contained folder scripts/build-windows.ps1 builds, and does what `scripts/windows.ps1 install`,
; `update` and `remove` do, through the same elevated verbs of Passthrough.Service.exe:
;
; - The build goes into %LOCALAPPDATA%\Programs\Passthrough\app, a folder only this account can change, with no
;   administrator prompt. It is the same kind of folder scripts/windows.ps1 builds into, and for the same reason: the
;   elevated --install / --update copy it into Program Files, so whoever can change it could run code as administrator.
; - Remote access (the background service) is optional on a first install: `--install`, behind one administrator
;   prompt. An install that already has it runs `--update` from the new build, so the service and the tray app move
;   together. Like scripts/windows.ps1, both run only from an administrator account: on a standard account the
;   administrator who approved the prompt would be the account set up, so there the tray app's own Turn on (Settings >
;   Remote access) does it instead, which tells setup who asked.
; - The screen (Remote Desktop) is set up afterwards from Settings > Remote access > Screen, as the README says.
; - Uninstalling quits the tray app, asks whether to remove Remote access too (`--remove`, every account's), and
;   keeps this account's settings and pairings in %LOCALAPPDATA%\Passthrough.
;
; Built by .github/workflows/release.yml:
;   iscc /DAppVersion=1.2.3 /DBuildDir=<build folder> /DOutputDir=<folder> windows\installer\Passthrough.iss
; Signing is optional: add /DSignToolName=passthrough "/Spassthrough=signtool sign ... $f" to sign the installer and
; its uninstaller (the files inside are signed by build-windows.ps1 before files.json is written).

#ifndef AppVersion
  #define AppVersion "0.0.0"
#endif
#ifndef BuildDir
  #define BuildDir "..\artifacts\Passthrough"
#endif
#ifndef OutputDir
  #define OutputDir "..\artifacts\installer"
#endif

[Setup]
AppId={{021323D1-3047-4985-B73D-5929D45A693F}
AppName=Passthrough
AppVersion={#AppVersion}
AppVerName=Passthrough {#AppVersion}
AppPublisher=Passthrough
#ifdef AppUrl
AppPublisherURL={#AppUrl}
AppSupportURL={#AppUrl}
AppUpdatesURL={#AppUrl}/releases
#endif
; Per account, without an administrator: Remote access asks for one itself, only when it's wanted.
PrivilegesRequired=lowest
DefaultDirName={userpf}\Passthrough
; Not a folder of your choosing: setup runs the service's exe from here as administrator, so it must be one only this
; account can change (a second drive such as D:\ lets every account change it).
DisableDirPage=yes
; /DIR= on the command line and an earlier install's folder could still change it: PrepareToInstall refuses any other.
UsePreviousAppDir=no
DisableProgramGroupPage=yes
ArchitecturesAllowed=x64
ArchitecturesInstallIn64BitMode=x64
; Windows 10 1809, Remote access's floor.
MinVersion=10.0.17763
OutputDir={#OutputDir}
OutputBaseFilename=Passthrough-{#AppVersion}-Setup
SetupIconFile=..\src\Passthrough.App\Assets\app.ico
UninstallDisplayIcon={app}\app\Passthrough.exe
UninstallDisplayName=Passthrough
LicenseFile=..\..\LICENSE
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
; A tray app running from {app} is closed before its files are replaced (one running from Program Files is quit by
; QuitTray below, as scripts/windows.ps1 does).
CloseApplications=yes
RestartApplications=no
#ifdef SignToolName
SignTool={#SignToolName}
SignedUninstaller=yes
#endif

[Tasks]
Name: remoteaccess; Description: "Use this PC's shell from your phones (Remote access: a background service, behind one administrator prompt)"; Check: OfferRemoteAccess
Name: startatlogin; Description: "Start Passthrough when I sign in"

[InstallDelete]
; The previous build goes first, so nothing of it lingers beside the new one.
Type: filesandordirs; Name: "{app}\app"

[Files]
Source: "{#BuildDir}\*"; DestDir: "{app}\app"; Flags: ignoreversion recursesubdirs createallsubdirs

[UninstallDelete]
Type: files; Name: "{userprograms}\Passthrough.lnk"

[Run]
Filename: "{code:TrayExe}"; Parameters: "{code:TrayParameters}"; Description: "Open Passthrough"; Flags: postinstall nowait skipifsilent runasoriginaluser

[Code]
const
  RunKey = 'Software\Microsoft\Windows\CurrentVersion\Run';
  RunValue = 'Passthrough';
  StateKey = 'SOFTWARE\Passthrough';
  SetupLog = 'C:\ProgramData\Passthrough\logs\setup.log';

var
  AdminAccount: Integer; { 0: not checked yet, 1: an administrator account, 2: not }
  Notes: String;

{ The service's exe at the path that never changes; with --launch it starts the installed tray app. }
function Launcher(): String;
begin
  Result := ExpandConstant('{commonpf64}\Passthrough\Passthrough.Service.exe');
end;

function BuildFile(Name: String): String;
begin
  Result := ExpandConstant('{app}\app\') + Name;
end;

function ShortcutPath(): String;
begin
  Result := ExpandConstant('{userprograms}\Passthrough.lnk');
end;

{ What scripts/windows.ps1's Get-Installed reads: setup's key, and the launcher it installed. }
function RemoteAccessInstalled(): Boolean;
begin
  Result := RegKeyExists(HKLM64, StateKey) and FileExists(Launcher());
end;

{ Whether this account is an administrator's, elevated or not (UAC filters the group, but it is still listed). }
function IsAdministratorAccount(): Boolean;
var
  Code: Integer;
begin
  if AdminAccount = 0 then
  begin
    if Exec(ExpandConstant('{cmd}'), '/c whoami /groups | findstr /c:"S-1-5-32-544" >nul', '', SW_HIDE, ewWaitUntilTerminated, Code) and (Code = 0) then
      AdminAccount := 1
    else
      AdminAccount := 2;
  end;
  Result := AdminAccount = 1;
end;

function OfferRemoteAccess(): Boolean;
begin
  Result := (not RemoteAccessInstalled()) and IsAdministratorAccount();
end;

procedure Note(Text: String);
begin
  Notes := Notes + #13#10#13#10 + Text;
  Log(Text);
end;

{ This session's tray apps only, as scripts/windows.ps1's Stop-Tray: asked to close, then ended. Phones' shells on
  this PC end with it. }
procedure QuitTray();
var
  Code: Integer;
begin
  Exec(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
    '-NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "$s = (Get-Process -Id $PID).SessionId; ' +
    '$t = @(Get-Process -Name Passthrough -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $s }); ' +
    'if ($t.Count -gt 0) { $t | ForEach-Object { [void]$_.CloseMainWindow() }; Start-Sleep -Seconds 3; ' +
    'Get-Process -Name Passthrough -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $s } | Stop-Process -Force -ErrorAction SilentlyContinue }"',
    '', SW_HIDE, ewWaitUntilTerminated, Code);
end;

{ One administrator prompt for an elevated verb. False when it was declined or failed; Code is the verb's exit code. }
function RunElevated(Exe, Params: String; var Code: Integer): Boolean;
begin
  Result := ShellExec('runas', Exe, Params, '', SW_HIDE, ewWaitUntilTerminated, Code) and (Code = 0);
end;

function TrayExe(Param: String): String;
begin
  if RemoteAccessInstalled() then Result := Launcher() else Result := BuildFile('Passthrough.exe');
end;

function TrayParameters(Param: String): String;
begin
  if RemoteAccessInstalled() then Result := '--launch' else Result := '';
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  { /DIR= can still name another folder. Setup runs the service's exe from it as administrator, so only the account's
    own Programs folder will do: any other (a second drive, a shared folder) may be changeable by other accounts. }
  if CompareText(RemoveBackslashUnlessRoot(ExpandConstant('{app}')),
    RemoveBackslashUnlessRoot(ExpandConstant('{userpf}\Passthrough'))) <> 0 then
  begin
    Result := 'Passthrough installs only into ' + ExpandConstant('{userpf}\Passthrough') + ', not ' +
      ExpandConstant('{app}') + ': setup runs programs from it as administrator, so it must be a folder only this account can change.';
    Exit;
  end;
  QuitTray();
  Result := '';
end;

procedure SetUpRemoteAccess();
var
  Code: Integer;
begin
  if RemoteAccessInstalled() then
  begin
    if not IsAdministratorAccount() then
      Note('Remote access''s background service still runs the earlier build: updating it needs an administrator account. ' +
        'Ask an administrator of this PC to run this installer from their account.')
    else
    begin
      WizardForm.StatusLabel.Caption := 'Updating Remote access''s background service...';
      if RunElevated(BuildFile('Passthrough.Service.exe'), '--update', Code) then
        Log('Remote access updated.')
      else
        Note('Remote access''s background service wasn''t updated (the administrator prompt was declined, or setup failed: ' +
          'see ' + SetupLog + '). Run this installer again to retry; phones keep their access meanwhile.');
    end;
  end
  else if WizardIsTaskSelected('remoteaccess') then
  begin
    WizardForm.StatusLabel.Caption := 'Setting up Remote access...';
    if RunElevated(BuildFile('Passthrough.Service.exe'), '--install', Code) then
      Note('Remote access is on. Plug each phone in once and pair it with the code shown in the tray''s flyout. ' +
        'To let a phone see the screen too, set it up in Settings > Remote access > Screen.')
    else
      Note('Remote access wasn''t turned on (the administrator prompt was declined, or setup failed: see ' + SetupLog + '). ' +
        'Turn it on later in Passthrough''s Settings > Remote access.');
  end
  else if not IsAdministratorAccount() then
    Note('To use this PC''s shell from your phones, turn on Remote access in Passthrough''s Settings > Remote access ' +
      '(an administrator approves it once).');
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep <> ssPostInstall then Exit;
  SetUpRemoteAccess();
  { The tray app follows the service: it is started again from the installed copy at the end. }
  if RemoteAccessInstalled() then QuitTray();

  { Remote access puts a Start menu entry for every account; without it, this account gets its own. }
  if RemoteAccessInstalled() then
    DeleteFile(ShortcutPath())
  else if not FileExists(ShortcutPath()) then
    CreateShellLink(ShortcutPath(), 'Passthrough', BuildFile('Passthrough.exe'), '', ExpandConstant('{app}\app'), '', 0, SW_SHOWNORMAL);

  { The same values the tray app's Start at login switch writes (Passthrough.Core StartAtLogin). }
  if WizardIsTaskSelected('startatlogin') then
  begin
    if RemoteAccessInstalled() then
      RegWriteStringValue(HKCU, RunKey, RunValue, '"' + Launcher() + '" --launch')
    else
      RegWriteStringValue(HKCU, RunKey, RunValue, '"' + BuildFile('Passthrough.exe') + '"');
  end
  else
    RegDeleteValue(HKCU, RunKey, RunValue);
end;

procedure CurPageChanged(CurPageID: Integer);
begin
  if (CurPageID = wpFinished) and (Notes <> '') then
    WizardForm.FinishedLabel.Caption := WizardForm.FinishedLabel.Caption + Notes;
end;

function InitializeUninstall(): Boolean;
begin
  QuitTray();
  Result := True;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Code: Integer;
  Value: String;
begin
  if CurUninstallStep <> usUninstall then Exit;
  if RemoteAccessInstalled() then
  begin
    if not IsAdministratorAccount() then
      SuppressibleMsgBox('Remote access stays set up on this PC: removing it needs an administrator account.', mbInformation, MB_OK, IDOK)
    else if UninstallSilent() or (MsgBox('Also remove Remote access from this PC? Every phone loses its access to this PC, ' +
      'for every account on it, and Remote Desktop goes back to how it was.', mbConfirmation, MB_YESNO) = IDYES) then
    begin
      if not RunElevated(Launcher(), '--remove', Code) then
        SuppressibleMsgBox('Remote access wasn''t fully removed (the administrator prompt was declined, or a step failed: see ' +
          SetupLog + '). Run "' + Launcher() + '" --remove from an administrator''s prompt to finish.', mbError, MB_OK, IDOK);
    end;
  end;

  { Start at login goes with this copy; while Remote access stays, an entry starting the installed copy stays too. }
  if RegQueryStringValue(HKCU, RunKey, RunValue, Value) then
    if (not RemoteAccessInstalled()) or (Pos(Lowercase(ExpandConstant('{app}')), Lowercase(Value)) > 0) then
      RegDeleteValue(HKCU, RunKey, RunValue);
end;
