using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Windows.Forms;

namespace Mark
{
    /// <summary>
    /// The square that floats over everything: layered, per-pixel alpha, never takes focus,
    /// draggable, 72 px idle and 96 px while listening or acting, with the heard text beside it.
    /// </summary>
    public sealed class WidgetForm : Form
    {
        const int W = 400, H = 176;
        readonly App _app;
        readonly Timer _tick = new Timer { Interval = 33 };
        bool _hover, _dragging, _moved;
        Point _dragStart;
        Point _winStart;
        float _levelSmoothed;
        DateTime _captionUntil = DateTime.MinValue;
        string _caption = "";

        public WidgetForm(App app)
        {
            _app = app;
            FormBorderStyle = FormBorderStyle.None;
            ShowInTaskbar = false;
            TopMost = true;
            StartPosition = FormStartPosition.Manual;
            BackColor = Draw.Ink;
            DoubleBuffered = true;
            Size = new Size(W, H);
            var b = Screen.Bounds;
            int x = app.Cfg.PanelX >= 0 ? app.Cfg.PanelX : b.Right - W - 24;
            int y = app.Cfg.PanelY >= 0 ? app.Cfg.PanelY : b.Top + 80;
            Location = new Point(Math.Max(b.Left, Math.Min(x, b.Right - 120)), Math.Max(b.Top, Math.Min(y, b.Bottom - 120)));
            _tick.Tick += (s, e) => Repaint();
            _tick.Start();
        }

        protected override CreateParams CreateParams
        {
            get
            {
                var cp = base.CreateParams;
                cp.ExStyle |= 0x00000080;   // WS_EX_TOOLWINDOW (no taskbar entry)
                cp.ExStyle |= 0x08000000;   // WS_EX_NOACTIVATE (never steal focus)
                cp.ExStyle |= 0x00080000;   // WS_EX_LAYERED
                return cp;
            }
        }

        protected override bool ShowWithoutActivation => true;

        int WidgetSize(MarkState st) => st == MarkState.Listening || st == MarkState.Thinking || st == MarkState.Acting ? 96 : 72;

        Rectangle WidgetRect(MarkState st)
        {
            int s = WidgetSize(st);
            return new Rectangle(W - s - 10, 12, s, s);
        }

        void Repaint()
        {
            var st = _app.CurrentState();
            var wr = WidgetRect(st);

            string heard = _app.HeardText ?? "";
            if (heard != _app.LastAction && heard.Length > 0) { _caption = heard; _captionUntil = DateTime.UtcNow.AddSeconds(7); }
            if (DateTime.UtcNow > _captionUntil) _caption = "";

            float target = Math.Min(1f, _app.Level / 1000f);
            _levelSmoothed = _levelSmoothed * 0.55f + target * 0.45f;

            using var bmp = new Bitmap(W, H, PixelFormat.Format32bppArgb);
            using (var g = Graphics.FromImage(bmp))
            {
                g.SmoothingMode = SmoothingMode.AntiAlias;
                g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.AntiAliasGridFit;
                g.Clear(Color.Transparent);
                DrawWidget(g, wr, st);
                if (_caption.Length > 0) DrawCaption(g, new RectangleF(8, wr.Top + 8, W - wr.Width - 40, 100));
                if (_app.Halted) DrawHalted(g, wr, "اضغط للتشغيل", Color.FromArgb(220, Draw.Red));
                else if (!string.IsNullOrWhiteSpace(_app.LastError)) DrawHalted(g, wr, _app.LastError, Color.FromArgb(235, 110, 90));
            }
            PushLayered(bmp);
        }

