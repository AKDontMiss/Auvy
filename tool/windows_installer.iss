; Auvy's Windows installer (Inno Setup 6). Built by tool\release_windows.ps1,
; which passes the version and the folders:
;
;   ISCC /DAppVersion=1.4.2 /DSourceDir=<release folder> /DOutputDir=<out> tool\windows_installer.iss
;
; Per-user: no administrator rights, installed into the same folder as
; tool\install_windows.ps1 uses. Uninstalling removes the program and its
; shortcuts, then asks whether to remove the library, sign-in and settings in
; %APPDATA%\Auvy too (No keeps them, so a reinstall picks up where it left off).
;
; The wizard images in windows\installer are drawn from the app icon (the
; iPhone's 1024 px icon for the tall one, the Windows icon for the small one),
; one file per display scale; Setup picks the closest.

#ifndef AppVersion
  #define AppVersion "0.0.0"
#endif
#ifndef SourceDir
  #define SourceDir "..\build\windows\x64\runner\Release"
#endif
#ifndef OutputDir
  #define OutputDir "..\build\release"
#endif

[Setup]
; Never change AppId: Windows recognises an installed Auvy, for updates and
; uninstalling, by it.
AppId={{6895C1D2-3812-4519-84EB-6A3A3BCE8A21}
AppName=Auvy
AppVersion={#AppVersion}
AppVerName=Auvy {#AppVersion}
AppPublisher=Auvy
AppPublisherURL=https://github.com/AKDontMiss/Auvy
AppSupportURL=https://github.com/AKDontMiss/Auvy
; In-app updates pull signed installers from Releases.
AppUpdatesURL=https://github.com/AKDontMiss/Auvy/releases
VersionInfoVersion={#AppVersion}
VersionInfoProductName=Auvy
VersionInfoProductVersion={#AppVersion}
VersionInfoCompany=Auvy
VersionInfoCopyright=Copyright (C) Auvy
VersionInfoDescription=Auvy installer
DefaultDirName={localappdata}\Programs\Auvy
DisableDirPage=yes
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
OutputDir={#OutputDir}
OutputBaseFilename=Auvy-Setup-{#AppVersion}
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\auvy.exe
UninstallDisplayName=Auvy
; Light or dark, as Windows is set.
WizardStyle=modern dynamic
WizardImageFile=..\windows\installer\wizard-164.png,..\windows\installer\wizard-205.png,..\windows\installer\wizard-246.png,..\windows\installer\wizard-328.png,..\windows\installer\wizard-410.png
WizardSmallImageFile=..\windows\installer\wizard-small-58.png,..\windows\installer\wizard-small-73.png,..\windows\installer\wizard-small-87.png,..\windows\installer\wizard-small-116.png,..\windows\installer\wizard-small-145.png
; Standard lzma2 without ultra64/solid packing avoids aggressive static AV
; heuristics on unsigned Inno Setup stubs while keeping download size small.
Compression=lzma2
SolidCompression=no
; A running Auvy is asked to quit before anything is replaced or removed (see
; AuvyIsClosed below), so it quits the normal way rather than being stopped
; mid-write. This is the backstop for an older Auvy that holds its files
; without the mutex: Windows closes it for the update. Never restarted until
; the listener chooses to on the last page.
CloseApplications=yes
RestartApplications=no

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[InstallDelete]
; Clean up the retired dev PowerShell installer if a prior dev install left it
; in the app folder (prevents duplicate Settings entries and AV script flags).
Type: files; Name: "{app}\install_windows.ps1"

[Files]
; The release folder as built, without the linker's leftovers (they record the
; build machine's paths and are never loaded).
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs; Excludes: "*.lib,*.exp,*.pdb,*.ilk"

[Icons]
; The app ID matches the one auvy.exe declares (windows\runner\main.cpp):
; Windows names the app in its media panel from the shortcut carrying it.
Name: "{autoprograms}\Auvy"; Filename: "{app}\auvy.exe"; AppUserModelID: "Auvy.Desktop"
Name: "{autodesktop}\Auvy"; Filename: "{app}\auvy.exe"; AppUserModelID: "Auvy.Desktop"; Tasks: desktopicon

[Registry]
; Per-user OS music-player registration (no admin rights needed; fully removed on uninstall):
;  - AppUserModelId: keeps Auvy's name & icon in Windows Media Flyout / Action Center
;    even if Start Menu shortcuts are moved or removed.
;  - RegisteredApplications + Capabilities: exposes Auvy in Windows Settings → Default apps.
;  - auvy:// URL protocol & Applications\auvy.exe: integrates Auvy with shell links.
Root: HKCU; Subkey: "Software\Classes\AppUserModelId\Auvy.Desktop"; ValueType: string; ValueName: "DisplayName"; ValueData: "Auvy"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\AppUserModelId\Auvy.Desktop"; ValueType: string; ValueName: "IconUri"; ValueData: "{app}\auvy.exe"
Root: HKCU; Subkey: "Software\Classes\Applications\auvy.exe"; ValueType: string; ValueName: "FriendlyAppName"; ValueData: "Auvy"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\Applications\auvy.exe\DefaultIcon"; ValueType: string; ValueData: "{app}\auvy.exe,0"
Root: HKCU; Subkey: "Software\Classes\Applications\auvy.exe\shell\open\command"; ValueType: string; ValueData: """{app}\auvy.exe"" ""%1"""
Root: HKCU; Subkey: "Software\Classes\Auvy.URL"; ValueType: string; ValueData: "URL:Auvy Music Link"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\Auvy.URL"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\Auvy.URL\DefaultIcon"; ValueType: string; ValueData: "{app}\auvy.exe,0"
Root: HKCU; Subkey: "Software\Classes\Auvy.URL\shell\open\command"; ValueType: string; ValueData: """{app}\auvy.exe"" ""%1"""
Root: HKCU; Subkey: "Software\Classes\auvy"; ValueType: string; ValueData: "URL:Auvy Music Link"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\auvy"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\auvy\DefaultIcon"; ValueType: string; ValueData: "{app}\auvy.exe,0"
Root: HKCU; Subkey: "Software\Classes\auvy\shell\open\command"; ValueType: string; ValueData: """{app}\auvy.exe"" ""%1"""
Root: HKCU; Subkey: "Software\Auvy\Capabilities"; ValueType: string; ValueName: "ApplicationName"; ValueData: "Auvy"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Auvy\Capabilities"; ValueType: string; ValueName: "ApplicationDescription"; ValueData: "Music, podcasts, radio and audiobooks."
Root: HKCU; Subkey: "Software\Auvy\Capabilities\URLAssociations"; ValueType: string; ValueName: "auvy"; ValueData: "Auvy.URL"
Root: HKCU; Subkey: "Software\RegisteredApplications"; ValueType: string; ValueName: "Auvy"; ValueData: "Software\Auvy\Capabilities"; Flags: uninsdeletevalue

[Run]
Filename: "{app}\auvy.exe"; Description: "{cm:LaunchProgram,Auvy}"; Flags: nowait postinstall skipifsilent
; Used by Auvy's automatic in-place updater (/SILENT /RESTARTAUVY) to relaunch
; automatically with zero wizard prompts once files are replaced. Omit
; `postinstall` so silent runs always execute it unconditionally.
Filename: "{app}\auvy.exe"; Flags: nowait; Check: WantsSilentRestart

[Code]
const
  // The WebView2 runtime's registry key; signing in shows YouTube Music in it.
  WebView2Key = 'Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}';
  // Held by a running Auvy for its whole life (windows\runner\main.cpp).
  AuvyMutex = 'Local\Auvy.Desktop.Instance';

function FindWindowW(lpClassName, lpWindowName: String): HWND;
  external 'FindWindowW@user32.dll stdcall';
function RegisterWindowMessageW(lpString: String): Cardinal;
  external 'RegisterWindowMessageW@user32.dll stdcall';

// Closing Auvy's window only hides it in the notification area, so a running
// Auvy is asked to quit instead (windows\runner\app_messages.h) and given
// twenty seconds to: its window goes at once, but the process can take
// several seconds more to shut its engine and libraries down.
// True once no Auvy runs.
function AskAuvyToQuit(): Boolean;
var
  Wnd: HWND;
  I: Integer;
begin
  Result := not CheckForMutexes(AuvyMutex);
  if Result then Exit;
  Wnd := FindWindowW('FLUTTER_RUNNER_WIN32_WINDOW', 'Auvy');
  if Wnd <> 0 then
    PostMessage(Wnd, RegisterWindowMessageW('Auvy.Desktop.Quit'), 0, 0);
  for I := 1 to 80 do
  begin
    Sleep(250);
    if not CheckForMutexes(AuvyMutex) then
    begin
      Result := True;
      Exit;
    end;
  end;
end;

// An Auvy too old to know the message, or one that is stuck, is left to the
// listener to quit.
function AuvyIsClosed(): Boolean;
begin
  Result := True;
  while not AskAuvyToQuit() do
    if SuppressibleMsgBox('Auvy is still running and could not be closed.' + #13#10#13#10 +
                          'Quit it from its icon in the notification area (right-click it, then Quit Auvy), then choose Retry.',
                          mbError, MB_RETRYCANCEL, IDCANCEL) = IDCANCEL then
    begin
      Result := False;
      Exit;
    end;
end;

function WantsSilentRestart(): Boolean;
begin
  Result := WizardSilent() and (Pos('/RESTARTAUVY', UpperCase(GetCmdTail())) > 0);
end;

function InitializeSetup(): Boolean;
begin
  Result := AuvyIsClosed();
end;

function InitializeUninstall(): Boolean;
begin
  Result := AuvyIsClosed();
end;

function WebView2Installed(): Boolean;
var
  Version: String;
begin
  Result :=
    (RegQueryStringValue(HKLM, 'SOFTWARE\WOW6432Node\' + WebView2Key, 'pv', Version) and (Version <> '') and (Version <> '0.0.0.0')) or
    (RegQueryStringValue(HKLM, 'SOFTWARE\' + WebView2Key, 'pv', Version) and (Version <> '') and (Version <> '0.0.0.0')) or
    (RegQueryStringValue(HKCU, 'Software\' + WebView2Key, 'pv', Version) and (Version <> '') and (Version <> '0.0.0.0'));
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  Code: Integer;
begin
  // Remove any legacy dev-script Uninstall\Auvy registry key so Windows
  // Settings never shows a duplicate Auvy entry beside Inno Setup's own key.
  if CurStep = ssInstall then
    RegDeleteKeyIncludingSubkeys(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Uninstall\Auvy');
  // Windows 11 includes WebView2, as do most up-to-date Windows 10 PCs. Without
  // it Auvy plays nothing, because signing in cannot open.
  if (CurStep = ssPostInstall) and (not WebView2Installed()) and (not WizardSilent()) then
  begin
    if MsgBox('Signing in to Auvy needs Microsoft Edge WebView2, which this PC does not have yet.' + #13#10#13#10 +
              'Open Microsoft''s download page for it now?', mbConfirmation, MB_YESNO) = IDYES then
      ShellExec('open', 'https://developer.microsoft.com/microsoft-edge/webview2/', '', '', SW_SHOWNORMAL, ewNoWait, Code);
  end;
end;

// What Auvy keeps on this PC besides the program: the library, settings and
// sign-in (the sign-in window's profile and the encrypted key file) in Roaming,
// the audio cache and crash reports in Local, and two temporary caches. Never
// Music\Auvy or Downloads\Auvy: those are the listener's own files. Never the
// rest of %LOCALAPPDATA%\Auvy: only Auvy\Auvy and crashes there are the app's.
procedure RemoveAuvyData();
begin
  DelTree(ExpandConstant('{userappdata}\Auvy\Auvy'), True, True, True);
  RemoveDir(ExpandConstant('{userappdata}\Auvy'));
  DelTree(ExpandConstant('{localappdata}\Auvy\Auvy'), True, True, True);
  DelTree(ExpandConstant('{localappdata}\Auvy\crashes'), True, True, True);
  DeleteFile(ExpandConstant('{localappdata}\Auvy\hangs.log'));
  RemoveDir(ExpandConstant('{localappdata}\Auvy'));
  DelTree(ExpandConstant('{%TEMP}\auvy-tracks'), True, True, True);
  DelTree(ExpandConstant('{%TEMP}\auvyImageCache'), True, True, True);
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  // Asked once the program is gone, and never in a silent uninstall. No (the
  // default) keeps everything, so a reinstall picks up where it left off; on a
  // shared or passed-on PC, Yes leaves no sign-in behind.
  if (CurUninstallStep = usPostUninstall) and (not UninstallSilent()) then
  begin
    if MsgBox('Also remove your Auvy data from this PC?' + #13#10#13#10 +
              'This signs Auvy out on this PC and deletes the library, settings and cached songs it keeps here. ' +
              'Songs you downloaded to Music\Auvy and backups you saved are kept. ' +
              'Without cloud backup, a library deleted here cannot be brought back.' + #13#10#13#10 +
              'Choose No to keep everything for a reinstall.',
              mbConfirmation, MB_YESNO or MB_DEFBUTTON2) = IDYES then
      RemoveAuvyData();
  end;
end;
