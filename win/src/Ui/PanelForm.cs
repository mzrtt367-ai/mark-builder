using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Windows.Forms;

namespace Mark
{
    /// <summary>Small panel that opens from the square: state, recent commands, the two switches and settings.</summary>
    public sealed class PanelForm : Form
    {
        readonly App _app;
        readonly Timer _tick = new Timer { Interval = 400 };

        public PanelForm(App app)
        {
            _app = app;
            FormBorderStyle = FormBorderStyle.None;
            ShowInTaskbar = false;
            TopMost = true;
            StartPosition = FormStartPosition.Manual;
            Size = new Size(410, 600);
            BackColor = Color.FromArgb(12, 12, 14);
            DoubleBuffered = true;

            var close = MkButton("✕", 26, 26);
            close.Location = new Point(12, 12);
            close.Click += (s, e) => Hide();
            Controls.Add(close);

            var voice = MkButton("الصوت", 170, 40);
            voice.Location = new Point(24, 388);
            voice.Click += (s, e) => { _app.SetVoice(!_app.Cfg.VoiceEnabled); voice.Text = VoiceLabel(); };

            var filt = MkButton("تنقية الصوت", 170, 40);
            filt.Location = new Point(210, 388);
            filt.Click += (s, e) => { _app.SetSuppress(!_app.Cfg.NoiseSuppression); filt.Text = FilterLabel(); };

            var settings = MkButton("الإعدادات", 356, 40);
            settings.Location = new Point(24, 440);
            settings.Click += (s, e) => { using var f = new SettingsForm(_app); f.ShowDialog(this); };

            var test = MkButton("اختبار التنفيذ", 356, 40);
            test.Location = new Point(24, 490);
            test.Click += (s, e) => { _app.RunActionTest(); Invalidate(); };

            var quit = MkButton("إغلاق مارك", 356, 40);
            quit.Location = new Point(24, 540);
            quit.Click += (s, e) => Program.Quit(_app);

            Controls.Add(voice); Controls.Add(filt); Controls.Add(settings); Controls.Add(test); Controls.Add(quit);

            voice.Text = VoiceLabel();
            filt.Text = FilterLabel();

            _tick.Tick += (s, e) => Invalidate();
            _tick.Start();
            SetStyle(ControlStyles.OptimizedDoubleBuffer | ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint, true);
        }

        string VoiceLabel() => _app.Cfg.VoiceEnabled ? "الصوت: شغال" : "الصوت: مقفول";
        string FilterLabel() => _app.Cfg.NoiseSuppression ? "تنقية: شغالة" : "تنقية: مقفولة";