        void DrawWidget(Graphics g, Rectangle wr, MarkState st)
        {
            var r = new RectangleF(wr.X, wr.Y, wr.Width, wr.Height);
            float radius = wr.Width * 0.25f;

            using (var path = Draw.Round(r, radius))
            {
                using var bg = new LinearGradientBrush(r, Color.FromArgb(36, 29, 16), Color.FromArgb(10, 10, 12), 68f);
                g.FillPath(bg, path);
                using var border = new Pen(Color.FromArgb(150, Draw.Gold), Math.Max(1f, wr.Width / 64f));
                g.DrawPath(border, path);
            }

            Color stateColor = st switch
            {
                MarkState.Listening => Draw.Gold,
                MarkState.Thinking => Color.FromArgb(235, 235, 240),
                MarkState.Acting => Draw.Green,
                MarkState.Halted => Draw.Red,
                MarkState.MicDead => Draw.Red,
                MarkState.Offline => Color.FromArgb(235, 120, 60),
                _ => Color.FromArgb(110, 110, 118)
            };

            if (st == MarkState.Listening || st == MarkState.Acting)
            {
                using var glow = new GraphicsPath();
                glow.AddEllipse(r.X - 2, r.Y - 2, r.Width + 4, r.Height + 4);
                using var gb = new PathGradientBrush(glow)
                {
                    CenterColor = Color.FromArgb(st == MarkState.Acting ? 70 : 80, stateColor),
                    SurroundColors = new[] { Color.FromArgb(0, stateColor) }
                };
                g.FillPath(gb, glow);
            }

            // level ring
            var ring = new RectangleF(r.X + 3, r.Y + 3, r.Width - 6, r.Height - 6);
            using (var track = new Pen(Color.FromArgb(38, Draw.Gold), Math.Max(1.6f, wr.Width / 34f)))
                g.DrawEllipse(track, ring);
            float sweep = st == MarkState.Acting ? 360f : (st == MarkState.Halted ? 0f : 30f + _levelSmoothed * 330f);
            if (sweep > 0)
            {
                using var pen = new Pen(stateColor, Math.Max(1.8f, wr.Width / 30f)) { StartCap = LineCap.Round, EndCap = LineCap.Round };
                g.DrawArc(pen, ring, -90, sweep);
            }

            // spark
            float pad = wr.Width * 0.26f;
            var sparkRect = new RectangleF(r.X + pad, r.Y + pad - wr.Height * 0.03f, r.Width - pad * 2, r.Height - pad * 2);
            using (var spark = Draw.Spark(sparkRect))
            using (var fill = Draw.GoldBrush(sparkRect))
                g.FillPath(fill, spark);

            // state word
            string word = st switch
            {
                MarkState.Listening => "بيسمع",
                MarkState.Thinking => "بيفكر",
                MarkState.Acting => "بينفذ",
                MarkState.Halted => "واقف",
                MarkState.MicDead => "المايك واقف",
                MarkState.Offline => "مش متصل",
                _ => "بوصّل"
            };
            using (var font = Fonts.Get(Math.Max(9f, wr.Width * 0.115f), true))
            using (var brush = new SolidBrush(stateColor))
            {
                var sf = new StringFormat { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center, FormatFlags = StringFormatFlags.NoWrap };
                g.DrawString(word, font, brush, new RectangleF(r.X, r.Bottom - wr.Height * 0.24f, r.Width, wr.Height * 0.2f), sf);
            }

            // stop control on hover only
            if (_hover)
            {
                float s = wr.Width * 0.24f;
                var sr = new RectangleF(r.X + 5, r.Y + 5, s, s);
                using var sp = Draw.Round(sr, s * 0.28f);
                using var sb = new SolidBrush(Color.FromArgb(60, Draw.Red));
                using var pen = new Pen(Color.FromArgb(190, Draw.Red), 1f);
                g.FillPath(sb, sp); g.DrawPath(pen, sp);
                float q = s * 0.42f;
                using var solid = new SolidBrush(Color.FromArgb(240, 240, 240));
                g.FillRectangle(solid, sr.X + (s - q) / 2, sr.Y + (s - q) / 2, q, q);
            }
        }

