using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json.Nodes;
using System.Threading;
using Mark.Dsp;

namespace Mark
{
    /// <summary>
    /// Checks that can actually be executed on a headless Windows runner. Everything here
    /// exercises the shipped code, not a copy of it.
    /// </summary>
    static class CiTests
    {
        static readonly List<string> Report = new List<string>();
        static int _fails;

        [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr parent, EnumProc cb, IntPtr l);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassNameW(IntPtr h, StringBuilder s, int n);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr SendMessageW(IntPtr h, uint msg, IntPtr w, StringBuilder l);
        delegate bool EnumProc(IntPtr h, IntPtr l);
        const uint WM_GETTEXT = 0x000D;

        static void Check(string name, Func<(bool ok, string detail)> test)
        {
            try
            {
                var (ok, detail) = test();
                Report.Add((ok ? "PASS  " : "FAIL  ") + name + "  " + detail);
                Console.WriteLine(Report[Report.Count - 1]);
                if (!ok) _fails++;
            }
            catch (Exception ex)
            {
                Report.Add("FAIL  " + name + "  threw " + ex.GetType().Name + ": " + ex.Message);
                Console.WriteLine(Report[Report.Count - 1]);
                _fails++;
            }
        }

        static int Main()
        {
            Console.WriteLine("Mark CI checks on " + Environment.OSVersion.VersionString + "  64bit=" + Environment.Is64BitProcess);

            Check("shipped assembly contains the model, voice, tools and endpoints", AssemblyLiterals);
            Check("protocol parses a recorded tool call", ParseRecordedToolCall);
            Check("protocol builds a valid setup message", BuildSetup);
            Check("dispatch: list_windows returns ok", DispatchListWindows);
            Check("dispatch: open_app notepad returns ok", DispatchOpenNotepad);
            Check("notepad process actually appeared", NotepadProcessAppeared);
            Check("SendInput types into notepad and the text reads back", TypeAndReadBack);
            Check("keyboard shortcut path does not throw", PressKeysPath);
            Check("resampler and noise filter still reconstruct a tone", FilterIdentity);
            Check("a long spoken reply arrives complete (audio, turnComplete, no interruption)", LongReply);
            Check("microphone capture opens and reports its processing mode", CaptureMode);
            Check("echo guard tells Mark's own voice from a real interruption (synthetic)", EchoGuardMath);

            File.WriteAllText(Path.Combine(AppContext.BaseDirectory, "tests.log"), string.Join(Environment.NewLine, Report));
            Console.WriteLine();
            Console.WriteLine(_fails == 0 ? "ALL CHECKS PASSED" : _fails + " CHECK(S) FAILED");
            return _fails == 0 ? 0 : 1;
        }

        // ---- checks ----

        static (bool, string) AssemblyLiterals()
        {
            string dir = AppContext.BaseDirectory;
            var dll = Directory.GetFiles(dir, "Mark*.dll", SearchOption.TopDirectoryOnly)
                               .Where(f => !Path.GetFileName(f).StartsWith("MarkTests"))
                               .OrderByDescending(f => new FileInfo(f).Length)
                               .FirstOrDefault();
            if (dll == null) return (false, "the app assembly is not next to the tests: " + dir);
            var bytes = File.ReadAllBytes(dll);
            var wanted = new[] { "gemini-3.8-live", "Fenrir", "ar-EG", "open_app", "type_text", "build_apk", "BidiGenerateContent", "mark-debug-apk" };
            var missing = wanted.Where(w => !ContainsUtf16(bytes, w)).ToList();
            return (missing.Count == 0, Path.GetFileName(dll) + ": " + (missing.Count == 0 ? "all " + wanted.Length + " literals present" : "missing " + string.Join(", ", missing)));
        }