        Button MkButton(string text, int w, int h)
        {
            var b = new Button
            {
                Text = text,
                Size = new Size(w, h),
                FlatStyle = FlatStyle.Flat,
                BackColor = Color.FromArgb(26, 24, 20),
                ForeColor = Color.FromArgb(230, 210, 150),
                Font = Fonts.Get(13f, true),
                Cursor = Cursors.Hand
            };
            b.FlatAppearance.BorderColor = Color.FromArgb(90, Draw.Gold);
            b.FlatAppearance.MouseOverBackColor = Color.FromArgb(40, 36, 28);
            return b;
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            var g = e.Graphics;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            var r = new Rectangle(0, 0, Width - 1, Height - 1);
            using (var path = Draw.Round(r, 18))
            {
                using var bg = new LinearGradientBrush(r, Color.FromArgb(20, 18, 14), Color.FromArgb(9, 9, 11), 90f);
                g.FillPath(bg, path);
                using var pen = new Pen(Color.FromArgb(120, Draw.Gold), 1.2f);
                g.DrawPath(pen, path);
            }

            var st = _app.CurrentState();
            string stateWord = st switch
            {
                MarkState.Listening => "بيسمع",
                MarkState.Thinking => "بيفكر",
                MarkState.Acting => "بينفذ",
                MarkState.Halted => "واقف",
                _ => "بيوصل"
            };
            using (var f = Fonts.KufiFont(22f))
            using (var b = new SolidBrush(Draw.Gold))
                g.DrawString("مارك", f, b, new PointF(Width - 110, 14));
            using (var f = Fonts.Get(13f, true))
            using (var b = new SolidBrush(st == MarkState.Halted ? Draw.Red : Draw.Green))
                g.DrawString(stateWord, f, b, new PointF(Width - 190, 22));

            using (var f = Fonts.Get(12.5f))
            using (var b = new SolidBrush(Color.FromArgb(150, 145, 130)))
                g.DrawString("سمعت", f, b, new PointF(Width - 70, 66));

            var heard = string.IsNullOrWhiteSpace(_app.HeardText) ? "—" : _app.HeardText;
            using (var f = Fonts.Get(14f, true))
            using (var b = new SolidBrush(Color.FromArgb(244, 233, 204)))
            {
                var sf = new StringFormat { Alignment = StringAlignment.Near, FormatFlags = StringFormatFlags.DirectionRightToLeft };
                g.DrawString(heard, f, b, new RectangleF(24, 84, Width - 48, 52), sf);
            }

            using (var f = Fonts.Get(12.5f))
            using (var b = new SolidBrush(Color.FromArgb(150, 145, 130)))
                g.DrawString("آخر الأوامر", f, b, new PointF(Width - 110, 146));

            float y = 168;
            using (var f = Fonts.Get(12f))
            using (var b = new SolidBrush(Color.FromArgb(196, 190, 175)))
            {
                var sf = new StringFormat { Alignment = StringAlignment.Near, FormatFlags = StringFormatFlags.DirectionRightToLeft };
                lock (_app.Recent)
                {
                    int n = 0;
                    foreach (var line in _app.Recent)
                    {
                        if (n++ >= 5) break;
                        g.DrawString(line.Length > 46 ? line.Substring(0, 46) + "…" : line, f, b,
                            new RectangleF(24, y, Width - 48, 22), sf);
                        y += 24;
                    }
                }
            }

            var sfR = new StringFormat { FormatFlags = StringFormatFlags.DirectionRightToLeft };
            using (var f = Fonts.Get(11.5f, true))
            {
                bool conn = _app.Connected;
                using (var b = new SolidBrush(conn ? Color.FromArgb(92, 227, 154) : Color.FromArgb(235, 90, 90)))
                    g.DrawString(conn ? "جيميناي: متصل ✓ · " + _app.ModelName : "جيميناي: مش متصل ✗", f, b, new RectangleF(24, 300, Width - 48, 18), sfR);
                using (var b = new SolidBrush(_app.MicOpen ? Color.FromArgb(92, 227, 154) : Color.FromArgb(235, 90, 90)))
                    g.DrawString(_app.MicOpen ? "المايك: شغال ✓" : "المايك: واقف ✗", f, b, new RectangleF(24, 320, Width - 48, 18), sfR);
                using (var b = new SolidBrush(Color.FromArgb(150, 145, 130)))
                {
                    string lat = _app.LatActionMs > 0
                        ? $"آخر أمر: {_app.LatActionMs:F0} مللي للتنفيذ · {_app.LatAudioMs:F0} مللي لأول صوت"
                        : "لسه مفيش قياس";
                    g.DrawString(lat, f, b, new RectangleF(24, 340, Width - 48, 18), sfR);
                    if (!string.IsNullOrWhiteSpace(_app.LastResult))
                        g.DrawString("آخر نتيجة: " + _app.LastResult, f, b, new RectangleF(24, 360, Width - 48, 18), sfR);
                }
                if (!string.IsNullOrWhiteSpace(_app.LastError))
                    using (var b = new SolidBrush(Color.FromArgb(235, 110, 90)))
                        g.DrawString(_app.LastError.Length > 52 ? _app.LastError.Substring(0, 52) + "…" : _app.LastError, f, b, new RectangleF(24, 276, Width - 48, 18), sfR);
            }
            base.OnPaint(e);
        }

        protected override void OnPaintBackground(PaintEventArgs e) { }
    }
}