        void DrawCaption(Graphics g, RectangleF area)
        {
            using var font = Fonts.Get(13.5f, true);
            var sf = new StringFormat { Alignment = StringAlignment.Near, LineAlignment = StringAlignment.Center, FormatFlags = StringFormatFlags.DirectionRightToLeft };
            var size = g.MeasureString(_caption, font, (int)area.Width, sf);
            float h = Math.Min(area.Height, size.Height + 18);
            var box = new RectangleF(area.Right - Math.Min(area.Width, size.Width + 26), area.Top + (area.Height - h) / 2, Math.Min(area.Width, size.Width + 26), h);
            using (var path = Draw.Round(box, 12))
            {
                using var bg = new SolidBrush(Color.FromArgb(228, 8, 8, 10));
                g.FillPath(bg, path);
                using var pen = new Pen(Color.FromArgb(90, Draw.Gold), 1f);
                g.DrawPath(pen, path);
            }
            using var brush = new SolidBrush(Color.FromArgb(244, 233, 204));
            g.DrawString(_caption, font, brush, new RectangleF(box.X + 10, box.Y, box.Width - 20, box.Height), sf);
        }

        void DrawHalted(Graphics g, Rectangle wr, string text, Color color)
        {
            using var font = Fonts.Get(10.5f, true);
            using var brush = new SolidBrush(color);
            var sf = new StringFormat { Alignment = StringAlignment.Center, FormatFlags = StringFormatFlags.DirectionRightToLeft };
            g.DrawString(text, font, brush, new RectangleF(wr.X - 120, wr.Bottom + 3, wr.Width + 120, 30), sf);
        }

        // ---- layered window plumbing ----
        [StructLayout(LayoutKind.Sequential)] struct POINT { public int x, y; }
        [StructLayout(LayoutKind.Sequential)] struct SIZE { public int cx, cy; }
        [StructLayout(LayoutKind.Sequential, Pack = 1)] struct BLENDFUNCTION { public byte BlendOp, BlendFlags, SourceConstantAlpha, AlphaFormat; }

        [DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr h);
        [DllImport("user32.dll")] static extern int ReleaseDC(IntPtr h, IntPtr dc);
        [DllImport("gdi32.dll")] static extern IntPtr CreateCompatibleDC(IntPtr dc);
        [DllImport("gdi32.dll")] static extern IntPtr SelectObject(IntPtr dc, IntPtr obj);
        [DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr obj);
        [DllImport("gdi32.dll")] static extern bool DeleteDC(IntPtr dc);
        [DllImport("user32.dll")] static extern bool UpdateLayeredWindow(IntPtr hwnd, IntPtr dst, ref POINT dstPos, ref SIZE size,
            IntPtr src, ref POINT srcPos, int colorKey, ref BLENDFUNCTION blend, int flags);

        void PushLayered(Bitmap bmp)
        {
            IntPtr screenDc = GetDC(IntPtr.Zero);
            IntPtr memDc = CreateCompatibleDC(screenDc);
            IntPtr hBitmap = bmp.GetHbitmap(Color.FromArgb(0));
            IntPtr old = SelectObject(memDc, hBitmap);
            try
            {
                var size = new SIZE { cx = bmp.Width, cy = bmp.Height };
                var src = new POINT { x = 0, y = 0 };
                var pos = new POINT { x = Left, y = Top };
                var blend = new BLENDFUNCTION { BlendOp = 0, BlendFlags = 0, SourceConstantAlpha = 255, AlphaFormat = 1 };
                UpdateLayeredWindow(Handle, screenDc, ref pos, ref size, memDc, ref src, 0, ref blend, 2);
            }
            finally
            {
                SelectObject(memDc, old);
                DeleteObject(hBitmap);
                DeleteDC(memDc);
                ReleaseDC(IntPtr.Zero, screenDc);
            }
        }

        // ---- global hotkey ----
        const int HotkeyId = 0x4D41;
        Action _hotkey;

