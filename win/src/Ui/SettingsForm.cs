using System;
using System.Drawing;
using System.Windows.Forms;

namespace Mark
{
    public sealed class SettingsForm : Form
    {
        readonly App _app;
        readonly TextBox _gemini, _nv1, _nv2, _gh, _voice, _model, _silence;
        readonly ComboBox _mic;
        readonly CheckBox _voiceOn, _filter, _half;
        readonly Label _stGemini, _stMic, _stSpk;
        readonly string _maskGemini, _maskNv1, _maskNv2, _maskGh;

        static string Mask(string key)
        {
            if (string.IsNullOrWhiteSpace(key)) return "";
            if (key.Length <= 12) return "••••••";
            return key.Substring(0, 6) + "••••••" + key.Substring(key.Length - 4);
        }

        public SettingsForm(App app)
        {
            _app = app;
            Text = "إعدادات مارك";
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(600, 720);
            BackColor = Color.FromArgb(16, 16, 18);
            ForeColor = Color.FromArgb(230, 220, 190);
            Font = Fonts.Get(12.5f);
            RightToLeft = RightToLeft.Yes;
            RightToLeftLayout = true;

            _maskGemini = Mask(app.Cfg.KeyGemini);
            _maskNv1 = Mask(app.Cfg.KeyNv1);
            _maskNv2 = Mask(app.Cfg.KeyNv2);
            _maskGh = Mask(app.Cfg.KeyGithub);

            int y = 12;

            // ---- live status ----
            _stGemini = StatusLine(ref y);
            _stMic = StatusLine(ref y);
            _stSpk = StatusLine(ref y);
            y += 8;

            Label L(string t) { var l = new Label { Text = t, Location = new Point(20, y), AutoSize = true, ForeColor = Color.FromArgb(190, 182, 158) }; Controls.Add(l); y += 22; return l; }

            TextBox KeyBox(string placeholder)
            {
                var t = new TextBox
                {
                    Location = new Point(20, y), Width = 540, Height = 26,
                    Text = placeholder, BackColor = Color.FromArgb(26, 26, 30), ForeColor = Color.White,
                    BorderStyle = BorderStyle.FixedSingle, RightToLeft = RightToLeft.No
                };
                Controls.Add(t); y += 34; return t;
            }

            TextBox T(string val)
            {
                var t = new TextBox
                {
                    Location = new Point(20, y), Width = 540, Height = 26,
                    Text = val, BackColor = Color.FromArgb(26, 26, 30), ForeColor = Color.White,
                    BorderStyle = BorderStyle.FixedSingle, RightToLeft = RightToLeft.No
                };
                Controls.Add(t); y += 34; return t;
            }

            L("مفتاح جيميناي — لو سايبه زي ما هو، التطبيق بيستخدم المفتاح المدمج");
            _gemini = KeyBox(_maskGemini);
            L("مفتاح NVIDIA الأول");
            _nv1 = KeyBox(_maskNv1);
            L("مفتاح NVIDIA التاني");
            _nv2 = KeyBox(_maskNv2);
            L("توكن GitHub (ريبو mark-builder)");
            _gh = KeyBox(_maskGh);
            L("الموديل");
            _model = T(app.Cfg.Model);
            L("اسم الصوت");
            _voice = T(app.Cfg.Voice);
            L("مدة السكوت قبل نهاية الكلام (مللي ثانية)");
            _silence = T(app.Cfg.SilenceMs.ToString());

            L("المايك");
            _mic = new ComboBox
            {
                Location = new Point(20, y), Width = 540, DropDownStyle = ComboBoxStyle.DropDownList,
                BackColor = Color.FromArgb(26, 26, 30), ForeColor = Color.White
            };
            _mic.Items.Add("الافتراضي");
            foreach (var d in AudioIn.Devices()) _mic.Items.Add(d);
            _mic.SelectedIndex = Math.Max(0, Math.Min(_mic.Items.Count - 1, app.Cfg.MicDevice + 1));
            Controls.Add(_mic); y += 40;

            _voiceOn = new CheckBox { Text = "الصوت شغال (مارك بيتكلم)", Location = new Point(20, y), AutoSize = true, Checked = app.Cfg.VoiceEnabled, ForeColor = Color.FromArgb(200, 190, 160) };
            Controls.Add(_voiceOn); y += 28;
            _filter = new CheckBox { Text = "تنقية صوت المايك", Location = new Point(20, y), AutoSize = true, Checked = app.Cfg.NoiseSuppression, ForeColor = Color.FromArgb(200, 190, 160) };
            Controls.Add(_filter); y += 28;
            _half = new CheckBox { Text = "ما يسمعش وهو بيتكلم (يمنع إنه يقطع كلام نفسه)", Location = new Point(20, y), AutoSize = true, Checked = app.Cfg.HalfDuplex, ForeColor = Color.FromArgb(200, 190, 160) };
            Controls.Add(_half); y += 38;

            var save = new Button
            {
                Text = "حفظ", Location = new Point(20, y), Size = new Size(150, 40),
                FlatStyle = FlatStyle.Flat, BackColor = Color.FromArgb(30, 28, 22), ForeColor = Color.FromArgb(230, 210, 150)
            };
            save.Click += (s, e) => Save();
            Controls.Add(save);

            var close = new Button
            {
                Text = "قفل", Location = new Point(190, y), Size = new Size(150, 40),
                FlatStyle = FlatStyle.Flat, BackColor = Color.FromArgb(30, 28, 22), ForeColor = Color.FromArgb(230, 210, 150)
            };
            close.Click += (s, e) => Close();
            Controls.Add(close);

            var quit = new Button
            {
                Text = "إغلاق مارك", Location = new Point(360, y), Size = new Size(150, 40),
                FlatStyle = FlatStyle.Flat, BackColor = Color.FromArgb(38, 22, 22), ForeColor = Color.FromArgb(235, 180, 180)
            };
            quit.Click += (s, e) => Program.Quit(_app);
            Controls.Add(quit);

            var timer = new Timer { Interval = 800 };
            timer.Tick += (s, e) => RefreshStatus();
            timer.Start();
            RefreshStatus();
            FormClosed += (s, e) => timer.Stop();
        }

