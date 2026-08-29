// RoundedIconTool —— 圆角图标工具（C# 原生版，无 PowerShell 依赖）
// 由 handle-rounded-icon-gui.ps1 翻译而来，编译目标 .NET Framework 4.x（Windows 10/11 自带）
//
// 用法：
//   双击运行                  -> GUI 拖放窗口
//   RoundedIconTool.exe -NoGui -Files xxx.url [-RadiusRatio 0.21] [-Sizes 16,24,32,48,64,128,256] [-NoPng]
//   把文件拖到 exe 图标上      -> 先处理再开 GUI（等同 GUI 模式）
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Windows.Forms;
using System.Diagnostics;
using System.Threading;

namespace RoundedIconTool
{
    public static class IconUtil
    {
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
                var datas = new Dictionary<int, byte[]>();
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

    // ---------- 数据结构 ----------
    public class RoundedResult
    {
        public string IcoOut;
        public string PngOut;
        public int Size;
        public int Radius;
        public bool AlreadyRounded;
        public string OriginalOut;
    }

    public class LnkInfo
    {
        public dynamic Shortcut;
        public string IconSource;
        public string TargetPath;
    }

    public class UrlFileInfo
    {
        public string Text;
        public Encoding Encoding;
        public bool HasBom;
        public string IconFile;
    }

    internal static class Program
    {
        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool AttachConsole(int dwProcessId);
        [DllImport("kernel32.dll")]
        private static extern bool AllocConsole();
        [DllImport("kernel32.dll")]
        private static extern IntPtr GetStdHandle(int nStdHandle);

        private const string TOOL_NAME = "RoundedIconTool";

        // ---------- 入口 ----------
        [STAThread]
        private static int Main(string[] args)
        {
            try
            {
                return MainInner(args);
            }
            catch (Exception ex)
            {
                EnsureConsole();
                Console.WriteLine("错误: " + ex.Message);
                return 1;
            }
        }

        private static int MainInner(string[] args)
        {
            var files = new List<string>();
            bool noGui = false, noPng = false;
            double radiusRatio = 0.21;
            string sizes = "";

            for (int i = 0; i < args.Length; i++)
            {
                string a = args[i];
                string al = a.ToLowerInvariant();
                if (al == "-nogui") noGui = true;
                else if (al == "-nopng") noPng = true;
                else if (al == "-files" || al == "-path")
                {
                    for (i++; i < args.Length && !args[i].StartsWith("-"); i++) files.Add(args[i]);
                    i--;
                }
                else if (al == "-radiusratio")
                {
                    if (i + 1 < args.Length)
                    {
                        if (!double.TryParse(args[i + 1], NumberStyles.Float, CultureInfo.CurrentCulture, out radiusRatio))
                            double.TryParse(args[i + 1], NumberStyles.Float, CultureInfo.InvariantCulture, out radiusRatio);
                        i++;
                    }
                }
                else if (al == "-sizes")
                {
                    if (i + 1 < args.Length) { sizes = args[i + 1]; i++; }
                }
                else if (!a.StartsWith("-")) files.Add(a);
            }

            if (radiusRatio < 0) radiusRatio = 0;
            if (radiusRatio > 0.5) radiusRatio = 0.5;
            int[] sizeArr = ParseSizes(sizes);

            if (noGui)
            {
                EnsureConsole();
                if (files.Count == 0)
                {
                    Console.WriteLine("CLI 模式需要指定文件，例如: -NoGui -Files xxx.url");
                    return 2;
                }
                int ok = 0, fail = 0;
                foreach (string f in files)
                {
                    try
                    {
                        string msg = InvokeRoundOne(f, radiusRatio, sizeArr, noPng);
                        Console.WriteLine("[OK] " + f);
                        Console.WriteLine("     " + msg.Replace("\r\n", "\r\n     "));
                        ok++;
                    }
                    catch (Exception ex)
                    {
                        Console.WriteLine("[FAIL] " + f + " : " + ex.Message);
                        fail++;
                    }
                }
                Console.WriteLine("完成：" + ok + " 成功，" + fail + " 失败。图标目录: " + IcoDir());
                return fail > 0 ? 1 : 0;
            }
            else
            {
                // GUI 模式：先处理拖到 exe 上的文件，再开窗口
                foreach (string f in files)
                {
                    try { InvokeRoundOne(f, radiusRatio, sizeArr, noPng); }
                    catch (Exception ex)
                    {
                        MessageBox.Show(f + "\r\n" + ex.Message, TOOL_NAME + " - 处理失败",
                            MessageBoxButtons.OK, MessageBoxIcon.Warning);
                    }
                }
                StartGui(radiusRatio, sizeArr, noPng);
                return 0;
            }
        }