        public void RegisterHotkey(string combo, Action action)
        {
            _hotkey = action;
            var (mods, vk) = ParseHotkey(combo);
            if (!Sys.RegisterHotKey(Handle, HotkeyId, mods, vk))
                Log.W("hotkey: register failed for " + combo);
            else
                Log.W("hotkey: registered " + combo);
        }

        static (uint, uint) ParseHotkey(string combo)
        {
            uint mods = 0, vk = 0x20;
            foreach (var raw in (combo ?? "").Split('+'))
            {
                string p = raw.Trim().ToLowerInvariant();
                if (p == "ctrl" || p == "control") mods |= 0x0002;
                else if (p == "alt") mods |= 0x0001;
                else if (p == "shift") mods |= 0x0004;
                else if (p == "win") mods |= 0x0008;
                else if (p == "space") vk = 0x20;
                else if (p.Length == 1) vk = (uint)char.ToUpperInvariant(p[0]);
            }
            return (mods, vk);
        }

        protected override void WndProc(ref Message m)
        {
            if (m.Msg == Sys.WM_HOTKEY && m.WParam.ToInt32() == HotkeyId)
            {
                Log.W("hotkey: stop pressed");
                try { _hotkey?.Invoke(); } catch (Exception ex) { Log.E("hotkey", ex); }
                return;
            }
            base.WndProc(ref m);
        }

        // ---- interaction ----
        protected override void OnMouseEnter(EventArgs e) { _hover = true; base.OnMouseEnter(e); }
        protected override void OnMouseLeave(EventArgs e) { _hover = false; base.OnMouseLeave(e); }

        protected override void OnMouseDown(MouseEventArgs e)
        {
            base.OnMouseDown(e);
            var wr = WidgetRect(_app.CurrentState());
            if (_hover && e.X >= wr.X && e.X <= wr.X + wr.Width * 0.42f && e.Y >= wr.Y && e.Y <= wr.Y + wr.Height * 0.42f)
            {
                _app.Stop();
                return;
            }
            if (!wr.Contains(e.Location) && _caption.Length == 0) return;
            _dragging = true; _moved = false;
            _dragStart = Cursor.Position; _winStart = Location;
        }

        protected override void OnMouseMove(MouseEventArgs e)
        {
            base.OnMouseMove(e);
            if (!_dragging) return;
            var p = Cursor.Position;
            int dx = p.X - _dragStart.X, dy = p.Y - _dragStart.Y;
            if (Math.Abs(dx) + Math.Abs(dy) > 4) _moved = true;
            Location = new Point(_winStart.X + dx, _winStart.Y + dy);
        }

        protected override void OnMouseUp(MouseEventArgs e)
        {
            base.OnMouseUp(e);
            if (_dragging && _moved)
            {
                _app.Cfg.PanelX = Left; _app.Cfg.PanelY = Top; _app.Cfg.Save();
            }
            else if (_dragging)
            {
                var wr = WidgetRect(_app.CurrentState());
                if (wr.Contains(e.Location)) TogglePanel();
            }
            _dragging = false;
        }

        void TogglePanel()
        {
            if (_app.Panel != null && _app.Panel.Visible) { _app.Panel.Hide(); return; }
            _app.Panel ??= new PanelForm(_app);
            var r = WidgetRect(_app.CurrentState());
            var screenPoint = new Point(Left + r.X, Top + r.Bottom + 8);
            var b = Screen.Bounds;
            int px = Math.Min(screenPoint.X, b.Right - _app.Panel.Width - 8);
            int py = screenPoint.Y + _app.Panel.Height > b.Bottom ? Top - _app.Panel.Height - 8 : screenPoint.Y;
            _app.Panel.Location = new Point(Math.Max(b.Left + 8, px), Math.Max(b.Top + 8, py));
            _app.Panel.Show();
            _app.Panel.BringToFront();
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            if (e.CloseReason == CloseReason.UserClosing) { e.Cancel = true; Hide(); return; }
            base.OnFormClosing(e);
        }
    }
}