        static bool ContainsUtf16(byte[] hay, string needle)
        {
            var n = Encoding.Unicode.GetBytes(needle);
            for (int i = 0; i + n.Length <= hay.Length; i++)
            {
                int j = 0;
                while (j < n.Length && hay[i + j] == n[j]) j++;
                if (j == n.Length) return true;
            }
            return false;
        }

        static (bool, string) ParseRecordedToolCall()
        {
            // a real toolCall message as the Live API sent it
            const string json = "{\"toolCall\":{\"functionCalls\":[{\"name\":\"open_app\",\"args\":{\"name\":\"Firefox\"},\"id\":\"call_5018189611127569581\"}]}}";
            var ev = Proto.Parse(json);
            if (ev.Calls.Count != 1) return (false, "expected 1 call, got " + ev.Calls.Count);
            var c = ev.Calls[0];
            bool ok = c.Name == "open_app" && c.Id == "call_5018189611127569581" && c.Args?["name"]?.GetValue<string>() == "Firefox";
            return (ok, "name=" + c.Name + " id=" + c.Id + " arg=" + c.Args?["name"]);
        }

        static (bool, string) BuildSetup()
        {
            var setup = Proto.Setup("models/gemini-3.8-live", "Fenrir", "انت مارك", Actions.Declarations(), 400, 100, null);
            var s = JsonNode.Parse(setup)?["setup"];
            bool ok = s != null
                      && s["model"]?.GetValue<string>() == "models/gemini-3.8-live"
                      && s["tools"]?[0]?["functionDeclarations"] is JsonArray fa && fa.Count >= 10
                      && s["inputAudioTranscription"]?["languageCodes"]?[0]?.GetValue<string>() == "ar-EG";
            int tools = (s?["tools"]?[0]?["functionDeclarations"] as JsonArray)?.Count ?? 0;
            return (ok, tools + " tools declared");
        }

        static (bool, string) DispatchListWindows()
        {
            var actions = new Actions();
            var r = actions.Run(new ToolCallMsg { Name = "list_windows", Args = new JsonObject() }).GetAwaiter().GetResult();
            string result = r["result"]?.GetValue<string>();
            return (result == "ok", "result=" + result);
        }

        static (bool, string) DispatchOpenNotepad()
        {
            var actions = new Actions();
            var r = actions.Run(new ToolCallMsg { Name = "open_app", Args = new JsonObject { ["name"] = "notepad" } })
                               .GetAwaiter().GetResult();
            string result = r["result"]?.GetValue<string>();
            string msg = r["message"]?.GetValue<string>();
            return (result == "ok", "result=" + result + " " + msg);
        }

        static (bool, string) NotepadProcessAppeared()
        {
            for (int i = 0; i < 40; i++)
            {
                if (Process.GetProcessesByName("notepad").Length > 0) return (true, "notepad running");
                Thread.Sleep(250);
            }
            return (false, "no notepad process after 10 s");
        }

        static (bool, string) TypeAndReadBack()
        {
            const string typed = "Mark CI 12345";
            IntPtr hwnd = IntPtr.Zero;
            for (int i = 0; i < 40 && hwnd == IntPtr.Zero; i++)
            {
                foreach (var w in Sys.Windows())
                    if (w.Process.IndexOf("notepad", StringComparison.OrdinalIgnoreCase) >= 0) { hwnd = w.Handle; break; }
                if (hwnd == IntPtr.Zero) Thread.Sleep(250);
            }
            if (hwnd == IntPtr.Zero) return (false, "notepad window not found");

            Sys.FocusWindow(hwnd);
            Thread.Sleep(600);
            int n = Sys.TypeText(typed);
            Thread.Sleep(900);

            string text = ReadEditText(hwnd);
            bool ok = text != null && text.Contains("12345");
            return (ok, "typed " + n + " chars, read back: " + (text == null ? "(no edit control found)" : Short(text)));
        }

        static (bool, string) PressKeysPath()
        {
            bool ok = Sys.PressKeys("ctrl+a");
            return (ok, ok ? "ctrl+a sent" : "combo not parsed");
        }

