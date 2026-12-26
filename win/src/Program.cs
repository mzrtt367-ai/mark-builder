using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Linq;
using System.Threading;
using System.Windows.Forms;

namespace Mark
{
    static class Program
    {
        static Mutex _mutex;

        [STAThread]
        static void Main(string[] args)
        {
            try { Application.SetHighDpiMode(HighDpiMode.PerMonitorV2); } catch { }
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);

            var cfg = Config.Load();
            Log.Init(Config.Dir);
            Log.RegisterSecret(cfg.KeyGemini);
            Log.RegisterSecret(cfg.KeyNv1);
            Log.RegisterSecret(cfg.KeyNv2);
            Log.RegisterSecret(cfg.KeyGithub);
            Fonts.Init();
            Log.W("mark starting: " + Environment.OSVersion + " 64bit=" + Environment.Is64BitProcess);

            bool ci = args.Any(a => a.Equals("--ci", StringComparison.OrdinalIgnoreCase));

            if (args.Any(a => a.Equals("--ci-start", StringComparison.OrdinalIgnoreCase)))
            {
                // proves the real startup path (config, log, fonts, WinForms) does not crash, then exits
                Log.W("ci-start: init ok, exiting");
                Console.WriteLine("CI-START OK  version=" + typeof(Program).Assembly.GetName().Version);
                Environment.Exit(0);
            }

            if (args.Any(a => a.Equals("--selftest", StringComparison.OrdinalIgnoreCase))) { SelfTest(cfg, ci); return; }
            if (args.Any(a => a.Equals("--preview", StringComparison.OrdinalIgnoreCase))) { Preview(); return; }

            bool first;
            _mutex = new Mutex(true, "MarkDesktopAgent_9F31", out first);
            if (!first)
            {
                MessageBox.Show("مارك شغال بالفعل.", "مارك", MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }

            Application.ThreadException += (s, e) => { Log.E("ui", e.Exception); MessageBox.Show("حصل خطأ: " + e.Exception.Message + "\n\nالتفاصيل في اللوج.", "مارك"); };
            AppDomain.CurrentDomain.UnhandledException += (s, e) => Log.E("domain", e.ExceptionObject as Exception ?? new Exception("unknown"));

            var app = new App(cfg);
            var widget = new WidgetForm(app);
            app.Widget = widget;

            app.Tray = new NotifyIcon
            {
                Icon = LoadIcon(),
                Visible = true,
                Text = "مارك"
            };
            var menu = new ContextMenuStrip();
            menu.Items.Add("تشغيل / إيقاف (Ctrl+Alt+Space)", null, (s, e) => app.ToggleArmed());
            menu.Items.Add("الإعدادات", null, (s, e) => { using var f = new SettingsForm(app); f.ShowDialog(); });
            menu.Items.Add("افتح مجلد البيانات", null, (s, e) => Process.Start("explorer.exe", Config.Dir));
            menu.Items.Add(new ToolStripSeparator());
            menu.Items.Add("شغّل كمسؤول (للتحكم في برامج محمية)", null, (s, e) => RelaunchElevated());
            menu.Items.Add(new ToolStripSeparator());
            menu.Items.Add("خروج", null, (s, e) => Quit(app));
            app.Tray.ContextMenuStrip = menu;
            app.Tray.DoubleClick += (s, e) => widget.Visible = !widget.Visible;

            widget.Show();
            widget.RegisterHotkey(cfg.HotkeyStop, () => app.ToggleArmed());
            app.Start();
            Log.W("mark ready");

            Application.Run(widget);
            app.Shutdown();
        }

        static Icon LoadIcon()
        {
            try
            {
                using var s = typeof(Program).Assembly.GetManifestResourceStream("Mark.assets.mark.ico");
                if (s != null) return new Icon(s);
            }
            catch { }
            return SystemIcons.Application;
        }

        /// <summary>Quit that always quits: graceful shutdown on a worker, hard exit after 2 s.</summary>
        public static void Quit(App app)
        {
            Log.W("quit requested");
            try { if (app.Tray != null) app.Tray.Visible = false; } catch { }
            var t = new Thread(() =>
            {
                try { app.Shutdown(); } catch (Exception ex) { Log.E("quit.shutdown", ex); }
                Log.W("quit: exiting");
                Environment.Exit(0);
            }) { IsBackground = true, Name = "quit" };
            t.Start();
            if (!t.Join(2000))
            {
                Log.W("quit: graceful path took too long, forcing exit");
                Environment.Exit(0);
            }
        }

        static void RelaunchElevated()
        {
            try
            {
                var exe = Process.GetCurrentProcess().MainModule.FileName;
                Process.Start(new ProcessStartInfo(exe) { UseShellExecute = true, Verb = "runas" });
                Application.Exit();
            }
            catch (Exception ex) { Log.E("elevate", ex); }
        }

