# build-icon.ps1 —— 为 RoundedIconTool.exe 生成程序图标（圆角方形渐变底 + 照片/图像符号）
# 产出：
#   assets\RoundedIconTool.png   256x256 源主图（可作预览/备用）
#   assets\RoundedIconTool.ico   多尺寸（16/24/32/48/64/128/256）程序图标，供 csc /win32icon 嵌入
# 仅用系统自带 System.Drawing（.NET Framework，PowerShell 5.1 直接可用）
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$assets = Join-Path $root 'assets'
if (-not (Test-Path $assets)) { New-Item -ItemType Directory -Path $assets | Out-Null }

# ---------- 工具：圆角矩形路径 ----------
function New-RoundedRectPath([float]$x, [float]$y, [float]$w, [float]$h, [float]$r) {
    $p = [System.Drawing.Drawing2D.GraphicsPath]::new()
    $d = $r * 2
    $p.AddArc($x, $y, $d, $d, 180, 90)
    $p.AddArc($x + $w - $d, $y, $d, $d, 270, 90)
    $p.AddArc($x + $w - $d, $y + $h - $d, $d, $d, 0, 90)
    $p.AddArc($x, $y + $h - $d, $d, $d, 90, 90)
    $p.CloseFigure()
    return , $p
}

# ---------- 工具：高质量缩放为方形 32bpp ----------
function Get-Scaled([System.Drawing.Bitmap]$src, [int]$s) {
    $b = [System.Drawing.Bitmap]::new($s, $s, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $gg = [System.Drawing.Graphics]::FromImage($b)
    $gg.Clear([System.Drawing.Color]::Transparent)
    $gg.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
    $gg.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $gg.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
    $gg.DrawImage($src, 0, 0, $s, $s)
    $gg.Dispose()
    return , $b
}

# ---------- 工具：32bpp 位图 -> ICO 的单个 BMP DIB 条目（BITMAPINFOHEADER + XOR 像素 + AND 掩码） ----------
function Convert-BmpToIconBmp([System.Drawing.Bitmap]$bmp) {
    $w = $bmp.Width; $h = $bmp.Height
    $xorStride = $w * 4
    $andStride = ([int][math]::Ceiling($w / 32.0)) * 4
    $data = New-Object byte[] (40 + $xorStride * $h + $andStride * $h)
    [BitConverter]::GetBytes([int]40).CopyTo($data, 0)             # biSize
    [BitConverter]::GetBytes([int]$w).CopyTo($data, 4)             # biWidth
    [BitConverter]::GetBytes([int]($h * 2)).CopyTo($data, 8)       # biHeight = 2*h（含 AND 掩码）
    [BitConverter]::GetBytes([int16]1).CopyTo($data, 12)           # biPlanes
    [BitConverter]::GetBytes([int16]32).CopyTo($data, 14)          # biBitCount
    # biCompression/biSizeImage/biXPelsPerMeter/biYPelsPerMeter/biClrUsed/biClrImportant 均为 0
    $rect = [System.Drawing.Rectangle]::new(0, 0, $w, $h)
    $bd = $bmp.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    try {
        $row = New-Object byte[] $xorStride
        for ($y = 0; $y -lt $h; $y++) {
            $srcPtr = [IntPtr]($bd.Scan0.ToInt64() + $y * $bd.Stride)
            [System.Runtime.InteropServices.Marshal]::Copy($srcPtr, $row, 0, $xorStride)
            [Array]::Copy($row, 0, $data, 40 + ($h - 1 - $y) * $xorStride, $xorStride)
        }
    }
    finally { $bmp.UnlockBits($bd) }
    return , $data
}

# ---------- 画 256x256 主图 ----------
$size = 256
$bmp = [System.Drawing.Bitmap]::new($size, $size, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
$g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
$g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
$g.Clear([System.Drawing.Color]::Transparent)

# 1) 背景：圆角方形 + 对角渐变（蓝 -> 青）
$bgPath = New-RoundedRectPath 0 0 $size $size 56
$bgBrush = [System.Drawing.Drawing2D.LinearGradientBrush]::new(
    [System.Drawing.Point]::new(0, 0),
    [System.Drawing.Point]::new($size, $size),
    [System.Drawing.Color]::FromArgb(255, 40, 96, 240),
    [System.Drawing.Color]::FromArgb(255, 0, 186, 214))
$g.FillPath($bgBrush, $bgPath)

# 2) 中央白色相框（照片/图像符号底）
$framePath = New-RoundedRectPath 62 76 132 104 20
$white = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(255, 255, 255, 255))
$g.FillPath($white, $framePath)

# 3) 两座山（前置深绿、后置亮绿）—— 底边贴住白框底
$m1 = [System.Drawing.PointF[]]@(
    [System.Drawing.PointF]::new(62, 180),
    [System.Drawing.PointF]::new(94, 118),
    [System.Drawing.PointF]::new(150, 180))
$g.FillPolygon([System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(255, 11, 145, 95)), $m1)

$m2 = [System.Drawing.PointF[]]@(
    [System.Drawing.PointF]::new(108, 180),
    [System.Drawing.PointF]::new(152, 96),
    [System.Drawing.PointF]::new(194, 180))
$g.FillPolygon([System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(255, 34, 184, 116)), $m2)

# 4) 太阳（右上角）
$g.FillEllipse([System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(255, 255, 165, 31)), 138, 84, 26, 26)

$g.Dispose()

# 预览/源图 PNG
$pngOut = Join-Path $assets 'RoundedIconTool.png'
$bmp.Save($pngOut, [System.Drawing.Imaging.ImageFormat]::Png)
Write-Host "PNG -> $pngOut ($((Get-Item $pngOut).Length) bytes)"

# ---------- 打包多尺寸 ICO ----------
$sizes = @(16, 24, 32, 48, 64, 128, 256)
$datas = @{}
foreach ($s in $sizes) {
    $scaled = Get-Scaled $bmp $s
    $datas[$s] = Convert-BmpToIconBmp $scaled
    $scaled.Dispose()
}
$bmp.Dispose()

$icoOut = Join-Path $assets 'RoundedIconTool.ico'
$ms = [System.IO.MemoryStream]::new()
$bw = [System.IO.BinaryWriter]::new($ms)
try {
    $bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]$sizes.Count)
    $offset = 6 + 16 * $sizes.Count
    foreach ($s in $sizes) {
        $dim = if ($s -ge 256) { 0 } else { $s }
        $bw.Write([byte]$dim); $bw.Write([byte]$dim)
        $bw.Write([byte]0); $bw.Write([byte]0)
        $bw.Write([uint16]1); $bw.Write([uint16]32)
        $bw.Write([uint32]$datas[$s].Length)
        $bw.Write([uint32]$offset)
        $offset += $datas[$s].Length
    }
    foreach ($s in $sizes) { $bw.Write($datas[$s]) }
    $bw.Flush()
    [System.IO.File]::WriteAllBytes($icoOut, $ms.ToArray())
}
finally { $bw.Dispose(); $ms.Dispose() }
Write-Host "ICO -> $icoOut ($((Get-Item $icoOut).Length) bytes)"
