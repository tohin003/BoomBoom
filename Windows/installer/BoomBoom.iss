; BoomBoom's installer, for one user, without administrator rights.
; ISCC /DSource=<published folder> /DOutput=<folder> BoomBoom.iss
#ifndef Source
  #define Source "..\publish"
#endif
#ifndef Output
  #define Output "..\out"
#endif

[Setup]
AppId={{6B1C7F0E-52D7-4C0B-9B2E-6E0B4F3B7A11}
AppName=BoomBoom
AppVersion=1.0
AppVerName=BoomBoom 1.0
VersionInfoVersion=1.0.0.1
PrivilegesRequired=lowest
DefaultDirName={autopf}\BoomBoom
DefaultGroupName=BoomBoom
DisableProgramGroupPage=yes
DisableDirPage=auto
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.17763
OutputDir={#Output}
OutputBaseFilename=BoomBoom-Setup
SetupIconFile=..\BoomBoom\Assets\BoomBoom.ico
UninstallDisplayIcon={app}\BoomBoom.exe
WizardStyle=modern
Compression=lzma2/max
SolidCompression=yes
CloseApplications=yes
RestartApplications=no

[Tasks]
Name: desktopicon; Description: "Put an icon on the desktop"; Flags: unchecked

[Files]
Source: "{#Source}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\BoomBoom"; Filename: "{app}\BoomBoom.exe"
Name: "{autodesktop}\BoomBoom"; Filename: "{app}\BoomBoom.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\BoomBoom.exe"; Description: "Open BoomBoom"; Flags: nowait postinstall skipifsilent

[Code]
const
  WebViewKey = 'Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}';
  WebViewAddress = 'https://go.microsoft.com/fwlink/p/?LinkId=2124703';

function HasWebView: Boolean;
var
  Version: String;
begin
  Result := (RegQueryStringValue(HKLM32, 'SOFTWARE\' + WebViewKey, 'pv', Version)
      or RegQueryStringValue(HKCU, 'Software\' + WebViewKey, 'pv', Version))
    and (Version <> '') and (Version <> '0.0.0.0');
end;

procedure CurStepChanged(Step: TSetupStep);
var
  Code: Integer;
begin
  if (Step <> ssPostInstall) or HasWebView then
    Exit;
  try
    DownloadTemporaryFile(WebViewAddress, 'MicrosoftEdgeWebview2Setup.exe', '', nil);
    Exec(ExpandConstant('{tmp}\MicrosoftEdgeWebview2Setup.exe'), '/silent /install', '', SW_HIDE, ewWaitUntilTerminated, Code);
  except
    Log('WebView2: ' + GetExceptionMessage);
  end;
  if not HasWebView then
    SuppressibleMsgBox('BoomBoom needs Microsoft''s WebView2, which could not be installed now. '
      + 'Connect to the internet and run this installer again.', mbInformation, MB_OK, IDOK);
end;

function InitializeUninstall: Boolean;
begin
  Result := True;
  while Result and CheckForMutexes('BoomBoomIsRunning') do
    Result := SuppressibleMsgBox('BoomBoom is open. Quit it with its icon by the clock, then choose OK.', mbInformation, MB_OKCANCEL, IDCANCEL) = IDOK;
end;

procedure CurUninstallStepChanged(Step: TUninstallStep);
var
  Data: String;
begin
  if Step <> usPostUninstall then
    Exit;
  Data := ExpandConstant('{localappdata}\BoomBoom');
  if DirExists(Data) and (SuppressibleMsgBox('Keep your downloads, playlists and settings for a later installation?',
      mbConfirmation, MB_YESNO, IDYES) = IDNO) then
    DelTree(Data, True, True, True);
end;
