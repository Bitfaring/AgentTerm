; The installer of AgentTerm for Windows: for one user, with no administrator. Built by
; clients/windows/scripts/package.ps1, which says where the programs are; see docs/RELEASE.md.
;
; /DTrial makes one that shares no name, link or place with the user's own, to try it with.

#ifndef AppVersion
  #error AppVersion must be passed to ISCC with /DAppVersion=...
#endif
#ifndef Programs
  #error Programs must be passed to ISCC with /DPrograms=<the folder the programs were built into>
#endif

#ifdef Trial
  #define AppName "AgentTerm Trial"
  #define AppId "AgentTermTrial"
  #define Scheme "agentterm-trial"
  #define UserModelId "Bitfaring.AgentTermTrial"
#else
  #define AppName "AgentTerm"
  #define AppId "Bitfaring.AgentTerm"
  #define Scheme "agentterm"
  #define UserModelId "Bitfaring.AgentTerm"
#endif

[Setup]
AppId={#AppId}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion}
AppPublisher=Bitfaring
AppPublisherURL=https://github.com/Bitfaring/AgentTerm
AppSupportURL=https://github.com/Bitfaring/AgentTerm/issues
DefaultDirName={autopf}\{#AppName}
DisableProgramGroupPage=yes
DisableDirPage=auto
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.17763
OutputBaseFilename=AgentTerm-{#AppVersion}-windows-setup
SetupIconFile=..\..\clients\windows\app\app.ico
UninstallDisplayIcon={app}\AgentTerm.exe
LicenseFile=..\..\LICENSE
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
; What runs is dealt with below: the sessions go on in the host they are in.
CloseApplications=no
#ifdef Signed
SignTool=sign
SignedUninstaller=yes
#endif

[Files]
Source: "{#Programs}\AgentTerm.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Programs}\agenttermd.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Programs}\agenttermd-cli.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Programs}\ghostty-vt.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Programs}\conpty.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Programs}\OpenConsole.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\..\LICENSE"; DestDir: "{app}"; DestName: "LICENSE.txt"; Flags: ignoreversion
Source: "..\..\THIRD_PARTY_NOTICES.md"; DestDir: "{app}"; Flags: ignoreversion

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; Flags: unchecked

[Icons]
; Windows finds the app of a notification by this name.
Name: "{autoprograms}\{#AppName}"; Filename: "{app}\AgentTerm.exe"; AppUserModelID: "{#UserModelId}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\AgentTerm.exe"; AppUserModelID: "{#UserModelId}"; Tasks: desktopicon

[Registry]
; A pairing link opens the app.
Root: HKCU; Subkey: "Software\Classes\{#Scheme}"; ValueType: string; ValueData: "URL:{#AppName}"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\{#Scheme}"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\{#Scheme}\DefaultIcon"; ValueType: string; ValueData: "{app}\AgentTerm.exe,0"
Root: HKCU; Subkey: "Software\Classes\{#Scheme}\shell\open\command"; ValueType: string; ValueData: """{app}\AgentTerm.exe"" ""%1"""

[Run]
; By Explorer, and not by Setup: what Setup starts inherits its RedirectionGuard, and so would the
; host and all its sessions. Windows then lets them through no junction an administrator did not
; make, and Codex, for one, is installed behind such a one.
Filename: "{win}\explorer.exe"; Parameters: """{app}\AgentTerm.exe"""; Description: "Open {#AppName}"; Flags: nowait postinstall skipifsilent

[UninstallDelete]
Type: files; Name: "{app}\*.old"

[Code]
const
  WM_ENDSESSION = $0016;
  CloseApp = 1;
  LongestWait = 10000;
  Pause = 100;

function WindowClass(): String;
var
  Port: String;
begin
  Port := GetEnv('AGENTTERM_PORT');
  if Port = '' then Port := '7717';
  Result := 'AgentTermWindow-' + Port;
end;

// The window ends as it would when Windows does: the host and its sessions stay.
function CloseTheWindow(): Boolean;
var
  Found: HWND;
  Waited: Integer;
begin
  Found := FindWindowByClassName(WindowClass());
  if Found <> 0 then PostMessage(Found, WM_ENDSESSION, 1, CloseApp);
  Waited := 0;
  while (FindWindowByClassName(WindowClass()) <> 0) and (Waited < LongestWait) do
  begin
    Sleep(Pause);
    Waited := Waited + Pause;
  end;
  Result := FindWindowByClassName(WindowClass()) = 0;
end;

// A program that runs cannot be written over, but it can be called something else, and goes on.
function PutAside(Name: String): Boolean;
var
  Path: String;
  Number: Integer;
begin
  Path := ExpandConstant('{app}\') + Name;
  Result := True;
  if not FileExists(Path) or DeleteFile(Path) then Exit;
  Number := 1;
  while FileExists(Path + '.' + IntToStr(Number) + '.old') do Number := Number + 1;
  Result := RenameFile(Path, Path + '.' + IntToStr(Number) + '.old');
end;

procedure RemoveOld();
var
  Found: TFindRec;
begin
  if not FindFirst(ExpandConstant('{app}\*.old'), Found) then Exit;
  try
    repeat
      // Those of a host that still runs stay until the next time.
      DeleteFile(ExpandConstant('{app}\') + Found.Name);
    until not FindNext(Found);
  finally
    FindClose(Found);
  end;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Names: TArrayOfString;
  Index: Integer;
begin
  Result := '';
  if not CloseTheWindow() then
  begin
    Result := 'AgentTerm is still open. Quit it, then try again.';
    Exit;
  end;
  RemoveOld();
  Names := ['AgentTerm.exe', 'agenttermd.exe', 'agenttermd-cli.exe', 'ghostty-vt.dll', 'conpty.dll', 'OpenConsole.exe'];
  for Index := 0 to GetArrayLength(Names) - 1 do
    if not PutAside(Names[Index]) then
    begin
      Result := Names[Index] + ' is in use and could not be replaced. Quit AgentTerm, end its sessions, then try again.';
      Exit;
    end;
end;

function InitializeUninstall(): Boolean;
begin
  Result := UninstallSilent or (MsgBox('This ends the sessions that run in {#AppName} and takes its hooks out of your agents'' configuration. Go on?', mbConfirmation, MB_YESNO) = IDYES);
  if Result and not CloseTheWindow() then
  begin
    SuppressibleMsgBox('{#AppName} is still open. Quit it, then try again.', mbError, MB_OK, IDOK);
    Result := False;
  end;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Words: String;
  Status: Integer;
begin
  if CurUninstallStep <> usUninstall then Exit;
  // Its hooks go from the agents' own configuration, and what it told Windows. A silent one asks for
  // no administrator, whom only the firewall's rule needs.
  Words := 'uninstall';
  if UninstallSilent then Words := Words + ' --quiet';
  if not Exec(ExpandConstant('{app}\agenttermd-cli.exe'), Words, '', SW_HIDE, ewWaitUntilTerminated, Status) or (Status <> 0) then
    Log('Not everything outside its folder could be taken back: ' + IntToStr(Status));
end;