        private static int[] ParseSizes(string sizes)
        {
            if (!string.IsNullOrEmpty(sizes))
            {
                string[] parts = sizes.Split(',');
                int[] arr = new int[parts.Length];
                for (int i = 0; i < parts.Length; i++)
                {
                    int v;
                    if (int.TryParse(parts[i].Trim(), out v)) arr[i] = v;
                    else arr[i] = 256;
                }
                return arr;
            }
            return new int[] { 16, 24, 32, 48, 64, 128, 256 };
        }

        private static string IcoDir()
        {
            return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "RoundedIcons");
        }

        // ---------- .url 读取：解析 IconFile= 并保留编码 ----------
        private static UrlFileInfo ReadUrlFile(string urlPath)
        {
            byte[] bytes = File.ReadAllBytes(urlPath);
            Encoding enc = null; bool bom = false;
            if (bytes.Length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) { enc = Encoding.Unicode; bom = true; }
            else if (bytes.Length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) { enc = Encoding.BigEndianUnicode; bom = true; }
            else if (bytes.Length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) { enc = Encoding.UTF8; bom = true; }
            else { enc = Encoding.Default; }

            string text = enc.GetString(bytes);
            // 若带 BOM，跳过 BOM 字节，避免 \uFEFF 残留在文本中（写回时再补一份）
            if (bom)
            {
                int skip = enc.GetPreamble().Length;
                if (skip > 0 && bytes.Length >= skip)
                    text = enc.GetString(bytes, skip, bytes.Length - skip);
            }
            string iconFile = null;
            Match m = Regex.Match(text, @"(?im)^\s*IconFile\s*=\s*(.+?)\s*$");
            if (m.Success)
            {
                iconFile = m.Groups[1].Value.Trim('"', '\'');
                iconFile = Regex.Replace(iconFile, @",\s*\d+\s*$", "");
            }
            // 无 BOM 且默认编码没解析出 IconFile：兜底试 UTF-8 / ANSI
            if (!bom && string.IsNullOrEmpty(iconFile))
            {
                string t2 = Encoding.UTF8.GetString(bytes);
                Match m2 = Regex.Match(t2, @"(?im)^\s*IconFile\s*=\s*(.+?)\s*$");
                if (m2.Success)
                {
                    enc = Encoding.UTF8; text = t2;
                    iconFile = m2.Groups[1].Value.Trim('"', '\'');
                    iconFile = Regex.Replace(iconFile, @",\s*\d+\s*$", "");
                }
            }
            if (string.IsNullOrEmpty(iconFile))
            {
                try
                {
                    Encoding ansi = Encoding.GetEncoding(CultureInfo.CurrentCulture.TextInfo.ANSICodePage);
                    string t2 = ansi.GetString(bytes);
                    Match m2 = Regex.Match(t2, @"(?im)^\s*IconFile\s*=\s*(.+?)\s*$");
                    if (m2.Success)
                    {
                        enc = ansi; text = t2;
                        iconFile = m2.Groups[1].Value.Trim('"', '\'');
                        iconFile = Regex.Replace(iconFile, @",\s*\d+\s*$", "");
                    }
                }
                catch { }
            }
            return new UrlFileInfo { Text = text, Encoding = enc, HasBom = bom, IconFile = iconFile };
        }

        // ---------- .url 写回：替换 IconFile=/IconIndex=，保留原编码 ----------
        private static void WriteUrlFile(string urlPath, string text, Encoding enc, bool hasBom, string newIcon)
        {
            if (Regex.IsMatch(text, @"(?im)^\s*IconFile\s*=.*$"))
                text = Regex.Replace(text, @"(?im)^\s*IconFile\s*=.*$", "IconFile=" + newIcon);
            else
                text = text.TrimEnd("\r\n".ToCharArray()) + "\r\nIconFile=" + newIcon + "\r\n";
            if (Regex.IsMatch(text, @"(?im)^\s*IconIndex\s*=.*$"))
                text = Regex.Replace(text, @"(?im)^\s*IconIndex\s*=.*$", "IconIndex=0");
            else
                text = text.TrimEnd("\r\n".ToCharArray()) + "\r\nIconIndex=0\r\n";
            byte[] outBytes = enc.GetBytes(text);
            if (hasBom)
            {
                byte[] preamble = enc.GetPreamble();
                byte[] all = new byte[preamble.Length + outBytes.Length];
                Array.Copy(preamble, 0, all, 0, preamble.Length);
                Array.Copy(outBytes, 0, all, preamble.Length, outBytes.Length);
                outBytes = all;
            }
            File.WriteAllBytes(urlPath, outBytes);
        }

