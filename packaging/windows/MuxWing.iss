[Setup]
; Keep this ID stable across releases. Never put program files in the profile directory.
AppId=com.bike.muxwing
AppName=MuxWing
AppVersion={#AppVersion}
VersionInfoVersion={#AppVersion}.0
AppPublisher=MuxWing
DefaultDirName={localappdata}\Programs\MuxWing
DisableDirPage=yes
DisableProgramGroupPage=yes
DisableReadyPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
; Match the shared single-instance mutex used by both current and older builds.
AppMutex=Local\BikeChatGPTSwitcher,Local\BikeMuxWingPreview
CloseApplications=no
RestartApplications=no
WizardStyle=modern
SetupIconFile=..\..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\MuxWing.exe
OutputDir=..\..\dist
OutputBaseFilename=MuxWing-Windows-x64-Setup
Compression=lzma2
SolidCompression=yes

[Languages]
Name: "zhcn"; MessagesFile: "{#ChineseMessages}"

[Messages]
WizardSelectTasks=MuxWing
SelectTasksDesc=安装 MuxWing
SelectTasksLabel2=将为当前用户安装 MuxWing，保留已有配置、密钥和聊天记录。
SetupAppRunningError=%1 仍在运行。请等任务完成后，右键单击系统托盘图标并选择“退出 MuxWing”，再点“确定”继续安装。
UninstallAppRunningError=%1 仍在运行。请先从系统托盘退出 MuxWing，再点“确定”继续卸载。

[Tasks]
Name: "desktopicon"; Description: "创建桌面快捷方式"; Flags: unchecked

[Files]
Source: "{#Payload}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{userprograms}\MuxWing"; Filename: "{app}\MuxWing.exe"
Name: "{userdesktop}\MuxWing"; Filename: "{app}\MuxWing.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\MuxWing.exe"; Description: "启动 MuxWing"; Flags: nowait postinstall skipifsilent

[Code]
const
  RunKey = 'Software\Microsoft\Windows\CurrentVersion\Run';

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Command: String;
begin
  if CurUninstallStep = usUninstall then
    if RegQueryStringValue(HKCU, RunKey, 'MuxWing', Command) then
      if CompareText(Command, '"' + ExpandConstant('{app}\MuxWing.exe') + '"') = 0 then
        RegDeleteValue(HKCU, RunKey, 'MuxWing');
end;
