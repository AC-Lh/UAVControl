; HWM 管理端安装器（含内嵌服务端 sidecar 与自签证书）
; 由 scripts/build.ps1 -PackageConsole 在打包完成后调用 ISCC 编译；
; 输入内容来自 dist\console（windeployqt 产物 + hwm-server.exe + certs）。

#define AppName "HWM 管理端"
#define AppVersion "0.3.0"

[Setup]
AppId={{7A1C2D9E-4F3B-4E8A-9C5D-1B2F6E8A7C30}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion}
DefaultDirName={autopf}\HWM Console
DefaultGroupName=HWM
UninstallDisplayName={#AppName}
UninstallDisplayIcon={app}\hwm-console.exe
OutputDir=..\..\dist
OutputBaseFilename=hwm-console-setup
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
DisableProgramGroupPage=yes
ArchitecturesInstallIn64BitMode=x64compatible
ArchitecturesAllowed=x64compatible
PrivilegesRequired=admin

[Languages]
Name: "chs"; MessagesFile: "compiler:Languages\ChineseSimplified.isl"

[Tasks]
Name: "desktopicon"; Description: "创建桌面快捷方式(&D)"; GroupDescription: "附加图标："
Name: "startup"; Description: "开机自动启动（管理端随系统启动，内嵌服务端才能持续接收 Agent 上报）(&S)"; \
    GroupDescription: "附加图标："

[Files]
Source: "..\..\dist\console\*"; DestDir: "{app}"; Flags: recursesubdirs createallsubdirs ignoreversion

[Icons]
Name: "{group}\HWM 管理端"; Filename: "{app}\hwm-console.exe"; \
    Comment: "HWM 设备监控管理端（启动时自动拉起内嵌服务端）"
Name: "{group}\卸载 HWM 管理端"; Filename: "{uninstallexe}"
Name: "{autodesktop}\HWM 管理端"; Filename: "{app}\hwm-console.exe"; Tasks: desktopicon
Name: "{userstartup}\HWM 管理端"; Filename: "{app}\hwm-console.exe"; Tasks: startup

[Run]
Filename: "{app}\hwm-console.exe"; Description: "立即运行 HWM 管理端"; \
    Flags: nowait postinstall skipifsilent

[Code]
// 卸载完成后提示数据目录位置（有意不自动删除，避免误删历史监控数据与密钥）
procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep = usPostUninstall then
    MsgBox('管理端数据（数据库、server.env 密钥）保留在 %APPDATA%\HWM 目录下，' +
           '如不再需要请手动删除。', mbInformation, MB_OK);
end;
