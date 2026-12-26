using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace Mark
{
    public enum MarkState { Offline, Halted, Listening, Thinking, Acting, MicDead }

    /// <summary>Wires the microphone, the Live session, the actions and the window together.</summary>
    public sealed class App
    {
        public readonly Config Cfg;
        readonly GeminiSession _live;
        readonly AudioIn _mic = new AudioIn();
        readonly AudioOut _spk = new AudioOut();
        readonly Actions _actions;
        readonly ApkBuilder _apk;
        readonly object _heardLock = new object();

        public WidgetForm Widget;
        public PanelForm Panel;
        public NotifyIcon Tray;

        public volatile bool Armed = true;
        public volatile bool Halted;
        public MarkState State = MarkState.Offline;
        public string HeardText = "";
        public string LastAction = "";
        public string LastResult = "";
        public string LastError = "";
        public string StatusLine = "بوصّل…";
        public readonly List<string> Recent = new List<string>();
        public double LatAudioMs = -1, LatActionMs = -1;
        public bool SpeakerOpen { get; private set; }
        public bool Connected => _live.Ready;
        public string ModelName => _live.ModelInUse ?? Cfg.Model;

        long _turnAudioAt, _turnToolAt;
        long _lastInputTicks;
        long _lastConnectAttempt;
        readonly StringBuilder _heard = new StringBuilder();
        volatile bool _acting;
        volatile bool _turnActive;      // model is generating/speaking this turn
        long _turnEndedAt;
        public long GatedBlocks, SentBlocks;
        readonly EchoGuard _echo = new EchoGuard();
        public EchoGuard Echo => _echo;
        public bool MicGatedNow => Cfg.HalfDuplex && (_turnActive || _spk.Speaking || (Environment.TickCount64 - _turnEndedAt) < 250);
        System.Threading.Timer _health;

        public App(Config cfg)
        {
            Cfg = cfg;
            Armed = cfg.Armed;
            _live = new GeminiSession(cfg);
            _apk = new ApkBuilder(cfg);
            _actions = new Actions
            {
                Confirm = ConfirmUi,
                Halted = () => Halted,
                Screenshot = ScreenshotForModel,
                Apk = _apk
            };
            _actions.FrameSender = async jpeg => { if (_live.Ready) await _live.SendVideo(jpeg); };
            _apk.Progress = msg => { LastAction = msg; StatusLine = msg; };
        }

        public void Start()
        {
            SpeakerOpen = _spk.Start();
            _spk.Muted = !Cfg.VoiceEnabled;
            if (!SpeakerOpen) SetError("السماعة مش راضية تفتح");

            _live.OnReady += () =>
            {
                LastError = "";
                StatusLine = "جاهز";
                Log.W("app: session ready");
            };
            _live.OnConnection += up =>
            {
                if (!up) { StatusLine = "الاتصال اتقطع"; }
            };
            _live.OnProblem += line => { StatusLine = line; };
            _live.OnAudio += pcm => { _turnActive = true; _spk.Play(pcm); NoteFirstAudio(); };
            _live.OnInterrupted += () =>
            {
                if (Cfg.HalfDuplex)
                {
                    // with the mic closed during playback nothing he says can reach the server,
                    // so an interrupt here is our own voice coming back - ignore it
                    Log.W("gate: ignored an interrupt while half-duplex");
                    return;
                }
                if (_echo.LastWasEcho)
                {
                    // gate off: the mic is open, but what the guard just heard matches our own
                    // playback, so this "interrupt" is Mark hearing himself
                    Log.W("gate: ignored an interrupt that was our own voice (corr " + _echo.LastCorrelation.ToString("F2") + ")");
                    return;
                }
                _spk.Flush();
            };
            _live.OnTurnComplete += () => { _turnActive = false; _turnEndedAt = Environment.TickCount64; };
            _live.OnInputText += OnHeard;
            _live.OnOutputText += t => { if (!string.IsNullOrWhiteSpace(t)) Log.W("MODEL: " + t); };
            _live.OnToolCalls += OnToolCalls;

            _spk.OnFed += (pcm, n) => _echo.PushReference(pcm, n, _spk.Rate);
            _mic.Suppress = Cfg.NoiseSuppression;
            _mic.OnAudio += OnMicAudio;
            if (!_mic.Start(Cfg.MicDevice))
                SetError("المايك مش راضي يفتح — جرّب الإعدادات واختار مايك تاني");
            else
                Log.W("mic: open on " + _mic.DeviceName);

            _lastConnectAttempt = Environment.TickCount64;
            _ = Task.Run(async () =>
            {
                if (!await _live.ConnectAsync())
                    SetError("جيميناي مش متصل: " + Trim(_live.LastError));
            });

            _health = new System.Threading.Timer(_ => HealthTick(), null, 2500, 2500);
        }

        static string Trim(string s) => string.IsNullOrWhiteSpace(s) ? "سبب غير معروف" : (s.Length > 90 ? s.Substring(0, 90) : s);

        void SetError(string arabic)
        {
            LastError = arabic;
            StatusLine = arabic;
            Log.W("ERROR: " + arabic);
        }

        /// <summary>Keeps the mic and the session alive; never leaves the widget looking alive when they are not.</summary>
        void HealthTick()
        {
            try
            {
                if (!Halted)
                {
                    if (!_mic.MicOpen)
                    {
                        Log.W("health: mic closed, reopening");
                        if (!_mic.Restart()) SetError("المايك واقف ومش راضي يرجع");
                        else LastError = "";
                    }
                    else if (_mic.Stale)
                    {
                        Log.W("health: mic stale (no buffers for 3 s), restarting");
                        if (!_mic.Restart()) SetError("المايك بيسكت ومش راضي يرجع");
                        else LastError = "";
                    }
                }

                if (!_live.Ready && !_live.Connecting &&
                    Environment.TickCount64 - _lastConnectAttempt > 8000)
                {
                    _lastConnectAttempt = Environment.TickCount64;
                    Log.W("health: session down, reconnecting");
                    _ = Task.Run(async () =>
                    {
                        if (!await _live.ConnectAsync())
                            SetError("جيميناي مش متصل: " + Trim(_live.LastError));
                    });
                }
            }
            catch (Exception ex) { Log.E("health", ex); }
        }

        void OnMicAudio(short[] data, int count)
        {
            if (Halted || !_live.Ready) return;
            _echo.Update(data, count);
            if (Cfg.HalfDuplex && (_turnActive || _spk.Speaking || (Environment.TickCount64 - _turnEndedAt) < 250))
            {
                GatedBlocks++;
                return;   // never let Mark's own voice reach the model as a barge-in
            }
            if (!Cfg.HalfDuplex && _echo.LastWasEcho)
            {
                GatedBlocks++;
                return;   // gate off, but this block is our own playback coming back through the mic
            }
            SentBlocks++;
            var bytes = new byte[count * 2];
            Buffer.BlockCopy(data, 0, bytes, 0, bytes.Length);
            _ = _live.SendAudio(bytes);
        }

        void OnHeard(string fragment)
        {
            lock (_heardLock)
            {
                long now = DateTime.UtcNow.Ticks;
                if (now - _lastInputTicks > TimeSpan.FromSeconds(1.2).Ticks) _heard.Clear();
                _lastInputTicks = now;
                _heard.Append(fragment);
                string s = _heard.ToString().Trim();
                if (s.Length > 140) s = s.Substring(s.Length - 140);
                HeardText = s;
            }
            _turnAudioAt = 0;
        }

        void NoteFirstAudio()
        {
            if (_turnAudioAt == 0 && _live.LastAudioSentTicks > 0)
            {
                _turnAudioAt = DateTime.UtcNow.Ticks;
                LatAudioMs = (DateTime.UtcNow - new DateTime(_live.LastAudioSentTicks)).TotalMilliseconds;
                Log.W($"LAT first-audio {LatAudioMs:F0} ms");
            }
        }

        void OnToolCalls(List<ToolCallMsg> calls)
        {
            if (_live.LastAudioSentTicks > 0 && _turnToolAt == 0)
            {
                _turnToolAt = DateTime.UtcNow.Ticks;
                LatActionMs = (DateTime.UtcNow - new DateTime(_live.LastAudioSentTicks)).TotalMilliseconds;
                Log.W($"LAT action {LatActionMs:F0} ms");
            }
            _ = Task.Run(async () =>
            {
                var responses = new List<(string, string, System.Text.Json.Nodes.JsonObject)>();
                foreach (var call in calls)
                {
                    if (Halted)
                    {
                        responses.Add((call.Id, call.Name, new System.Text.Json.Nodes.JsonObject
                        { ["result"] = "stopped", ["message"] = "ميزو وقّف مارك." }));
                        continue;
                    }
                    Log.W("TOOLCALL " + call.Name + " args=" + ShortJson(call.Args));
                    _acting = true;
                    State = MarkState.Acting;
                    var sw = Stopwatch.StartNew();
                    var resp = await _actions.Run(call);
                    _acting = false;
                    string msg = resp["message"]?.GetValue<string>() ?? "";
                    string result = resp["result"]?.GetValue<string>() ?? "";
                    LastAction = msg;
                    LastResult = result + " · " + sw.ElapsedMilliseconds + " ms";
                    if (result != "ok") SetError("فشل " + call.Name + ": " + msg);
                    AddRecent(msg);
                    Log.W($"ACTION {call.Name} {sw.ElapsedMilliseconds} ms -> {result} {msg}");
                    responses.Add((call.Id, call.Name, resp));
                }
                if (_live.Ready) await _live.SendToolResponses(responses);
                _turnToolAt = 0;
                if (State == MarkState.Acting) State = Halted ? MarkState.Halted : MarkState.Listening;
            });
        }

        static string ShortJson(System.Text.Json.Nodes.JsonObject o)
        {
            try { var s = o?.ToJsonString() ?? "{}"; return s.Length > 300 ? s.Substring(0, 300) + "…" : s; }
            catch { return "{}"; }
        }

        /// <summary>One-click proof that the action path works: opens Notepad and types into it.</summary>
        public void RunActionTest()
        {
            AddRecent("اختبار: بفتح Notepad");
            Task.Run(() =>
            {
                bool ok = Actions.OpenApp("notepad", out string why);
                Thread.Sleep(1400);
                int typed = ok ? Sys.TypeText("مارك شغال - اختبار الكتابة") : 0;
                if (ok && typed > 0)
                {
                    LastError = "";
                    LastResult = "اختبار ناجح · كتب " + typed + " حرف";
                    AddRecent("اختبار ناجح: Notepad اتفتح واتكتب فيه");
                }
                else
                {
                    LastError = "اختبار التنفيذ فشل: " + (ok ? "الكتابة مرجعتش" : why);
                    AddRecent(LastError);
                }
                Log.W("action test: open=" + ok + " typed=" + typed + " why=" + why);
            });
        }

        public void AddRecent(string s)
        {
            if (string.IsNullOrWhiteSpace(s)) return;
            lock (Recent)
            {
                Recent.Insert(0, DateTime.Now.ToString("HH:mm") + "  " + s);
                while (Recent.Count > 8) Recent.RemoveAt(Recent.Count - 1);
            }
        }

        async Task<byte[]> ScreenshotForModel()
        {
            byte[] jpeg = null;
            int w = 0, h = 0; double sc = 1;
            await Task.Run(() => { jpeg = Screen.CaptureJpeg(out w, out h, out sc); });
            Log.W($"look: screen {Screen.Bounds.Width}x{Screen.Bounds.Height} -> {w}x{h} jpeg {jpeg.Length / 1024} KB");
            return jpeg;
        }

        bool ConfirmUi(string title, string detail)
        {
            bool result = false;
            try
            {
                if (Widget != null && Widget.InvokeRequired)
                    Widget.Invoke(new Action(() => result = ConfirmForm.Ask(Widget, title, detail)));
                else
                    result = ConfirmForm.Ask(Widget, title, detail);
            }
            catch (Exception ex) { Log.E("confirm", ex); return false; }
            Log.W($"confirm '{title}' -> {result}");
            return result;
        }

        public void ToggleArmed()
        {
            if (Halted || !Armed) Arm(); else Stop();
        }

        public void Stop()
        {
            Halted = true;
            Armed = false;
            State = MarkState.Halted;
            StatusLine = "واقف";
            _spk.Flush();
            Cfg.Armed = false; Cfg.Save();
            Log.W("app: STOPPED by user");
        }

        public void Arm()
        {
            Halted = false;
            Armed = true;
            StatusLine = _live.Ready ? "جاهز" : "بوصّل…";
            Cfg.Armed = true; Cfg.Save();
            Log.W("app: armed");
        }

        public void SetVoice(bool on)
        {
            Cfg.VoiceEnabled = on;
            _spk.Muted = !on;
            if (!on) _spk.Flush();
            Cfg.Save();
        }

        public void SetHalfDuplex(bool on)
        {
            Cfg.HalfDuplex = on;
            Cfg.Save();
            Log.W("half-duplex gate: " + on);
        }

        public void SetSuppress(bool on)
        {
            Cfg.NoiseSuppression = on;
            _mic.Suppress = on;
            Cfg.Save();
        }

        public MarkState CurrentState()
        {
            if (Halted) return MarkState.Halted;
            if (!_live.Ready) return MarkState.Offline;
            if (!_mic.MicOpen || _mic.Stale) return MarkState.MicDead;
            if (_acting) return MarkState.Acting;
            if (_spk.Speaking) return MarkState.Thinking;
            return MarkState.Listening;
        }

        public int Level => _mic.LevelPermille;
        public bool MicOpen => _mic.MicOpen;
        public string MicName => _mic.DeviceName;

        public void Shutdown()
        {
            Log.W("app: shutdown");
            try { _health?.Dispose(); } catch { }
            try { _mic.Stop(); } catch (Exception ex) { Log.E("shutdown.mic", ex); }
            try { _spk.Dispose(); } catch (Exception ex) { Log.E("shutdown.spk", ex); }
            try { _live.Dispose(); } catch (Exception ex) { Log.E("shutdown.live", ex); }
            try { if (Tray != null) { Tray.Visible = false; Tray.Dispose(); } } catch { }
            Log.W("app: shutdown done");
        }
    }
}