        // ---------- .lnk 解析：IconLocation 优先，否则用目标 exe/图片 ----------
        private static LnkInfo ResolveLnkSource(string lnkPath)
        {
            dynamic shell = Activator.CreateInstance(Type.GetTypeFromProgID("WScript.Shell"));
            dynamic sc = shell.CreateShortcut(lnkPath);
            string iconSource = null;
            string iconLoc = (string)sc.IconLocation;
            if (!string.IsNullOrEmpty(iconLoc) && iconLoc.Trim() != "" && !Regex.IsMatch(iconLoc, @"^,\s*\d*\s*$"))
            {
                iconSource = iconLoc.Split(',')[0].Trim();
            }
            else
            {
                string t = (string)sc.TargetPath;
                if (!string.IsNullOrEmpty(t)) iconSource = t;
            }
            return new LnkInfo { Shortcut = sc, IconSource = iconSource, TargetPath = (string)sc.TargetPath };
        }

        // ---------- 核心：加载 -> 居中裁方 -> 圆角 -> 多尺寸 ICO(+PNG) ----------
        private static RoundedResult ConvertToRoundedIcon(string sourcePath, double ratio, int[] sizes, bool noPng)
        {
            // 源本身就是本工具生成的圆角 ICO/PNG（RoundedIcons 目录内）→ 直接复用，避免重复处理套娃
            string icoDirLocal = IcoDir();
            string srcDir = Path.GetDirectoryName(sourcePath);
            string srcLeaf = Path.GetFileName(sourcePath);
            if (string.Equals(srcDir, icoDirLocal, StringComparison.OrdinalIgnoreCase)
                && Regex.IsMatch(srcLeaf, @"^.+?-rounded\.(ico|png)$", RegexOptions.IgnoreCase))
            {
                string reuseIco = srcLeaf.EndsWith(".ico", StringComparison.OrdinalIgnoreCase)
                    ? sourcePath
                    : Path.Combine(icoDirLocal, Path.GetFileNameWithoutExtension(srcLeaf) + ".ico");
                if (File.Exists(reuseIco))
                {
                    return new RoundedResult { IcoOut = reuseIco, PngOut = null, Size = 0, Radius = 0, AlreadyRounded = true, OriginalOut = null };
                }
            }

            Bitmap bmp = IconUtil.LoadLargestImage(sourcePath);
            if (bmp == null) throw new Exception("无法加载图片: " + sourcePath);

            // 备份原始图标到 RoundedIcons 目录（ico 源直接复制原件，其他保存提取出的原始位图为 PNG）
            string name = Path.GetFileNameWithoutExtension(sourcePath);
            if (!Directory.Exists(icoDirLocal)) Directory.CreateDirectory(icoDirLocal);
            string originalOut = null;
            try
            {
                if (sourcePath.EndsWith(".ico", StringComparison.OrdinalIgnoreCase))
                {
                    originalOut = Path.Combine(icoDirLocal, name + "-original.ico");
                    File.Copy(sourcePath, originalOut, true);
                }
                else
                {
                    originalOut = Path.Combine(icoDirLocal, name + "-original.png");
                    bmp.Save(originalOut, ImageFormat.Png);
                }
            }
            catch { originalOut = null; }   // 备份失败不影响主流程

            Bitmap sq = null;
            try { sq = IconUtil.CenterSquare(bmp); } finally { bmp.Dispose(); }
            int side = sq.Width;
            int radius = (int)Math.Round(side * ratio);
            string tmpPng = Path.Combine(Path.GetTempPath(), "rounded-" + Guid.NewGuid().ToString("N") + ".png");
            try { sq.Save(tmpPng, ImageFormat.Png); } finally { sq.Dispose(); }

            string icoOut = Path.Combine(icoDirLocal, name + "-rounded.ico");
            IconUtil.MakeIco(tmpPng, icoOut, radius, sizes);

            string pngOut = null;
            if (!noPng)
            {
                pngOut = Path.Combine(icoDirLocal, name + "-rounded.png");
                IconUtil.MakeRoundedPng(tmpPng, pngOut, radius);
            }
            try { File.Delete(tmpPng); } catch { }
            return new RoundedResult { IcoOut = icoOut, PngOut = pngOut, Size = side, Radius = radius, AlreadyRounded = false, OriginalOut = originalOut };
        }

