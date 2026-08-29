# RoundedIconTool 圆角图标工具

Windows 圆角图标工具。把 `.lnk / .url / .exe / .dll / .ico / .png` 拖进来，自动提取图标 → 居中裁方 → 圆角化 → 生成多尺寸 ICO/PNG，并写回快捷方式。

纯 C#（.NET Framework 4.x），用系统自带编译器产出，**零外部依赖**。

![icon](assets/RoundedIconTool.png)

## 功能
- GUI 拖放窗口，把文件拖上去即处理
- CLI 模式，适合批量/脚本
- 支持 `.lnk`、`.url`、`.exe`、`.dll`、`.ico`、`.png`、`.jpg`、`.bmp`、`.gif`
- 多尺寸 ICO（16/24/32/48/64/128/256）+ 可选 PNG
- 写回 `.lnk` 的 `IconLocation` / `.url` 的 `IconFile`，并自动刷新 Shell 图标缓存
- 自动备份原图标，重复处理自动复用生成结果

## 使用
### GUI
双击 `RoundedIconTool.exe`，或运行 `handle-rounded-icon-gui.bat`，把文件拖到窗口即可。

### CLI
```
RoundedIconTool.exe -NoGui -Files xxx.url [-RadiusRatio 0.21] [-Sizes 16,24,32,48,64,128,256] [-NoPng]
```

参数：
- `-Files <path...>` 指定文件
- `-RadiusRatio <0~0.5>` 圆角比例，默认 `0.21`
- `-Sizes <a,b,c>` 生成尺寸，默认 `16,24,32,48,64,128,256`
- `-NoPng` 不生成 PNG

生成的圆角图标在 `%LocalAppData%\RoundedIcons`，文件名为 `原名-rounded.ico` / `原名-rounded.png`，原图标备份为 `原名-original.*`。

## 构建
```
# 生成程序图标（assets\RoundedIconTool.ico）
powershell -ExecutionPolicy Bypass -File build-icon.ps1

# 编译 RoundedIconTool.exe（用到 assets\RoundedIconTool.ico）
powershell -ExecutionPolicy Bypass -File build.ps1
```

`build.ps1` 调用系统自带的 `csc.exe`（`C:\Windows\Microsoft.NET\Framework64\v4.0.30319\`），产物零依赖，Windows 10/11 可直接运行。

## 源码
- `src/RoundedIconTool.cs` — 工具主体
- `handle-rounded-icon-gui.ps1` — 原 PowerShell 实现（GUI 拖放入口）
- `build-icon.ps1` — 生成程序图标
- `build.ps1` — 编译脚本