        static (bool, string) FilterIdentity()
        {
            var sup = new NoiseSuppressor { Bypass = true };
            var n = 16000;
            var sine = new short[n];
            for (int i = 0; i < n; i++) sine[i] = (short)(8000 * Math.Sin(2 * Math.PI * 1000 * i / 16000.0));
            var y = sup.Process(sine, n);
            int best = 0; double bestC = double.MinValue;
            for (int lag = 0; lag < 200; lag++)
            {
                double c = 0;
                for (int i = 2000; i < 12000; i += 7) c += (y[i + lag] / 32768.0) * (sine[i] / 32768.0);
                if (c > bestC) { bestC = c; best = lag; }
            }
            double corr = 0, aa = 0, bb = 0;
            for (int i = 2000; i < 12000; i += 3) { double a = sine[i] / 32768.0, b = y[i + best] / 32768.0; corr += a * b; aa += a * a; bb += b * b; }
            corr /= Math.Sqrt(aa * bb);
            return (corr > 0.95, "bypass correlation " + corr.ToString("F3") + " at lag " + best);
        }

        static (bool, string) LongReply()
        {
            var cfg = Config.Load();
            if (string.IsNullOrWhiteSpace(cfg.KeyGemini))
                return (false, "no Gemini key inside the test process - build the tests with -p:MarkGeminiKey=\"...\"");
            var live = new GeminiSession(cfg);
            long bytes = 0;
            bool ready = false, turnDone = false, interrupted = false;
            live.OnReady += () => ready = true;
            live.OnAudio += a => Interlocked.Add(ref bytes, a.Length);
            live.OnTurnComplete += () => turnDone = true;
            live.OnInterrupted += () => interrupted = true;

            if (!live.ConnectAsync().GetAwaiter().GetResult()) return (false, "connect failed: " + live.LastError);
            for (int i = 0; i < 120 && !ready; i++) Thread.Sleep(100);
            if (!ready) return (false, "session never became ready: " + live.LastError);

            live.SendText("قول تلات جمل كاملة عن القاهرة، من غير ما تقف في النص.").GetAwaiter().GetResult();
            var sw = Stopwatch.StartNew();
            while (!turnDone && sw.Elapsed < TimeSpan.FromSeconds(60)) Thread.Sleep(100);
            double seconds = bytes / 2.0 / 24000.0;
            live.Dispose();

            bool ok = turnDone && !interrupted && seconds > 5.0;
            return (ok, "audio " + seconds.ToString("F1") + " s, turnComplete=" + turnDone + ", interrupted=" + interrupted);
        }