        // ---------- 提权重试：以管理员身份重跑本程序处理该文件 ----------
        private static bool InvokeRetryElevated(string file, double ratio, int[] sizes, bool noPng)
        {
            string exe = System.Reflection.Assembly.GetEntryAssembly().Location;
            var sb = new StringBuilder();
            sb.Append("-NoGui -Files \"").Append(file).Append("\"")
              .Append(" -RadiusRatio ").Append(ratio.ToString(CultureInfo.InvariantCulture))
              .Append(" -Sizes ").Append(string.Join(",", sizes));
            if (noPng) sb.Append(" -NoPng");
            try
            {
                var psi = new ProcessStartInfo
                {
                    FileName = exe,
                    Arguments = sb.ToString(),
                    Verb = "runas",
                    UseShellExecute = true
                };
                using (Process p = Process.Start(psi))
                {
                    p.WaitForExit();
                    return p.ExitCode == 0;
                }
            }
            catch { return false; }
        }

        // ---------- 写回快捷方式后刷新 Shell 图标缓存，让桌面/资源管理器立即显示新图标 ----------
        private static void UpdateShellIcon(string path)
        {
            IconUtil.NotifyShellIconChanged(path);
            string ie4 = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "System32", "ie4uinit.exe");
            if (File.Exists(ie4))
            {
                try
                {
                    var psi = new ProcessStartInfo(ie4, "-show") { WindowStyle = ProcessWindowStyle.Hidden, UseShellExecute = true };
                    using (Process p = Process.Start(psi)) p.WaitForExit();
                }
                catch { }
            }
        }

        // ---------- 按文件类型分发处理 ----------
        private static string InvokeRoundOne(string file, double ratio, int[] sizes, bool noPng)
        {
            if (!File.Exists(file)) throw new Exception("文件不存在: " + file);
            string ext = Path.GetExtension(file).ToLowerInvariant();
            switch (ext)
            {
                case ".lnk":
                    {
                        LnkInfo lnk = ResolveLnkSource(file);
                        if (string.IsNullOrEmpty(lnk.IconSource) || !File.Exists(lnk.IconSource))
                            throw new Exception("无法从快捷方式解析图标来源（IconLocation 为空且目标不可提取图标）: " + file);
                        RoundedResult res = ConvertToRoundedIcon(lnk.IconSource, ratio, sizes, noPng);
                        bool elevated = false;
                        try
                        {
                            lnk.Shortcut.IconLocation = res.IcoOut + ",0";
                            lnk.Shortcut.Save();
                            UpdateShellIcon(file);
                        }
                        catch
                        {
                            // 权限不足（如公共桌面），弹 UAC 提权重试
                            elevated = InvokeRetryElevated(file, ratio, sizes, noPng);
                            if (!elevated) throw new Exception("无法保存快捷方式（权限不足或已取消提权）: " + file);
                        }
                        string verb = res.AlreadyRounded ? "已是圆角图标，直接复用" : "已把快捷方式图标改为圆角";
                        string via = elevated ? "（管理员权限）" : "";
                        string origLine = res.OriginalOut != null ? "\r\n  原图标备份: " + res.OriginalOut : "";
                        return verb + ": " + file + via + "\r\n  源图标: " + lnk.IconSource
                            + "\r\n  新图标: " + res.IcoOut + origLine + "\r\n  已刷新图标缓存";
                    }
                case ".url":
                    {
                        UrlFileInfo u = ReadUrlFile(file);
                        if (string.IsNullOrEmpty(u.IconFile) || !File.Exists(u.IconFile))
                            throw new Exception("该 .url 没有有效的 IconFile=，无法提取图标: " + file);
                        RoundedResult res = ConvertToRoundedIcon(u.IconFile, ratio, sizes, noPng);
                        bool elevated = false;
                        try
                        {
                            WriteUrlFile(file, u.Text, u.Encoding, u.HasBom, res.IcoOut);
                            UpdateShellIcon(file);
                        }
                        catch
                        {
                            elevated = InvokeRetryElevated(file, ratio, sizes, noPng);
                            if (!elevated) throw new Exception("无法写入 .url（权限不足或已取消提权）: " + file);
                        }
                        string verb = res.AlreadyRounded ? "已是圆角图标，直接复用" : "已把 .url 图标改为圆角";
                        string via = elevated ? "（管理员权限）" : "";
                        string origLine = res.OriginalOut != null ? "\r\n  原图标备份: " + res.OriginalOut : "";
                        return verb + ": " + file + via + "\r\n  源图标: " + u.IconFile
                            + "\r\n  新图标: " + res.IcoOut + origLine + "\r\n  已刷新图标缓存";
                    }
                case ".exe":
                case ".dll":
                    {
                        RoundedResult res = ConvertToRoundedIcon(file, ratio, sizes, noPng);
                        string origLine = res.OriginalOut != null ? "\r\n  原图标备份: " + res.OriginalOut : "";
                        return "已从 exe/dll 生成圆角图标: " + res.IcoOut + origLine
                            + "\r\n  用法：右键快捷方式 → 属性 → 更改图标 → 浏览选择该 ICO";
                    }
                default:
                    {
                        if (ext == ".ico" || ext == ".png" || ext == ".jpg" || ext == ".jpeg" || ext == ".bmp" || ext == ".gif")
                        {
                            RoundedResult res = ConvertToRoundedIcon(file, ratio, sizes, noPng);
                            string origLine = res.OriginalOut != null ? "\r\n  原图标备份: " + res.OriginalOut : "";
                            return "已生成圆角图标: " + res.IcoOut + origLine;
                        }
                        throw new Exception("不支持的文件类型: " + ext);
                    }
            }
        }

