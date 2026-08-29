# RoundedIconTool 编译脚本：用系统 .NET Framework 的 csc.exe 编译（Windows 10/11 自带 4.x 运行时，产物零依赖）
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$src = Join-Path $root 'src\RoundedIconTool.cs'
$out = Join-Path $root 'RoundedIconTool.exe'
$csc = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'

if (-not (Test-Path $csc)) { throw "未找到 csc.exe: $csc" }

# 程序图标：用 build-icon.ps1 生成的 assets\RoundedIconTool.ico（若缺失请先运行 build-icon.ps1）
$icon = Join-Path $root 'assets\RoundedIconTool.ico'
if (-not (Test-Path $icon)) { throw "未找到图标资源，请先运行 build-icon.ps1: $icon" }

& $csc /nologo /target:winexe /platform:anycpu /optimize+ /codepage:65001 `
    /out:$out `
    /win32icon:$icon `
    /r:System.dll /r:System.Core.dll /r:System.Drawing.dll /r:System.Windows.Forms.dll /r:Microsoft.CSharp.dll `
    $src

if ($LASTEXITCODE -ne 0) { throw "编译失败 (exit $LASTEXITCODE)" }
Write-Host "OK -> $out ($((Get-Item $out).Length) bytes)"
