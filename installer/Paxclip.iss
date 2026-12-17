; Paxclip Windows 安装包定义（Inno Setup 6.x）
; 由仓库根目录的 Package-Windows.ps1 调用，也可手动通过 ISCC 传入 /D 参数编译。

#ifndef MyAppVersion
  #define MyAppVersion "3.1.17"
#endif
#ifndef MyAppStage
  #define MyAppStage ".."
#endif
#ifndef MyOutputDir
  #define MyOutputDir "..\dist\windows"
#endif

#define MyAppName "Paxclip"
#define MyAppPublisher "ZhuRiver"
#define MyAppExeName "clipman.exe"

[Setup]
; AppId 是安装身份，升级与卸载依赖它，不要随版本改动。
AppId={{9E3C2B8A-6D1F-4E7B-A4C5-7F0D2E8B1A63}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppVerName={#MyAppName} {#MyAppVersion}
AppPublisher={#MyAppPublisher}
VersionInfoVersion={#MyAppVersion}
VersionInfoProductName={#MyAppName}
VersionInfoCompany={#MyAppPublisher}
; 应用把 Settings/Logs 数据存放在程序目录旁，安装到当前用户可写的目录，
; 既不要求管理员权限，也避免把用户数据写进 Program Files。
DefaultDirName={localappdata}\Programs\Paxclip
DefaultGroupName={#MyAppName}
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
OutputDir={#MyOutputDir}
OutputBaseFilename=Paxclip-Windows-Setup-{#MyAppVersion}-unsigned
SetupIconFile=..\Assets\brand\icons\paxclip.ico
UninstallDisplayIcon={app}\{#MyAppExeName}
UninstallDisplayName={#MyAppName}
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
CloseApplications=yes
AppMutex=Local\PaxclipPortableSingleInstance

[Languages]
Name: "chinesesimplified"; MessagesFile: "ChineseSimplified.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
Source: "{#MyAppStage}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#StringChange(MyAppName, '&', '&&')}}"; Flags: nowait postinstall skipifsilent

[Code]
procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if (CurUninstallStep = usPostUninstall) and DirExists(ExpandConstant('{app}\Settings')) then
  begin
    if ActiveLanguage = 'chinesesimplified' then
      MsgBox('卸载完成。您的剪贴板历史与设置保留在：' + #13#10 +
        ExpandConstant('{app}\Settings') + #13#10 +
        '如需彻底清除，请手动删除该文件夹。', mbInformation, MB_OK)
    else
      MsgBox('Uninstall complete. Your clipboard history and settings were kept in:' + #13#10 +
        ExpandConstant('{app}\Settings') + #13#10 +
        'Delete that folder manually if you want to remove them.', mbInformation, MB_OK);
  end;
end;