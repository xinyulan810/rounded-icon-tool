<#
.SYNOPSIS
    圆角图标工具（GUI 拖放 + 命令行双模式）：把 .lnk / .url / .exe / .dll / .ico / .png 等
    的图标裁成圆角，生成多尺寸 ICO，并自动写回快捷方式图标。

.DESCRIPTION
    由 handle-stellarblade.ps1（剑星专用）改造为通用工具：
    - 双击 handle-rounded-icon-gui.bat 打开拖放窗口：把快捷方式 / exe / url / 图片拖进去即可
    - .lnk ：读取图标来源（IconLocation 或目标 exe/图片），圆角后写回 IconLocation
    - .url ：读取 IconFile= 作为源，圆角后写回（保留原编码与 BOM）
    - .exe / .dll：直接提取最大图标生成圆角 ICO/PNG（exe 本身不可改，日志会提示用法）
    - .ico / .png / .jpg / .bmp / .gif：直接圆角输出
    - 输出默认 %LOCALAPPDATA%\RoundedIcons\<源名>-rounded.ico

.PARAMETER Path
    命令行模式要处理的文件（可多个）。

.PARAMETER NoGui
    命令行模式：不弹窗口，只处理 -Path 指定的文件。

.PARAMETER RadiusRatio
    圆角半径占短边比例，0~0.5，默认 0.21。

.PARAMETER Sizes
    ICO 内包含的尺寸，默认 16,24,32,48,64,128,256。

.PARAMETER NoPng
    不生成 PNG。

.EXAMPLE
    # GUI 模式（双击 .bat 等价）
    .\handle-rounded-icon-gui.ps1

.EXAMPLE
    # 命令行处理一个快捷方式
    .\handle-rounded-icon-gui.ps1 -NoGui -Path "$env:USERPROFILE\Desktop\剑星.url"

.EXAMPLE
    # 命令行处理 exe，自定义圆角
    .\handle-rounded-icon-gui.ps1 -NoGui -Path 'app.exe' -RadiusRatio 0.3 -Sizes 32,48,256
#>
[CmdletBinding()]
param(
    [string[]]$Files,
    [switch]$NoGui,
    [ValidateRange(0, 0.5)]
    [double]$RadiusRatio = 0.21,
    # 字符串接收（-File 模式下逗号数组无法直接绑定 [int[]]），入口处解析
    [string]$Sizes = '',
    [switch]$NoPng
)

$ErrorActionPreference = 'Stop'

# 解析 Sizes："16,24,32" 或空 -> int[]（用新变量，避免 [string]$Sizes 类型约束把数组转回字符串）
$SizeArr = if ($Sizes) { @($Sizes -split ',' | ForEach-Object { [int]$_.Trim() }) }
           else { @(16, 24, 32, 48, 64, 128, 256) }

$cs = @'
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;

public static class IconUtil
{
    [DllImport("user32.dll", SetLastError = true)]
    private static extern IntPtr CreateIconFromResourceEx(IntPtr presbits, uint dwResSize, int fIcon, uint dwVer, int cxDesired, int cyDesired, uint flags);
    [DllImport("user32.dll")]
    private static extern bool DestroyIcon(IntPtr hIcon);
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    private static extern int SHDefExtractIconW(string pszIconFile, int iIndex, uint uFlags, out IntPtr phiconLarge, out IntPtr phiconSmall, uint nIconSize);
    [DllImport("user32.dll")]
    private static extern bool GetIconInfo(IntPtr hIcon, out ICONINFO piconinfo);
    [DllImport("gdi32.dll")]
    private static extern bool DeleteObject(IntPtr hObject);
    [StructLayout(LayoutKind.Sequential)]
    private struct ICONINFO
    {
        public bool fIcon;
        public int xHotspot;
        public int yHotspot;
        public IntPtr hbmMask;
        public IntPtr hbmColor;
    }

    public static Bitmap LoadLargestImage(string path)
    {
        byte[] head = new byte[8];
        using (var fs = new FileStream(path, FileMode.Open, FileAccess.Read))
        {
            if (fs.Read(head, 0, head.Length) < 8)
                throw new Exception("File too small: " + path);
        }
        // ICO: 00 00 01 00 / 00 00 02 00
        if (head[0] == 0x00 && head[1] == 0x00 && (head[2] == 0x01 || head[2] == 0x02))
            return LoadLargestFromIco(path);
        if (head[0] == 0x89 && head[1] == 0x50) return new Bitmap(path);              // PNG
        if (head[0] == 0xFF && head[1] == 0xD8) return new Bitmap(path);              // JPEG
        if (head[0] == 0x42 && head[1] == 0x4D) return new Bitmap(path);              // BMP
        if (head[0] == 0x47 && head[1] == 0x49 && head[2] == 0x46) return new Bitmap(path); // GIF
        if (head[0] == 0x4D && head[1] == 0x5A) return ExtractFromExe(path);          // EXE / DLL
        throw new Exception("Unsupported image format: " + path);
    }

    private static Bitmap ExtractFromExe(string path)
    {
        IntPtr large = IntPtr.Zero, small = IntPtr.Zero;
        try
        {
            int hr = SHDefExtractIconW(path, 0, 0, out large, out small, 256);
            if (hr == 0 && large != IntPtr.Zero)
            {
                using (Icon ic = (Icon)Icon.FromHandle(large).Clone())
                    return IconToArgbBitmap(ic);
            }
            using (Icon ic = Icon.ExtractAssociatedIcon(path))
                return ic == null ? null : IconToArgbBitmap(ic);
        }
        finally
        {
            if (large != IntPtr.Zero) DestroyIcon(large);
            if (small != IntPtr.Zero) DestroyIcon(small);
        }
    }