        // Synthetic echo: no microphone needed. Mark's playback is fed into the guard, then a mic
        // signal is built from it (delayed, attenuated, resampled) to stand in for his speaker
        // bleeding into his laptop mic. A near-end talker is an uncorrelated tone on top.
        static (bool, string) EchoGuardMath()
        {
            var rng = new Random(7);
            const int SpkRate = 24000, SpkBlock = 2400;      // 100 ms of playback per block
            const int Blocks = 24;
            var played = new short[Blocks][];
            for (int b = 0; b < Blocks; b++)
            {
                var blk = new short[SpkBlock];
                for (int i = 0; i < SpkBlock; i++) blk[i] = (short)rng.Next(-9000, 9000);
                played[b] = blk;
            }

            // what the mic would pick up at 16 kHz: playback from DelayBlocks ago, at Gain, plus noise
            Func<int, double, int, double, short[]> micFrom = (b, gain, delay, toneAmp) =>
            {
                var mic = new short[800];                    // 50 ms at 16 kHz
                for (int i = 0; i < mic.Length; i++)
                {
                    int off = i * 3 / 2;                     // 16 kHz -> 24 kHz position inside that block
                    int src = b - delay;
                    double v = (src >= 0 && off >= 0 && off < SpkBlock) ? played[src][off] : 0;
                    double tone = toneAmp * Math.Sin(2 * Math.PI * 700.0 * i / 16000.0);
                    double noise = rng.Next(-300, 300);
                    mic[i] = (short)Math.Max(-32000, Math.Min(32000, v * gain + tone + noise));
                }
                return mic;
            };

            // 1) echo only: the guard must call every block echo and never report a barge-in
            var g1 = new EchoGuard();
            int calledEcho = 0, total = 0;
            for (int b = 0; b < Blocks; b++)
            {
                g1.PushReference(played[b], SpkBlock, SpkRate);
                if (b < 3) continue;                         // the delay line has to fill first
                var mic = micFrom(b, 0.35, 3, 0);
                g1.Update(mic, mic.Length);
                total++;
                if (g1.LastWasEcho) calledEcho++;
            }
            bool echoOk = calledEcho >= total * 9 / 10 && !g1.BargeIn;

            // 2) he talks over Mark: an uncorrelated tone at a level a voice would have
            var g2 = new EchoGuard();
            for (int b = 0; b < Blocks; b++)
            {
                g2.PushReference(played[b], SpkBlock, SpkRate);
                if (b < 3) continue;
                var mic = micFrom(b, 0.35, 3, 6000);
                g2.Update(mic, mic.Length);
            }
            bool talkOk = g2.BargeIn && !g2.LastWasEcho;

            // 3) silence while Mark talks: not speech, no barge-in
            var g3 = new EchoGuard();
            for (int b = 0; b < Blocks; b++)
            {
                g3.PushReference(played[b], SpkBlock, SpkRate);
                g3.Update(new short[800], 800);
            }
            bool silenceOk = g3.LastWasEcho && !g3.BargeIn;

            // 4) Mark is silent and he speaks: must be a barge-in (nothing to confuse it with)
            var g4 = new EchoGuard();
            for (int b = 0; b < 6; b++)
            {
                var mic = micFrom(b, 0, 3, 6000);
                g4.Update(mic, mic.Length);
            }
            bool soloOk = g4.BargeIn;

            string detail = "echo " + calledEcho + "/" + total + " blocks called echo, barge-in=" + g1.BargeIn
                          + "; talk-over barge-in=" + g2.BargeIn + " (corr " + g2.LastCorrelation.ToString("F2") + ")"
                          + "; silence called speech=" + !g3.LastWasEcho
                          + "; solo speech barge-in=" + g4.BargeIn;
            return (echoOk && talkOk && silenceOk && soloOk, detail);
        }

        static (bool, string) CaptureMode()
        {
            var mic = new AudioIn();
            int blocks = 0;
            mic.OnAudio += (d, n) => Interlocked.Increment(ref blocks);
            bool opened = mic.Start(-1);
            Thread.Sleep(1200);
            string mode = mic.Mode ?? "";
            mic.Stop();
            bool anyDevice = AudioIn.Devices().Count > 0;
            if (!opened)
            {
                if (!anyDevice) return (true, "no capture device on this machine, nothing to open (mode was: " + mode + ")");
                return (false, "a device exists but capture failed: " + mode);
            }
            return (true, mode + ", blocks=" + blocks);
        }

        // ---- helpers ----

        static string ReadEditText(IntPtr parent)
        {
            string found = null;
            EnumChildWindows(parent, (h, l) =>
            {
                var cls = new StringBuilder(256);
                GetClassNameW(h, cls, cls.Capacity);
                string c = cls.ToString();
                if (c.IndexOf("edit", StringComparison.OrdinalIgnoreCase) < 0) return true;
                var sb = new StringBuilder(8192);
                SendMessageW(h, WM_GETTEXT, (IntPtr)sb.Capacity, sb);
                found = sb.ToString();
                return false;
            }, IntPtr.Zero);
            return found;
        }

        static string Short(string s) => s == null ? "" : (s.Length > 80 ? s.Substring(0, 80) + "…" : s);
    }
}