        Label StatusLine(ref int y)
        {
            var l = new Label
            {
                Location = new Point(20, y), Size = new Size(545, 22), AutoSize = false,
                Font = Fonts.Get(12.5f, true), ForeColor = Color.FromArgb(180, 180, 180)
            };
            Controls.Add(l); y += 24;
            return l;
        }

        void RefreshStatus()
        {
            try
            {
                bool conn = _app.Connected;
                _stGemini.Text = conn
                    ? "جيميناي: متصل ✓  ·  " + _app.ModelName
                    : "جيميناي: مش متصل ✗" + (string.IsNullOrWhiteSpace(_app.LastError) ? "" : "  ·  " + _app.LastError);
                _stGemini.ForeColor = conn ? Color.FromArgb(92, 227, 154) : Color.FromArgb(235, 90, 90);

                _stMic.Text = _app.MicOpen
                    ? "المايك: شغال ✓  ·  " + _app.MicName
                    : "المايك: واقف ✗";
                _stMic.ForeColor = _app.MicOpen ? Color.FromArgb(92, 227, 154) : Color.FromArgb(235, 90, 90);

                _stSpk.Text = _app.SpeakerOpen ? "السماعة: شغالة ✓" : "السماعة: مش راضية تفتح ✗";
                _stSpk.ForeColor = _app.SpeakerOpen ? Color.FromArgb(92, 227, 154) : Color.FromArgb(235, 90, 90);
            }
            catch { }
        }

        void Save()
        {
            var c = _app.Cfg;
            // a field still showing the masked built-in means "keep using the built-in"
            c.GeminiKey = _gemini.Text.Trim() == _maskGemini ? "" : _gemini.Text.Trim();
            c.NvidiaKey1 = _nv1.Text.Trim() == _maskNv1 ? "" : _nv1.Text.Trim();
            c.NvidiaKey2 = _nv2.Text.Trim() == _maskNv2 ? "" : _nv2.Text.Trim();
            c.GithubToken = _gh.Text.Trim() == _maskGh ? "" : _gh.Text.Trim();
            c.Model = string.IsNullOrWhiteSpace(_model.Text) ? "models/gemini-3.8-live" : _model.Text.Trim();
            c.Voice = string.IsNullOrWhiteSpace(_voice.Text) ? "Fenrir" : _voice.Text.Trim();
            if (int.TryParse(_silence.Text, out int ms)) c.SilenceMs = Math.Max(200, Math.Min(2000, ms));
            c.VoiceEnabled = _voiceOn.Checked;
            c.NoiseSuppression = _filter.Checked;
            c.HalfDuplex = _half.Checked;
            c.MicDevice = _mic.SelectedIndex - 1;
            c.Save();
            _app.SetVoice(c.VoiceEnabled);
            _app.SetSuppress(c.NoiseSuppression);
            _app.SetHalfDuplex(c.HalfDuplex);
            Log.W("settings saved (keys not logged)");
            MessageBox.Show("اتحفظ. لو غيّرت المايك أو الموديل، اقفل مارك وافتحه تاني.", "مارك", MessageBoxButtons.OK, MessageBoxIcon.Information);
            Close();
        }
    }
}