    // HICON → 带正确 alpha 的位图。
    // Icon.Save 序列化 1/4/8bpp 条目时会损坏调色板（变 VGA 默认），所以低色深走 ToBitmap（真实颜色）+ AND 掩码修正透明；
    // 24/32bpp 无调色板，Icon.Save 条目可靠，直接手动解析（32bpp 的 alpha 在 XOR 数据里）。
    private static Bitmap IconToArgbBitmap(Icon icon)
    {
        // 1) 24/32bpp：Icon.Save 中转可靠
        using (var ms = new MemoryStream())
        {
            icon.Save(ms);
            byte[] ico = ms.ToArray();
            if (ico.Length >= 22)
            {
                int len = BitConverter.ToInt32(ico, 14);
                int off = BitConverter.ToInt32(ico, 18);
                if (off >= 0 && len >= 40 && off + len <= ico.Length)
                {
                    short bpp = BitConverter.ToInt16(ico, off + 14);
                    bool isPng = ico[off] == 0x89 && ico[off + 1] == 0x50;
                    if (isPng || bpp == 32 || bpp == 24)
                    {
                        byte[] data = new byte[len];
                        Array.Copy(ico, off, data, 0, len);
                        if (isPng) { using (var ms2 = new MemoryStream(data)) return new Bitmap(ms2); }
                        return DecodeBmpIconData(data);
                    }
                }
            }
        }
        // 2) 低色深（1/4/8bpp）：ToBitmap 保留真实调色板颜色，用 AND 掩码修正透明
        using (Bitmap colored = icon.ToBitmap())
        {
            int w = colored.Width, h = colored.Height;
            var dst = new Bitmap(w, h, PixelFormat.Format32bppArgb);
            bool useMask = false;
            ICONINFO info;
            if (GetIconInfo(icon.Handle, out info))
            {
                try
                {
                    if (info.hbmMask != IntPtr.Zero)
                    {
                        using (Bitmap mask = Bitmap.FromHbitmap(info.hbmMask))
                        {
                            int mw = mask.Width;
                            int mh = Math.Min(mask.Height, h);   // AND 掩码在上半部分
                            for (int y = 0; y < mh && !useMask; y++)
                                for (int x = 0; x < mw; x++)
                                    if (mask.GetPixel(x, y).R == 255) { useMask = true; break; }
                            if (useMask)
                            {
                                var sd = colored.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
                                var dd = dst.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.WriteOnly, PixelFormat.Format32bppArgb);
                                try
                                {
                                    int len = sd.Stride * h;
                                    var sb = new byte[len];
                                    var db = new byte[len];
                                    Marshal.Copy(sd.Scan0, sb, 0, len);
                                    for (int y = 0; y < h; y++)
                                    {
                                        for (int x = 0; x < w; x++)
                                        {
                                            bool transparent = x < mw && y < mh && mask.GetPixel(x, y).R == 255;
                                            int i = y * sd.Stride + x * 4;
                                            db[i] = sb[i]; db[i + 1] = sb[i + 1]; db[i + 2] = sb[i + 2];
                                            db[i + 3] = transparent ? (byte)0 : (byte)255;
                                        }
                                    }
                                    Marshal.Copy(db, 0, dd.Scan0, len);
                                }
                                finally { colored.UnlockBits(sd); dst.UnlockBits(dd); }
                            }
                        }
                    }
                }
                finally { DeleteObject(info.hbmMask); DeleteObject(info.hbmColor); }
            }
            if (!useMask)   // 无透明位（或获取失败）→ 全不透明，颜色用 ToBitmap（强制 alpha=255，消除 ToBitmap 半透明伪影）
            {
                var sd = colored.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
                var dd = dst.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.WriteOnly, PixelFormat.Format32bppArgb);
                try
                {
                    int len = sd.Stride * h;
                    var sb = new byte[len];
                    var db = new byte[len];
                    Marshal.Copy(sd.Scan0, sb, 0, len);
                    for (int i = 0; i < len; i += 4)
                    {
                        db[i] = sb[i]; db[i + 1] = sb[i + 1]; db[i + 2] = sb[i + 2];
                        db[i + 3] = 255;
                    }
                    Marshal.Copy(db, 0, dd.Scan0, len);
                }
                finally { colored.UnlockBits(sd); dst.UnlockBits(dd); }
            }
            return dst;
        }
    }

    // 手动解析 ICO 的 BMP 条目（XOR 像素 + AND 掩码），正确还原透明区域；支持 1/4/8/24/32bpp
    private static Bitmap DecodeBmpIconData(byte[] data)
    {
        if (data.Length < 40) throw new Exception("Icon entry too small");
        int w = BitConverter.ToInt32(data, 4);
        int rawH = BitConverter.ToInt32(data, 8);
        short bpp = BitConverter.ToInt16(data, 14);
        int clrUsed = BitConverter.ToInt32(data, 32);
        if (w <= 0 || w > 2048 || rawH <= 0) throw new Exception("Bad icon size");
        if (bpp != 32 && bpp != 24 && bpp != 8 && bpp != 4 && bpp != 1) throw new Exception("Unsupported icon depth: " + bpp);

        int h = rawH / 2;
        int xorStride = ((w * bpp + 31) / 32) * 4;              // DIB 行按 4 字节对齐
        int palCount = (bpp <= 8) ? (clrUsed > 0 ? clrUsed : (1 << bpp)) : 0;
        int xorOff = 40 + palCount * 4;
        if (xorOff + xorStride * h > data.Length) h = rawH;     // 无 AND 掩码的变体
        int andStride = ((w + 31) / 32) * 4;
        int andOff = xorOff + xorStride * h;
        bool hasAnd = andOff + andStride * h <= data.Length;
        bool andAllZero = true;
        if (hasAnd)
            for (int i = 0; i < andStride * h && andAllZero; i++)
                if (data[andOff + i] != 0) andAllZero = false;
        var bmp = new Bitmap(w, h, PixelFormat.Format32bppArgb);
        var rect = new Rectangle(0, 0, w, h);
        var bd = bmp.LockBits(rect, ImageLockMode.WriteOnly, PixelFormat.Format32bppArgb);
        try
        {
            byte[] row = new byte[xorStride];
            for (int y = 0; y < h; y++)
            {
                int srcRow = h - 1 - y;                          // DIB 自底向上
                Array.Copy(data, xorOff + srcRow * xorStride, row, 0, xorStride);
                int andBase = hasAnd ? andOff + srcRow * andStride : 0;
                for (int x = 0; x < w; x++)
                {
                    byte b, g, r, a;
                    if (bpp == 32)
                    {
                        int i = x * 4;
                        b = row[i]; g = row[i + 1]; r = row[i + 2]; a = row[i + 3];
                    }
                    else if (bpp == 24)
                    {
                        int i = x * 3;
                        b = row[i]; g = row[i + 1]; r = row[i + 2]; a = 255;
                    }
                    else
                    {
                        int idx = GetPaletteIndex(row, x, bpp);
                        int pi = 40 + idx * 4;
                        b = data[pi]; g = data[pi + 1]; r = data[pi + 2];
                        a = 255;
                    }
                    if (hasAnd && !andAllZero && bpp != 32)
                    {
                        bool trans = ((data[andBase + x / 8] >> (7 - (x % 8))) & 1) == 1;
                        a = trans ? (byte)0 : (byte)255;
                    }
                    int dst = y * bd.Stride + x * 4;
                    Marshal.WriteByte(bd.Scan0, dst, b);
                    Marshal.WriteByte(bd.Scan0, dst + 1, g);
                    Marshal.WriteByte(bd.Scan0, dst + 2, r);
                    Marshal.WriteByte(bd.Scan0, dst + 3, a);
                }
            }
        }
        finally { bmp.UnlockBits(bd); }
        return bmp;
    }

    private static int GetPaletteIndex(byte[] row, int x, short bpp)
    {
        if (bpp == 8) return row[x];
        if (bpp == 4) return (row[x / 2] >> ((x % 2) == 0 ? 4 : 0)) & 0x0F;
        return (row[x / 8] >> (7 - (x % 8))) & 0x01;             // 1bpp，高位在前
    }

    private static Bitmap LoadLargestFromIco(string icoPath)
    {
        byte[] all = File.ReadAllBytes(icoPath);
        int count = all[4] | (all[5] << 8);
        int best = -1, bestSize = 0;
        for (int i = 0; i < count; i++)
        {
            int o = 6 + i * 16;
            int w = all[o]; if (w == 0) w = 256;
            if (w > bestSize) { bestSize = w; best = i; }
        }
        if (best < 0) throw new Exception("No entries in ICO");
        int bo = 6 + best * 16;
        int len = BitConverter.ToInt32(all, bo + 8);
        int off = BitConverter.ToInt32(all, bo + 12);
        byte[] data = new byte[len];
        Array.Copy(all, off, data, 0, len);

        // PNG embedded
        if (data.Length >= 8 && data[0] == 0x89 && data[1] == 0x50)
        {
            using (var ms = new MemoryStream(data))
                return new Bitmap(ms);
        }
        // Classic BMP icon data -> 手动解析（保留透明）
        return DecodeBmpIconData(data);
    }

    // 非方形图片居中裁成方形
    public static Bitmap CenterSquare(Bitmap src)
    {
        int side = Math.Min(src.Width, src.Height);
        var bmp = new Bitmap(side, side, PixelFormat.Format32bppArgb);
        using (var g = Graphics.FromImage(bmp))
        {
            g.Clear(Color.Transparent);
            g.InterpolationMode = InterpolationMode.HighQualityBicubic;
            g.PixelOffsetMode = PixelOffsetMode.HighQuality;
            int x = (src.Width - side) / 2;
            int y = (src.Height - side) / 2;
            g.DrawImage(src, new Rectangle(0, 0, side, side), new Rectangle(x, y, side, side), GraphicsUnit.Pixel);
        }
        return bmp;
    }

    private static GraphicsPath RoundedPath(float x, float y, float w, float h, float r)
    {
        var p = new GraphicsPath();
        float d = r * 2;
        p.AddArc(x, y, d, d, 180, 90);
        p.AddArc(x + w - d, y, d, d, 270, 90);
        p.AddArc(x + w - d, y + h - d, d, d, 0, 90);
        p.AddArc(x, y + h - d, d, d, 90, 90);
        p.CloseFigure();
        return p;
    }

    private static Bitmap MakeRounded(Bitmap src, int radius)
    {
        int w = src.Width, h = src.Height;
        var dst = new Bitmap(w, h, PixelFormat.Format32bppArgb);
        using (var mask = new Bitmap(w, h, PixelFormat.Format32bppArgb))
        {
            using (var gm = Graphics.FromImage(mask))
            {
                gm.Clear(Color.Transparent);
                gm.SmoothingMode = SmoothingMode.AntiAlias;
                using (var path = RoundedPath(0, 0, w, h, radius))
                using (var brush = new SolidBrush(Color.White))
                    gm.FillPath(brush, path);
            }
            var rect = new Rectangle(0, 0, w, h);
            var sd = src.LockBits(rect, ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
            var md = mask.LockBits(rect, ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
            var dd = dst.LockBits(rect, ImageLockMode.WriteOnly, PixelFormat.Format32bppArgb);
            try
            {
                int len = sd.Stride * h;
                var sb = new byte[len];
                var mb = new byte[len];
                var db = new byte[len];
                Marshal.Copy(sd.Scan0, sb, 0, len);
                Marshal.Copy(md.Scan0, mb, 0, len);
                for (int i = 0; i < len; i += 4)
                {
                    db[i] = sb[i];
                    db[i + 1] = sb[i + 1];
                    db[i + 2] = sb[i + 2];
                    // 圆角蒙版 alpha × 源 alpha 合成：圆角外透明，圆角内保留源图标的镂空/形状透明
                    db[i + 3] = (byte)(mb[i + 3] * sb[i + 3] / 255);
                }
                Marshal.Copy(db, 0, dd.Scan0, len);
            }
            finally
            {
                src.UnlockBits(sd);
                mask.UnlockBits(md);
                dst.UnlockBits(dd);
            }
        }
        return dst;
    }

    private static Bitmap Resize(Bitmap src, int size)
    {
        var bmp = new Bitmap(size, size, PixelFormat.Format32bppArgb);
        using (var g = Graphics.FromImage(bmp))
        {
            g.Clear(Color.Transparent);
            g.InterpolationMode = InterpolationMode.HighQualityBicubic;
            g.SmoothingMode = SmoothingMode.HighQuality;
            g.PixelOffsetMode = PixelOffsetMode.HighQuality;
            g.DrawImage(src, 0, 0, size, size);
        }
        return bmp;
    }

    private static byte[] ToIcoBmp(Bitmap bmp)
    {
        int w = bmp.Width, h = bmp.Height;
        int xorStride = w * 4;
        int andStride = ((w + 31) / 32) * 4;
        byte[] data = new byte[40 + xorStride * h + andStride * h];
        BitConverter.GetBytes((int)40).CopyTo(data, 0);
        BitConverter.GetBytes((int)w).CopyTo(data, 4);
        BitConverter.GetBytes((int)(h * 2)).CopyTo(data, 8);
        BitConverter.GetBytes((short)1).CopyTo(data, 12);
        BitConverter.GetBytes((short)32).CopyTo(data, 14);
        var rect = new Rectangle(0, 0, w, h);
        var bd = bmp.LockBits(rect, ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
        try
        {
            byte[] row = new byte[xorStride];
            for (int y = 0; y < h; y++)
            {
                Marshal.Copy(bd.Scan0 + y * bd.Stride, row, 0, xorStride);
                Array.Copy(row, 0, data, 40 + (h - 1 - y) * xorStride, xorStride);
            }
        }
        finally { bmp.UnlockBits(bd); }
        return data;
    }

    public static void MakeRoundedPng(string srcPath, string dstPath, int radius)
    {
        using (var src = new Bitmap(srcPath))
        using (var rounded = MakeRounded(src, radius))
            rounded.Save(dstPath, ImageFormat.Png);
    }

    public static void MakeIco(string srcPath, string dstPath, int radius, int[] sizes)
    {
        using (var src = new Bitmap(srcPath))
        using (var rounded = MakeRounded(src, radius))
        {
            var datas = new System.Collections.Generic.Dictionary<int, byte[]>();
            foreach (int s in sizes)
                using (var resized = Resize(rounded, s))
                    datas[s] = ToIcoBmp(resized);

            using (var fs = new FileStream(dstPath, FileMode.Create))
            using (var bw = new BinaryWriter(fs))
            {
                bw.Write((ushort)0);
                bw.Write((ushort)1);
                bw.Write((ushort)datas.Count);
                uint offset = (uint)(6 + 16 * datas.Count);
                foreach (int s in sizes)
                {
                    byte dim = (byte)(s >= 256 ? 0 : s);
                    bw.Write(dim);
                    bw.Write(dim);
                    bw.Write((byte)0);
                    bw.Write((byte)0);
                    bw.Write((ushort)1);
                    bw.Write((ushort)32);
                    bw.Write((uint)datas[s].Length);
                    bw.Write((uint)offset);
                    offset += (uint)datas[s].Length;
                }
                foreach (int s in sizes)
                    bw.Write(datas[s]);
            }
        }
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    private static extern void SHChangeNotify(int wEventId, uint uFlags, IntPtr dwItem1, IntPtr dwItem2);

    // 通知 Shell 文件/目录图标已变化，让资源管理器立即刷新显示（解决写回后桌面图标不更新的缓存问题）
    public static void NotifyShellIconChanged(string path)
    {
        IntPtr p = Marshal.StringToHGlobalUni(path);
        try { SHChangeNotify(0x00002000, 0x1005, p, IntPtr.Zero); }        // SHCNE_UPDATEITEM, SHCNF_PATHW|FLUSH
        finally { Marshal.FreeHGlobal(p); }
        string dir = Path.GetDirectoryName(path);
        if (!string.IsNullOrEmpty(dir))
        {
            IntPtr d = Marshal.StringToHGlobalUni(dir);
            try { SHChangeNotify(0x00001000, 0x1005, d, IntPtr.Zero); }    // SHCNE_UPDATEDIR
            finally { Marshal.FreeHGlobal(d); }
        }
        SHChangeNotify(0x08000000, 0x0000, IntPtr.Zero, IntPtr.Zero);      // SHCNE_ASSOCCHANGED
    }
}
'@

function Initialize-IconUtil {
    if ('IconUtil' -as [type]) { return }
    $refs = @('System.Drawing')
    if ($PSVersionTable.PSEdition -eq 'Core') {
        try {
            Add-Type -AssemblyName System.Drawing.Common -ErrorAction Stop
            $refs = @('System.Drawing.Common')
        } catch {
            throw '当前宿主无法加载 System.Drawing（pwsh 7 需 Windows Desktop Runtime）。建议用 Windows PowerShell 5.1 运行，双击 .bat 启动即可。'
        }
    }
    Add-Type -TypeDefinition $cs -ReferencedAssemblies $refs
}

# ---------- .url 读取：解析 IconFile= 并保留编码 ----------
function Read-UrlFile {
    param([string]$UrlPath)
    $bytes = [IO.File]::ReadAllBytes($UrlPath)
    $enc = $null; $bom = $false
    if ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) { $enc = [Text.Encoding]::Unicode; $bom = $true }
    elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF) { $enc = [Text.Encoding]::BigEndianUnicode; $bom = $true }
    elseif ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { $enc = [Text.Encoding]::UTF8; $bom = $true }
    else { $enc = [Text.Encoding]::Default }

    $text = $enc.GetString($bytes)
    # 若带 BOM，跳过 BOM 字节，避免 \uFEFF 残留在文本中（写回时再补一份）
    if ($bom) {
        $skip = $enc.GetPreamble().Length
        if ($skip -gt 0 -and $bytes.Length -ge $skip) {
            $text = $enc.GetString($bytes, $skip, $bytes.Length - $skip)
        }
    }
    $iconFile = $null
    if ($text -match '(?im)^\s*IconFile\s*=\s*(.+?)\s*$') {
        $iconFile = $Matches[1].Trim('"', "'")
        $iconFile = $iconFile -replace ',\s*\d+\s*$', ''
    }
    # 无 BOM 且默认编码没解析出 IconFile：兜底试 UTF-8 / ANSI
    if (-not $bom -and -not $iconFile) {
        $t2 = [Text.Encoding]::UTF8.GetString($bytes)
        if ($t2 -match '(?im)^\s*IconFile\s*=\s*(.+?)\s*$') {
            $enc = [Text.Encoding]::UTF8; $text = $t2
            $iconFile = $Matches[1].Trim('"', "'") -replace ',\s*\d+\s*$', ''
        }
    }
    if (-not $iconFile) {
        try {
            $ansi = [Text.Encoding]::GetEncoding([int][Globalization.CultureInfo]::CurrentCulture.TextInfo.ANSICodePage)
            $t2 = $ansi.GetString($bytes)
            if ($t2 -match '(?im)^\s*IconFile\s*=\s*(.+?)\s*$') {
                $enc = $ansi; $text = $t2
                $iconFile = $Matches[1].Trim('"', "'") -replace ',\s*\d+\s*$', ''
            }
        } catch { }
    }
    return @{ Text = $text; Encoding = $enc; HasBom = $bom; IconFile = $iconFile }
}

# ---------- .url 写回：替换 IconFile=/IconIndex=，保留原编码 ----------
function Write-UrlFile {
    param([string]$UrlPath, [string]$Text, [Text.Encoding]$Encoding, [bool]$HasBom, [string]$NewIcon)
    if ($Text -match '(?im)^\s*IconFile\s*=.*$') {
        $Text = [regex]::Replace($Text, '(?im)^\s*IconFile\s*=.*$', "IconFile=$NewIcon")
    } else {
        $Text = $Text.TrimEnd("`r`n".ToCharArray()) + "`r`nIconFile=$NewIcon`r`n"
    }
    if ($Text -match '(?im)^\s*IconIndex\s*=.*$') {
        $Text = [regex]::Replace($Text, '(?im)^\s*IconIndex\s*=.*$', 'IconIndex=0')
    } else {
        $Text = $Text.TrimEnd("`r`n".ToCharArray()) + "`r`nIconIndex=0`r`n"
    }
    $outBytes = $Encoding.GetBytes($Text)
    if ($HasBom) {
        $preamble = $Encoding.GetPreamble()
        $all = New-Object byte[] ($preamble.Length + $outBytes.Length)
        [Array]::Copy($preamble, 0, $all, 0, $preamble.Length)
        [Array]::Copy($outBytes, 0, $all, $preamble.Length, $outBytes.Length)
        $outBytes = $all
    }
    [IO.File]::WriteAllBytes($UrlPath, $outBytes)
}

# ---------- .lnk 解析：IconLocation 优先，否则用目标 exe/图片 ----------
function Resolve-LnkSource {
    param([string]$LnkPath)
    $shell = New-Object -ComObject WScript.Shell
    $sc = $shell.CreateShortcut($LnkPath)
    $iconSource = $null
    $iconLoc = [string]$sc.IconLocation
    if ($iconLoc -and $iconLoc.Trim() -ne '' -and $iconLoc -notmatch '^,\s*\d*\s*$') {
        $iconSource = ($iconLoc -split ',')[0].Trim()
    } else {
        $t = [string]$sc.TargetPath
        if ($t) { $iconSource = $t }
    }
    return @{ Shortcut = $sc; IconSource = $iconSource; TargetPath = $sc.TargetPath }
}

# ---------- 核心：加载 -> 居中裁方 -> 圆角 -> 多尺寸 ICO(+PNG) ----------
function ConvertTo-RoundedIcon {
    param([string]$SourcePath, [double]$Ratio, [int[]]$Sizes, [switch]$NoPng)

    # 源本身就是本工具生成的圆角 ICO/PNG（RoundedIcons 目录内）→ 直接复用，避免重复处理套娃
    $icoDirLocal = Join-Path $env:LOCALAPPDATA 'RoundedIcons'
    $srcDir = Split-Path -Parent $SourcePath
    $srcLeaf = Split-Path -Leaf $SourcePath
    if ($srcDir -eq $icoDirLocal -and $srcLeaf -match '^.+?-rounded\.(ico|png)$') {
        $reuseIco = if ($srcLeaf -match '\.ico$') { $SourcePath }
                    else { Join-Path $icoDirLocal ([IO.Path]::GetFileNameWithoutExtension($srcLeaf) + '.ico') }
        if (Test-Path -LiteralPath $reuseIco) {
            return @{ IcoOut = $reuseIco; PngOut = $null; Size = 0; Radius = 0; AlreadyRounded = $true; OriginalOut = $null }
        }
    }

    $bmp = [IconUtil]::LoadLargestImage($SourcePath)
    if ($null -eq $bmp) { throw "无法加载图片: $SourcePath" }

    # 备份原始图标到 RoundedIcons 目录（ico 源直接复制原件，其他保存提取出的原始位图为 PNG）
    $name = [IO.Path]::GetFileNameWithoutExtension($SourcePath)
    $icoDir = Join-Path $env:LOCALAPPDATA 'RoundedIcons'
    if (-not (Test-Path -LiteralPath $icoDir)) { New-Item -ItemType Directory -Path $icoDir -Force | Out-Null }
    $originalOut = $null
    try {
        if ($SourcePath -match '\.ico$') {
            $originalOut = Join-Path $icoDir "$name-original.ico"
            Copy-Item -LiteralPath $SourcePath -Destination $originalOut -Force
        } else {
            $originalOut = Join-Path $icoDir "$name-original.png"
            $bmp.Save($originalOut, [System.Drawing.Imaging.ImageFormat]::Png)
        }
    } catch { $originalOut = $null }   # 备份失败不影响主流程

    $sq = $null
    try { $sq = [IconUtil]::CenterSquare($bmp) } finally { $bmp.Dispose() }
    $side = $sq.Width
    $radius = [int][math]::Round($side * $Ratio)
    $tmpPng = Join-Path $env:TEMP ("rounded-" + [guid]::NewGuid().ToString('N') + ".png")
    try { $sq.Save($tmpPng, [System.Drawing.Imaging.ImageFormat]::Png) } finally { $sq.Dispose() }

    $icoOut = Join-Path $icoDir "$name-rounded.ico"
    [IconUtil]::MakeIco($tmpPng, $icoOut, $radius, $Sizes)

    $pngOut = $null
    if (-not $NoPng) {
        $pngOut = Join-Path $icoDir "$name-rounded.png"
        [IconUtil]::MakeRoundedPng($tmpPng, $pngOut, $radius)
    }
    Remove-Item -LiteralPath $tmpPng -Force -ErrorAction SilentlyContinue
    return @{ IcoOut = $icoOut; PngOut = $pngOut; Size = $side; Radius = $radius; AlreadyRounded = $false; OriginalOut = $originalOut }
}

# ---------- 提权重试：以管理员身份重跑本脚本处理该文件 ----------
function Invoke-RetryElevated {
    param([string]$File, [double]$Ratio, [int[]]$Sizes, [switch]$NoPng)
    $argList = "-NoProfile -ExecutionPolicy Bypass -STA -File `"$script:ScriptPath`" -NoGui -Files `"$File`" -RadiusRatio $Ratio -Sizes $($Sizes -join ',')"
    if ($NoPng) { $argList += ' -NoPng' }
    try {
        $p = Start-Process powershell.exe -Verb RunAs -ArgumentList $argList -Wait -PassThru
        return ($p.ExitCode -eq 0)
    } catch {
        return $false
    }
}

# ---------- 写回快捷方式后刷新 Shell 图标缓存，让桌面/资源管理器立即显示新图标 ----------
function Update-ShellIcon {
    param([string]$Path)
    [IconUtil]::NotifyShellIconChanged($Path)
    $ie4 = Join-Path $env:WINDIR 'System32\ie4uinit.exe'
    if (Test-Path -LiteralPath $ie4) {
        try { Start-Process $ie4 -ArgumentList '-show' -WindowStyle Hidden -Wait | Out-Null } catch { }
    }
}

# ---------- 按文件类型分发处理 ----------
function Invoke-RoundOne {
    param([string]$File, [double]$Ratio, [int[]]$Sizes, [switch]$NoPng)
    if (-not (Test-Path -LiteralPath $File)) { throw "文件不存在: $File" }
    $ext = [IO.Path]::GetExtension($File).ToLowerInvariant()
    switch ($ext) {
        '.lnk' {
            $lnk = Resolve-LnkSource -LnkPath $File
            if (-not $lnk.IconSource -or -not (Test-Path -LiteralPath $lnk.IconSource)) {
                throw "无法从快捷方式解析图标来源（IconLocation 为空且目标不可提取图标）: $File"
            }
            $res = ConvertTo-RoundedIcon -SourcePath $lnk.IconSource -Ratio $Ratio -Sizes $Sizes -NoPng:$NoPng
            $elevated = $false
            try {
                $lnk.Shortcut.IconLocation = "$($res.IcoOut),0"
                $lnk.Shortcut.Save()
                Update-ShellIcon -Path $File
            } catch {
                # 权限不足（如公共桌面），弹 UAC 提权重试
                $elevated = Invoke-RetryElevated -File $File -Ratio $Ratio -Sizes $Sizes -NoPng:$NoPng
                if (-not $elevated) { throw "无法保存快捷方式（权限不足或已取消提权）: $File" }
            }
            $verb = if ($res.AlreadyRounded) { '已是圆角图标，直接复用' } else { '已把快捷方式图标改为圆角' }
            $via = if ($elevated) { '（管理员权限）' } else { '' }
            $origLine = if ($res.OriginalOut) { "`r`n  原图标备份: $($res.OriginalOut)" } else { '' }
            "${verb}: $File $via`r`n  源图标: $($lnk.IconSource)`r`n  新图标: $($res.IcoOut)$origLine`r`n  已刷新图标缓存"
        }
        '.url' {
            $u = Read-UrlFile -UrlPath $File
            if (-not $u.IconFile -or -not (Test-Path -LiteralPath $u.IconFile)) {
                throw "该 .url 没有有效的 IconFile=，无法提取图标: $File"
            }
            $res = ConvertTo-RoundedIcon -SourcePath $u.IconFile -Ratio $Ratio -Sizes $Sizes -NoPng:$NoPng
            $elevated = $false
            try {
                Write-UrlFile -UrlPath $File -Text $u.Text -Encoding $u.Encoding -HasBom $u.HasBom -NewIcon $res.IcoOut
                Update-ShellIcon -Path $File
            } catch {
                $elevated = Invoke-RetryElevated -File $File -Ratio $Ratio -Sizes $Sizes -NoPng:$NoPng
                if (-not $elevated) { throw "无法写入 .url（权限不足或已取消提权）: $File" }
            }
            $verb = if ($res.AlreadyRounded) { '已是圆角图标，直接复用' } else { '已把 .url 图标改为圆角' }
            $via = if ($elevated) { '（管理员权限）' } else { '' }
            $origLine = if ($res.OriginalOut) { "`r`n  原图标备份: $($res.OriginalOut)" } else { '' }
            "${verb}: $File $via`r`n  源图标: $($u.IconFile)`r`n  新图标: $($res.IcoOut)$origLine`r`n  已刷新图标缓存"
        }
        { $ext -in '.exe', '.dll' } {
            $res = ConvertTo-RoundedIcon -SourcePath $File -Ratio $Ratio -Sizes $Sizes -NoPng:$NoPng
            $origLine = if ($res.OriginalOut) { "`r`n  原图标备份: $($res.OriginalOut)" } else { '' }
            "已从 exe/dll 生成圆角图标: $($res.IcoOut)$origLine`r`n  用法：右键快捷方式 → 属性 → 更改图标 → 浏览选择该 ICO"
        }
        default {
            if ($ext -in '.ico', '.png', '.jpg', '.jpeg', '.bmp', '.gif') {
                $res = ConvertTo-RoundedIcon -SourcePath $File -Ratio $Ratio -Sizes $Sizes -NoPng:$NoPng
                $origLine = if ($res.OriginalOut) { "`r`n  原图标备份: $($res.OriginalOut)" } else { '' }
                "已生成圆角图标: $($res.IcoOut)$origLine"
            } else {
                throw "不支持的文件类型: $ext"
            }
        }
    }
}

# ---------- GUI ----------
function Start-Gui {
    try { Add-Type -AssemblyName System.Windows.Forms } catch {
        throw 'GUI 需要 Windows PowerShell 5.1（双击 handle-rounded-icon-gui.bat 启动），当前宿主不支持 System.Windows.Forms。'
    }
    Add-Type -AssemblyName System.Drawing

    $script:form = New-Object System.Windows.Forms.Form
    $script:form.Text = '圆角图标工具'
    $script:form.Size = New-Object System.Drawing.Size(540, 600)
    $script:form.StartPosition = 'CenterScreen'
    $script:form.FormBorderStyle = 'FixedSingle'
    $script:form.MaximizeBox = $false

    # 拖放区
    $script:drop = New-Object System.Windows.Forms.Panel
    $script:drop.BorderStyle = 'FixedSingle'
    $script:drop.BackColor = 'WhiteSmoke'
    $script:drop.Location = New-Object System.Drawing.Point(12, 12)
    $script:drop.Size = New-Object System.Drawing.Size(500, 120)
    $script:drop.AllowDrop = $true
    $hint = New-Object System.Windows.Forms.Label
    $hint.Text = "把 .lnk / .url / .exe / .dll / .ico / .png 拖到这里`r`n自动提取图标 → 圆角 → 写回快捷方式"
    $hint.TextAlign = 'MiddleCenter'
    $hint.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 10)
    $hint.Dock = 'Fill'
    $script:drop.Controls.Add($hint)

    # 圆角比例
    $ratioLabel = New-Object System.Windows.Forms.Label
    $ratioLabel.Text = "圆角比例: $([math]::Round($RadiusRatio, 2))"
    $ratioLabel.Location = New-Object System.Drawing.Point(230, 142)
    $ratioLabel.Size = New-Object System.Drawing.Size(120, 23)
    $script:bar = New-Object System.Windows.Forms.TrackBar
    $script:bar.Minimum = 0
    $script:bar.Maximum = 50
    $script:bar.TickFrequency = 5
    $script:bar.Value = [int][math]::Round($RadiusRatio * 100)
    $script:bar.Location = New-Object System.Drawing.Point(12, 132)
    $script:bar.Size = New-Object System.Drawing.Size(210, 45)
    $script:bar.Add_Scroll({
        $ratioLabel.Text = "圆角比例: $([math]::Round($script:bar.Value / 100.0, 2))"
    })

    # PNG 勾选 + 打开目录按钮
    $script:chkPng = New-Object System.Windows.Forms.CheckBox
    $script:chkPng.Text = '同时生成 PNG'
    $script:chkPng.Checked = (-not $NoPng)
    $script:chkPng.Location = New-Object System.Drawing.Point(14, 180)
    $script:chkPng.Size = New-Object System.Drawing.Size(130, 24)
    $btnOpen = New-Object System.Windows.Forms.Button
    $btnOpen.Text = '打开图标目录'
    $btnOpen.Location = New-Object System.Drawing.Point(150, 178)
    $btnOpen.Size = New-Object System.Drawing.Size(120, 28)
    $btnOpen.Add_Click({ Start-Process explorer.exe (Join-Path $env:LOCALAPPDATA 'RoundedIcons') })

    # 日志
    $script:log = New-Object System.Windows.Forms.RichTextBox
    $script:log.ReadOnly = $true
    $script:log.BackColor = 'White'
    $script:log.Location = New-Object System.Drawing.Point(12, 215)
    $script:log.Size = New-Object System.Drawing.Size(500, 330)
    $script:log.Font = New-Object System.Drawing.Font('Consolas', 9)

    # 事件
    $script:drop.Add_DragEnter({
        if ($_.Data.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)) {
            $_.Effect = [System.Windows.Forms.DragDropEffects]::Copy
        } else {
            $_.Effect = [System.Windows.Forms.DragDropEffects]::None
        }
    })
    $script:drop.Add_DragDrop({
        $files = $_.Data.GetData([System.Windows.Forms.DataFormats]::FileDrop)
        foreach ($f in $files) {
            try {
                $msg = Invoke-RoundOne -File $f -Ratio ($script:bar.Value / 100.0) -Sizes $SizeArr -NoPng:(-not $script:chkPng.Checked)
                $script:log.AppendText("OK  $f`r`n$msg`r`n`r`n")
            } catch {
                $script:log.AppendText("FAIL  $f`r`n     $($_.Exception.Message)`r`n`r`n")
            }
        }
        $script:log.SelectionStart = $script:log.TextLength
        $script:log.ScrollToCaret()
    })

    $script:form.Controls.Add($script:drop)
    $script:form.Controls.Add($script:bar)
    $script:form.Controls.Add($ratioLabel)
    $script:form.Controls.Add($script:chkPng)
    $script:form.Controls.Add($btnOpen)
    $script:form.Controls.Add($script:log)

    # GUI 冒烟测试：2 秒后自动关闭
    if ($env:ROUND_GUI_TEST) {
        $t = New-Object System.Windows.Forms.Timer
        $t.Interval = 2000
        $t.Add_Tick({ $script:form.Close() })
        $t.Start()
    }
    [System.Windows.Forms.Application]::Run($script:form)
}

