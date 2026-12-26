using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Windows.Forms;

namespace Mark
{
    /// <summary>Screen capture with a coordinate grid drawn on it, so the model can point accurately.</summary>
    public static class Screen
    {
        public const int GridStep = 200;
        public const int MaxWidth = 1600;

        public static Rectangle Bounds => SystemInformation.VirtualScreen;

        /// <summary>Captures the whole desktop, draws a 200 px grid with labels, returns JPEG bytes and the scale used.</summary>
        public static byte[] CaptureJpeg(out int imgW, out int imgH, out double scale)
        {
            var b = Bounds;
            int w = Math.Max(1, b.Width), h = Math.Max(1, b.Height);
            scale = w > MaxWidth ? (double)MaxWidth / w : 1.0;
            imgW = (int)(w * scale); imgH = (int)(h * scale);

            using (var full = new Bitmap(w, h))
            {
                using (var g = Graphics.FromImage(full))
                    g.CopyFromScreen(b.Left, b.Top, 0, 0, new Size(w, h), CopyPixelOperation.SourceCopy);

                using (var scaled = new Bitmap(imgW, imgH))
                {
                    using (var g2 = Graphics.FromImage(scaled))
                    {
                        g2.InterpolationMode = System.Drawing.Drawing2D.InterpolationMode.Bilinear;
                        g2.DrawImage(full, 0, 0, imgW, imgH);
                        using (var pen = new Pen(Color.FromArgb(110, 212, 175, 55), 1))
                        using (var font = new Font("Segoe UI", 9f, FontStyle.Bold))
                        using (var brush = new SolidBrush(Color.FromArgb(220, 212, 175, 55)))
                        using (var back = new SolidBrush(Color.FromArgb(120, 0, 0, 0)))
                        {
                            int step = (int)(GridStep * scale);
                            if (step < 40) step = 40;
                            for (int x = step; x < imgW; x += step)
                            {
                                g2.DrawLine(pen, x, 0, x, imgH);
                                int realX = (int)(x / scale);
                                var r = new RectangleF(x + 2, 2, 52, 15);
                                g2.FillRectangle(back, r);
                                g2.DrawString(realX.ToString(), font, brush, r.X, r.Y);
                            }
                            for (int y = step; y < imgH; y += step)
                            {
                                g2.DrawLine(pen, 0, y, imgW, y);
                                int realY = (int)(y / scale);
                                var r = new RectangleF(2, y + 1, 52, 15);
                                g2.FillRectangle(back, r);
                                g2.DrawString(realY.ToString(), font, brush, r.X, r.Y);
                            }
                        }
                    }
                    using (var ms = new MemoryStream())
                    {
                        var enc = GetJpegEncoder();
                        if (enc != null)
                        {
                            var ps = new EncoderParameters(1);
                            ps.Param[0] = new EncoderParameter(Encoder.Quality, 72L);
                            scaled.Save(ms, enc, ps);
                        }
                        else scaled.Save(ms, ImageFormat.Jpeg);
                        return ms.ToArray();
                    }
                }
            }
        }

        static ImageCodecInfo GetJpegEncoder()
        {
            foreach (var c in ImageCodecInfo.GetImageEncoders())
                if (c.FormatID == ImageFormat.Jpeg.Guid) return c;
            return null;
        }
    }
}