        // ---------- GUI ----------
        private static void StartGui(double radiusRatio, int[] sizeArr, bool noPng)
        {
            var form = new Form();
            form.Text = "圆角图标工具";
            form.Size = new Size(540, 600);
            form.StartPosition = FormStartPosition.CenterScreen;
            form.FormBorderStyle = FormBorderStyle.FixedSingle;
            form.MaximizeBox = false;

            // 拖放区
            var drop = new Panel();
            drop.BorderStyle = BorderStyle.FixedSingle;
            drop.BackColor = Color.WhiteSmoke;
            drop.Location = new Point(12, 12);
            drop.Size = new Size(500, 120);
            drop.AllowDrop = true;
            var hint = new Label();
            hint.Text = "把 .lnk / .url / .exe / .dll / .ico / .png 拖到这里\r\n自动提取图标 → 圆角 → 写回快捷方式";
            hint.TextAlign = ContentAlignment.MiddleCenter;
            hint.Font = new Font("Microsoft YaHei UI", 10);
            hint.Dock = DockStyle.Fill;
            drop.Controls.Add(hint);

            // 圆角比例
            var ratioLabel = new Label();
            ratioLabel.Text = "圆角比例: " + Math.Round(radiusRatio, 2).ToString(CultureInfo.CurrentCulture);
            ratioLabel.Location = new Point(230, 142);
            ratioLabel.Size = new Size(120, 23);
            var bar = new TrackBar();
            bar.Minimum = 0;
            bar.Maximum = 50;
            bar.TickFrequency = 5;
            bar.Value = (int)Math.Round(radiusRatio * 100);
            bar.Location = new Point(12, 132);
            bar.Size = new Size(210, 45);
            bar.Scroll += delegate { ratioLabel.Text = "圆角比例: " + (bar.Value / 100.0).ToString("0.##", CultureInfo.CurrentCulture); };

            // PNG 勾选 + 打开目录按钮
            var chkPng = new CheckBox();
            chkPng.Text = "同时生成 PNG";
            chkPng.Checked = !noPng;
            chkPng.Location = new Point(14, 180);
            chkPng.Size = new Size(130, 24);
            var btnOpen = new Button();
            btnOpen.Text = "打开图标目录";
            btnOpen.Location = new Point(150, 178);
            btnOpen.Size = new Size(120, 28);
            btnOpen.Click += delegate
            {
                try { Process.Start("explorer.exe", IcoDir()); } catch { }
            };

            // 强制刷新：重启资源管理器并清空图标缓存
            var btnRefresh = new Button();
            btnRefresh.Text = "重启资源管理器强制刷新图标缓存";
            btnRefresh.Location = new Point(282, 178);
            btnRefresh.Size = new Size(238, 28);
            btnRefresh.Click += delegate { RestartExplorerForIconCache(); };

            // 日志
            var log = new RichTextBox();
            log.ReadOnly = true;
            log.BackColor = Color.White;
            log.Location = new Point(12, 215);
            log.Size = new Size(500, 330);
            log.Font = new Font("Consolas", 9);

            // 事件
            drop.DragEnter += delegate(object s, DragEventArgs e)
            {
                e.Effect = e.Data.GetDataPresent(DataFormats.FileDrop)
                    ? DragDropEffects.Copy
                    : DragDropEffects.None;
            };
            drop.DragDrop += delegate(object s, DragEventArgs e)
            {
                string[] files = (string[])e.Data.GetData(DataFormats.FileDrop);
                if (files == null) return;
                foreach (string f in files)
                {
                    try
                    {
                        string msg = InvokeRoundOne(f, bar.Value / 100.0, sizeArr, !chkPng.Checked);
                        log.AppendText("OK  " + f + "\r\n" + msg + "\r\n\r\n");
                    }
                    catch (Exception ex)
                    {
                        log.AppendText("FAIL  " + f + "\r\n     " + ex.Message + "\r\n\r\n");
                    }
                }
                log.SelectionStart = log.TextLength;
                log.ScrollToCaret();
            };

            form.Controls.Add(drop);
            form.Controls.Add(bar);
            form.Controls.Add(ratioLabel);
            form.Controls.Add(chkPng);
            form.Controls.Add(btnOpen);
            form.Controls.Add(btnRefresh);
            form.Controls.Add(log);

            // GUI 冒烟测试：2 秒后自动关闭
            if (!string.IsNullOrEmpty(Environment.GetEnvironmentVariable("ROUND_GUI_TEST")))
            {
                var t = new System.Windows.Forms.Timer();
                t.Interval = 2000;
                t.Tick += delegate { t.Stop(); form.Close(); };
                t.Start();
            }
            Application.Run(form);
        }

