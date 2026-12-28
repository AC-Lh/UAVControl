; HWM Agent 受控端安装器
; 由 scripts/build.ps1 -PackageConsole 调用 ISCC 编译；
; 向导页收集服务端地址 / 节点名 / 纳管令牌并写入 agent.env（agent 经 --env-file 读取）。
; 静默安装时向导页被跳过，改用命令行参数：/SERVER= /NAME= /TOKEN=

#define AppName "HWM Agent"
#define AppVersion "0.3.0"

[Setup]
AppId={{3F9E5B2D-8C4A-4D7B-B1E6-9A2C5D7F1B48}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion}
DefaultDirName={autopf}\HWM Agent
DefaultGroupName=HWM
UninstallDisplayName={#AppName}
UninstallDisplayIcon={app}\hwm-agent.exe
OutputDir=..\..\dist
OutputBaseFilename=hwm-agent-setup
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
DisableProgramGroupPage=yes
ArchitecturesInstallIn64BitMode=x64compatible
ArchitecturesAllowed=x64compatible
PrivilegesRequired=admin

[Languages]
Name: "chs"; MessagesFile: "compiler:Languages\ChineseSimplified.isl"

[Files]
Source: "..\..\bin\hwm-agent.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\..\bin\hwm-downlink.exe"; DestDir: "{app}"; Flags: ignoreversion
; 站点 CA 证书：Agent 校验服务端 TLS 证书必需（与服务端 certs\ca.crt 同源）
Source: "..\..\certs\ca.crt"; DestDir: "{app}\certs"; Flags: ignoreversion

[Registry]
; 开机自启：托盘常驻形态用 HKCU Run 键最稳（Agent 未实现 Windows 服务控制接口）
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; \
    ValueName: "HWM Agent"; \
    ValueData: """{app}\hwm-agent.exe"" --env-file ""{app}\agent.env"""; \
    Flags: uninsdeletevalue

[Run]
Filename: "{app}\hwm-agent.exe"; Parameters: "--env-file ""{app}\agent.env"""; \
    Description: "立即启动 HWM Agent（托盘常驻）"; Flags: nowait postinstall skipifsilent

[Code]
var
  AccessPage: TInputQueryWizardPage;

procedure InitializeWizard();
var
  DefaultName: String;
begin
  AccessPage := CreateInputQueryPage(wpSelectDir,
    'Agent 接入配置', '填写服务端地址与纳管令牌',
    '纳管令牌在管理端「节点纳管」页生成；留空令牌则安装后手动编辑 agent.env 再重启 Agent。');
  AccessPage.Add('服务端地址 (HWM_SERVER):', False);
  AccessPage.Add('节点名称 (HWM_AGENT_NAME):', False);
  AccessPage.Add('纳管令牌 (HWM_AGENT_TOKEN):', True);
  AccessPage.Values[0] := ExpandConstant('{param:SERVER|https://192.168.1.102:18443}');
  DefaultName := ExpandConstant('{param:NAME|}');
  if DefaultName = '' then
    DefaultName := ExpandConstant('{computername}');
  AccessPage.Values[1] := DefaultName;
  AccessPage.Values[2] := ExpandConstant('{param:TOKEN|}');
end;

function NextButtonClick(CurPageID: Integer): Boolean;
begin
  Result := True;
  if CurPageID = AccessPage.ID then begin
    if Trim(AccessPage.Values[0]) = '' then begin
      MsgBox('服务端地址不能为空。', mbError, MB_OK);
      Result := False;
    end;
  end;
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  EnvPath: String;
  EnvText: String;
begin
  if CurStep = ssPostInstall then begin
    EnvPath := ExpandConstant('{app}\agent.env');
    // 先删旧文件再写，重装/改配置时保证是全新内容而不是追加
    if FileExists(EnvPath) then
      DeleteFile(EnvPath);
    EnvText := '# HWM Agent 接入配置（由安装器生成，手工修改后重启 Agent 生效）' + #13#10 +
      'HWM_SERVER=' + Trim(AccessPage.Values[0]) + #13#10 +
      'HWM_AGENT_NAME=' + Trim(AccessPage.Values[1]) + #13#10 +
      'HWM_AGENT_TOKEN=' + Trim(AccessPage.Values[2]) + #13#10 +
      'HWM_CA_CERT=' + ExpandConstant('{app}\certs\ca.crt') + #13#10;
    SaveStringToFile(EnvPath, EnvText, False);
  end;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  ResultCode: Integer;
begin
  if CurUninstallStep = usUninstall then begin
    // 先结束托盘进程，避免 exe 被占用导致卸载残留
    Exec(ExpandConstant('{sys}\taskkill.exe'), '/f /im hwm-agent.exe', '',
         SW_HIDE, ewWaitUntilTerminated, ResultCode);
  end;
end;