        // ---------------- selftest ----------------
        static void SelfTest(Config cfg, bool ci)
        {
            var sb = new System.Text.StringBuilder();
            void Line(string s) { sb.AppendLine(s); Log.W("selftest: " + s); }

            Line("Mark self-test  " + DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss"));
            Line("Windows: " + Environment.OSVersion.VersionString + "  64-bit process: " + Environment.Is64BitProcess);
            Line("Screen: " + Screen.Bounds.Width + "x" + Screen.Bounds.Height);

            var devs = AudioIn.Devices();
            Line("Microphones found: " + devs.Count);
            foreach (var d in devs) Line("  - " + d);

            var mic = new AudioIn();
            int blocks = 0; double peak = 0;
            mic.OnAudio += (data, n) => { blocks++; double r = Dsp.Levels.Rms(data, n); if (r > peak) peak = r; };
            bool micOk = mic.Start(cfg.MicDevice);
            Line("Microphone open at 16000 Hz mono PCM16: " + micOk + " (" + mic.DeviceName + ")");
            Line("Capture mode: " + mic.Mode);
            Thread.Sleep(1500);
            mic.Stop();
            Line("Mic blocks received in 1.5 s: " + blocks + "  (expect about 30)");
            Line("Mic peak level: " + peak.ToString("F4") + (peak > 0.0005 ? "  (it hears something)" : "  (silence - is the mic muted?)"));

            var spk = new AudioOut();
            bool spkOk = spk.Start();
            Line("Speaker open at 24000 Hz mono PCM16: " + spkOk);
            if (spkOk)
            {
                var tone = new byte[24000 * 2 / 2];
                for (int i = 0; i < tone.Length / 2; i++)
                {
                    short v = (short)(2500 * Math.Sin(2 * Math.PI * 660 * i / 24000.0));
                    tone[i * 2] = (byte)(v & 0xFF); tone[i * 2 + 1] = (byte)((v >> 8) & 0xFF);
                }
                spk.Play(tone);
                Thread.Sleep(600);
            }
            spk.Dispose();

            try
            {
                var sw = Stopwatch.StartNew();
                var jpeg = Screen.CaptureJpeg(out int w, out int h, out double sc);
                Line($"Screen capture: {w}x{h} at scale {sc:F2}, {jpeg.Length / 1024} KB, {sw.ElapsedMilliseconds} ms");
            }
            catch (Exception ex) { Line("Screen capture FAILED: " + ex.Message); }

            Line("Focused control class: " + (string.IsNullOrEmpty(Sys.ActiveClassName()) ? "(none)" : Sys.ActiveClassName()));
            Line("Focused control looks like a password box: " + Sys.FocusLooksLikePassword());
            Line("Windows visible: " + Sys.Windows().Count);

            try
            {
                var live = new GeminiSession(cfg);
                bool ready = false; long t0 = Environment.TickCount64;
                live.OnReady += () => { ready = true; };
                var t = live.ConnectAsync().GetAwaiter().GetResult();
                for (int i = 0; i < 100 && !ready; i++) Thread.Sleep(100);
                Line("Gemini connect: " + (t && ready ? "OK" : "FAILED") + "  ready after " + (Environment.TickCount64 - t0) + " ms, model " + cfg.Model);
                live.Dispose();
            }
            catch (Exception ex) { Line("Gemini connect FAILED: " + ex.Message); }

            string path = Path.Combine(Config.Dir, "selftest.log");
            try { File.WriteAllText(path, sb.ToString()); } catch { }
            Console.WriteLine(sb.ToString());
            if (!ci)
            {
                try { Process.Start("notepad.exe", path); } catch { }
                MessageBox.Show("خلص الفحص. اتفتح ملف النتيجة: " + path, "مارك - فحص", MessageBoxButtons.OK, MessageBoxIcon.Information);
            }
            else
            {
                // also drop a copy next to the exe so CI can collect it easily
                try
                {
                    var beside = Path.Combine(AppContext.BaseDirectory, "selftest.log");
                    File.WriteAllText(beside, sb.ToString());
                    Console.WriteLine("SELFTEST LOG: " + beside);
                }
                catch { }
            }
        }

        // ---------------- preview ----------------
        static void Preview()
        {
            int s = 3, w = 240 * s, h = 150 * s;
            using var bmp = new Bitmap(w * 3, h, PixelFormat.Format32bppArgb);
            using (var g = Graphics.FromImage(bmp))
            {
                g.Clear(Color.FromArgb(18, 18, 20));
                g.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
                var states = new[] { MarkState.Halted, MarkState.Listening, MarkState.Acting };
                for (int i = 0; i < states.Length; i++)
                {
                    var st = states[i];
                    int size = (st == MarkState.Listening || st == MarkState.Acting ? 96 : 72) * s;
                    var r = new RectangleF(i * w + (w - size) / 2f, (h - size) / 2f, size, size);
                    using var path = Draw.Round(r, size * 0.25f);
                    using var bg = new System.Drawing.Drawing2D.LinearGradientBrush(r, Color.FromArgb(36, 29, 16), Color.FromArgb(10, 10, 12), 68f);
                    g.FillPath(bg, path);
                    using var pen = new Pen(Color.FromArgb(150, Draw.Gold), Math.Max(1f, size / 64f));
                    g.DrawPath(pen, path);
                    var ring = new RectangleF(r.X + size * 0.05f, r.Y + size * 0.05f, r.Width - size * 0.1f, r.Height - size * 0.1f);
                    Color c = st == MarkState.Acting ? Draw.Green : (st == MarkState.Halted ? Draw.Red : Draw.Gold);
                    using (var tr = new Pen(Color.FromArgb(38, Draw.Gold), Math.Max(1.6f, size / 34f))) g.DrawEllipse(tr, ring);
                    using (var p2 = new Pen(c, Math.Max(1.8f, size / 30f)) { StartCap = System.Drawing.Drawing2D.LineCap.Round, EndCap = System.Drawing.Drawing2D.LineCap.Round })
                        g.DrawArc(p2, ring, -90, st == MarkState.Acting ? 360 : (st == MarkState.Halted ? 0 : 210));
                    float pad = size * 0.26f;
                    var sr = new RectangleF(r.X + pad, r.Y + pad - size * 0.03f, size - pad * 2, size - pad * 2);
                    using (var spark = Draw.Spark(sr))
                    using (var fill = Draw.GoldBrush(sr))
                        g.FillPath(fill, spark);
                }
            }
            string dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads");
            string file = Path.Combine(dir, "mark-widget-preview.png");
            try { bmp.Save(file, ImageFormat.Png); Process.Start("explorer.exe", file); } catch { }
        }
    }
}