        // ---------- 按钮：重启资源管理器强制刷新图标缓存 ----------
        private static void RestartExplorerForIconCache()
        {
            DialogResult dr = MessageBox.Show(
                "将重启资源管理器（会短暂关闭当前打开的资源管理器窗口及桌面，稍后自动恢复），\r\n并清空图标缓存，让桌面图标立即刷新。\r\n\r\n继续？",
                TOOL_NAME, MessageBoxButtons.YesNo, MessageBoxIcon.Warning);
            if (dr != DialogResult.Yes) return;
            try
            {
                // 1) 关闭资源管理器
                Process.Start(new ProcessStartInfo("taskkill.exe", "/f /im explorer.exe")
                {
                    UseShellExecute = false,
                    CreateNoWindow = true,
                    WindowStyle = ProcessWindowStyle.Hidden
                });
                Thread.Sleep(900);
                // 2) 删除图标缓存数据库
                string dbDir = Path.Combine(
                    Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                    "Microsoft", "Windows", "Explorer");
                if (Directory.Exists(dbDir))
                {
                    foreach (string f in Directory.GetFiles(dbDir, "iconcache_*.db"))
                    {
                        try { File.Delete(f); } catch { }
                    }
                }
                // 3) 重新启动资源管理器
                Process.Start(Path.Combine(
                    Environment.GetFolderPath(Environment.SpecialFolder.Windows), "explorer.exe"));
            }
            catch (Exception ex)
            {
                MessageBox.Show("刷新失败：" + ex.Message, TOOL_NAME, MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
        }

        // ---------- 控制台支持（winexe 子系统默认无控制台，CLI 模式时附加/创建） ----------
        private static void EnsureConsole()
        {
            IntPtr hOut = GetStdHandle(-11);   // STD_OUTPUT_HANDLE
            if (hOut != IntPtr.Zero && hOut != new IntPtr(-1))
            {
                // 已有可写句柄（如重定向/管道）
                try
                {
                    var fs = new FileStream(new Microsoft.Win32.SafeHandles.SafeFileHandle(hOut, false), FileAccess.Write);
                    var sw = new StreamWriter(fs) { AutoFlush = true };
                    Console.SetOut(sw);
                    Console.SetError(sw);
                    return;
                }
                catch { }
            }
            // 附加父进程控制台（如从 cmd/终端启动）；失败则自建
            if (!AttachConsole(-1)) AllocConsole();
            IntPtr h2 = GetStdHandle(-11);
            if (h2 != IntPtr.Zero && h2 != new IntPtr(-1))
            {
                try
                {
                    var fs = new FileStream(new Microsoft.Win32.SafeHandles.SafeFileHandle(h2, false), FileAccess.Write);
                    var sw = new StreamWriter(fs) { AutoFlush = true };
                    Console.SetOut(sw);
                    Console.SetError(sw);
                }
                catch { }
            }
        }
    }
}