# ---------- 入口 ----------
$script:ScriptPath = $MyInvocation.MyCommand.Path
Initialize-IconUtil

if ($NoGui) {
    if (-not $Files) { throw 'CLI 模式需要 -Path 指定文件，例如: -NoGui -Path xxx.url' }
    $ok = 0; $fail = 0
    foreach ($f in $Files) {
        try {
            $msg = Invoke-RoundOne -File $f -Ratio $RadiusRatio -Sizes $SizeArr -NoPng:$NoPng
            Write-Host "[OK] $f" -ForegroundColor Green
            Write-Host "     $($msg -replace "`r`n", "`r`n     ")"
            $ok++
        } catch {
            Write-Host "[FAIL] $f : $($_.Exception.Message)" -ForegroundColor Red
            $fail++
        }
    }
    Write-Host "完成：$ok 成功，$fail 失败。图标目录: $(Join-Path $env:LOCALAPPDATA 'RoundedIcons')"
    if ($fail -gt 0) { exit 1 }
} else {
    if ($Files) {
        foreach ($f in $Files) {
            try { $null = Invoke-RoundOne -File $f -Ratio $RadiusRatio -Sizes $SizeArr -NoPng:$NoPng }
            catch { Write-Warning "$f : $($_.Exception.Message)" }
        }
    }
    Start-Gui
}
