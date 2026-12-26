using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.IO;
using System.Reflection;

namespace Mark
{
    public static class Fonts
    {
        static PrivateFontCollection _pfc;
        public static FontFamily Regular, Bold, Kufi;

        public static void Init()
        {
            try
            {
                _pfc = new PrivateFontCollection();
                foreach (var name in new[]
                {
                    "Mark.assets.fonts.NotoSansArabic-Regular.ttf",
                    "Mark.assets.fonts.NotoSansArabic-SemiBold.ttf",
                    "Mark.assets.fonts.NotoSansArabic-Bold.ttf",
                    "Mark.assets.fonts.NotoKufiArabic-Black.ttf"
                })
                {
                    using var s = Assembly.GetExecutingAssembly().GetManifestResourceStream(name);
                    if (s == null) { Log.W("font missing: " + name); continue; }
                    var ms = new MemoryStream();
                    s.CopyTo(ms);
                    IntPtr data = System.Runtime.InteropServices.Marshal.AllocCoTaskMem((int)ms.Length);
                    System.Runtime.InteropServices.Marshal.Copy(ms.ToArray(), 0, data, (int)ms.Length);
                    _pfc.AddMemoryFont(data, (int)ms.Length);
                }
                foreach (var f in _pfc.Families)
                {
                    if (f.Name.Contains("Kufi")) Kufi = f;
                    else if (f.Name.Contains("Noto Sans Arabic"))
                    {
                        if (Regular == null) Regular = f;
                        Bold = f;
                    }
                }
                if (Regular == null && _pfc.Families.Length > 0) Regular = _pfc.Families[0];
                if (Bold == null) Bold = Regular;
                if (Kufi == null) Kufi = Bold;
            }
            catch (Exception ex)
            {
                Log.E("fonts", ex);
                Regular = Bold = Kufi = FontFamily.GenericSansSerif;
            }
        }

        public static Font Get(float size, bool bold = false) =>
            new Font(bold ? Bold : Regular, size, FontStyle.Regular, GraphicsUnit.Pixel);

        public static Font KufiFont(float size) => new Font(Kufi, size, FontStyle.Regular, GraphicsUnit.Pixel);
    }

    /// <summary>Shared drawing helpers: rounded rects, the spark mark, gradients.</summary>
    public static class Draw
    {
        public static readonly Color Gold = Color.FromArgb(212, 175, 55);
        public static readonly Color GoldLight = Color.FromArgb(251, 238, 194);
        public static readonly Color GoldDark = Color.FromArgb(156, 116, 19);
        public static readonly Color Green = Color.FromArgb(92, 227, 154);
        public static readonly Color Red = Color.FromArgb(229, 72, 77);
        public static readonly Color Ink = Color.FromArgb(10, 10, 12);

        public static GraphicsPath Round(RectangleF r, float radius)
        {
            var p = new GraphicsPath();
            float d = radius * 2;
            p.AddArc(r.X, r.Y, d, d, 180, 90);
            p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
            p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
            p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
            p.CloseFigure();
            return p;
        }

        public static GraphicsPath Spark(RectangleF r)
        {
            float cx = r.X + r.Width / 2f, cy = r.Y + r.Height / 2f;
            float radius = Math.Min(r.Width, r.Height) / 2f;
            var pts = new PointF[96];
            const double p = 0.42;
            for (int i = 0; i < pts.Length; i++)
            {
                double t = i / (double)pts.Length * Math.PI * 2;
                double c = Math.Abs(Math.Cos(t)), s = Math.Abs(Math.Sin(t));
                double rr = radius * Math.Pow(Math.Pow(c, p) + Math.Pow(s, p), -1.0 / p);
                pts[i] = new PointF((float)(cx + rr * Math.Cos(t)), (float)(cy + rr * Math.Sin(t)));
            }
            var path = new GraphicsPath();
            path.AddPolygon(pts);
            return path;
        }

        public static LinearGradientBrush GoldBrush(RectangleF r) =>
            new LinearGradientBrush(r, GoldLight, GoldDark, LinearGradientMode.Vertical);
    }
}
