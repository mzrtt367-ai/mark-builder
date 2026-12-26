using System;
using System.Collections.Generic;
using System.IO;
using System.Net.WebSockets;
using System.Text;
using System.Text.Json.Nodes;
using System.Threading;
using System.Threading.Tasks;

namespace Mark
{
    /// <summary>One Gemini Live session: setup, audio in, audio out, tool calls, silent reconnect.</summary>
    public sealed class GeminiSession : IDisposable
    {
        readonly Config _cfg;
        readonly SemaphoreSlim _writeLock = new SemaphoreSlim(1, 1);
        ClientWebSocket _ws;
        CancellationTokenSource _cts;
        Task _rx, _keep;
        volatile bool _ready;
        string _resumeHandle;
        public bool Ready => _ready;
        public bool Connecting { get; private set; }
        public string ModelInUse { get; private set; }
        public string LastError = "";
        public long LastAudioSentTicks;
        public long SetupMs;
        public int Reconnects;
        public bool MuteModelAudio;

        public event Action OnReady;
        public event Action<byte[]> OnAudio;                 // 24 kHz PCM16 from the model
        public event Action<string> OnInputText;
        public event Action<string> OnOutputText;
        public event Action<List<ToolCallMsg>> OnToolCalls;
        public event Action OnInterrupted;
        public event Action OnTurnComplete;
        public event Action<bool> OnConnection;              // true = up, false = down
        public event Action<string> OnProblem;               // one short line for the UI

        public GeminiSession(Config cfg) { _cfg = cfg; }

        public async Task<bool> ConnectAsync()
        {
            try
            {
                Connecting = true;
                _cts = new CancellationTokenSource();
                _ws = new ClientWebSocket();
                _ws.Options.KeepAliveInterval = TimeSpan.FromSeconds(15);
                var sw = System.Diagnostics.Stopwatch.StartNew();
                var url = new Uri(Proto.Endpoint + "?key=" + Uri.EscapeDataString(_cfg.KeyGemini));
                await _ws.ConnectAsync(url, _cts.Token);

                string model = string.IsNullOrWhiteSpace(ModelInUse) ? _cfg.Model : ModelInUse;
                ModelInUse = model;
                string setup = Proto.Setup(model, _cfg.VoiceEnabled ? _cfg.Voice : _cfg.Voice,
                                           Prompts.System, Actions.Declarations(),
                                           _cfg.SilenceMs, _cfg.PrefixPadMs, _resumeHandle);
                await SendRaw(setup);
                SetupMs = sw.ElapsedMilliseconds;

                _rx = Task.Run(() => ReceiveLoop(_cts.Token));
                _keep = Task.Run(() => KeepAlive(_cts.Token));
                Log.W($"live: connect {model} setup-sent in {SetupMs} ms");
                return true;
            }
            catch (Exception ex)
            {
                Log.E("live.connect", ex);
                LastError = ex.Message;
                OnProblem?.Invoke("جيميناي مش متصل");
                Connecting = false;
                return false;
            }
        }

        async Task SendRaw(string json)
        {
            var bytes = Encoding.UTF8.GetBytes(json);
            await _writeLock.WaitAsync();
            try
            {
                if (_ws != null && _ws.State == WebSocketState.Open)
                    await _ws.SendAsync(new ArraySegment<byte>(bytes), WebSocketMessageType.Text, true, CancellationToken.None);
            }
            finally { _writeLock.Release(); }
        }

        public Task SendAudio(byte[] pcm16)
        {
            LastAudioSentTicks = DateTime.UtcNow.Ticks;
            return SendRaw(Proto.Audio(pcm16));
        }

        public Task SendVideo(byte[] jpeg) => SendRaw(Proto.Video(jpeg));

        public Task SendText(string text) => SendRaw(Proto.TextTurn(text));

        public Task SendToolResponses(List<(string id, string name, JsonObject resp)> results) =>
            SendRaw(Proto.ToolResponses(results));

        async Task ReceiveLoop(CancellationToken ct)
        {
            var buf = new byte[64 * 1024];
            var acc = new MemoryStream();
            try
            {
                while (!ct.IsCancellationRequested && _ws != null && _ws.State == WebSocketState.Open)
                {
                    var res = await _ws.ReceiveAsync(new ArraySegment<byte>(buf), ct);
                    if (res.MessageType == WebSocketMessageType.Close)
                    {
                        Log.W("live: server closed: " + _ws.CloseStatus + " " + _ws.CloseStatusDescription);
                        LastError = "قفل السيرفر: " + (_ws.CloseStatusDescription ?? _ws.CloseStatus.ToString());
                        break;
                    }
                    acc.Write(buf, 0, res.Count);
                    if (!res.EndOfMessage) continue;
                    string json = Encoding.UTF8.GetString(acc.GetBuffer(), 0, (int)acc.Length);
                    acc.SetLength(0);
                    Handle(json);
                }
            }
            catch (OperationCanceledException) { }
            catch (Exception ex) { Log.E("live.recv", ex); }
            finally
            {
                _ready = false;
                Connecting = false;
                OnConnection?.Invoke(false);
                if (!ct.IsCancellationRequested) _ = ReconnectAsync();
            }
        }

        void Handle(string json)
        {
            var ev = Proto.Parse(json);
            if (ev.SetupComplete)
            {
                _ready = true;
                LastError = "";
                Connecting = false;
                OnConnection?.Invoke(true);
                OnReady?.Invoke();
                Log.W("live: ready");
                return;
            }
            if (!string.IsNullOrEmpty(ev.ResumptionHandle) && ev.Resumable)
                _resumeHandle = ev.ResumptionHandle;
            if (!string.IsNullOrEmpty(ev.Error)) { Log.W("live error: " + ev.Error); LastError = ev.Error; }
            if (ev.Interrupted) { OnInterrupted?.Invoke(); }
            if (ev.TurnComplete) { OnTurnComplete?.Invoke(); }
            foreach (var a in ev.Audio) if (!MuteModelAudio) OnAudio?.Invoke(a);
            if (!string.IsNullOrEmpty(ev.InputText)) OnInputText?.Invoke(ev.InputText);
            if (!string.IsNullOrEmpty(ev.OutputText)) OnOutputText?.Invoke(ev.OutputText);
            if (ev.Calls.Count > 0) OnToolCalls?.Invoke(ev.Calls);
            if (ev.GoAway)
            {
                Log.W("live: goAway");
                try { _ws?.CloseAsync(WebSocketCloseStatus.NormalClosure, "goAway", CancellationToken.None); } catch { }
            }
        }

        async Task ReconnectAsync()
        {
            int attempt = 0;
            while (_cts != null && !_cts.IsCancellationRequested)
            {
                attempt++;
                int wait = Math.Min(10000, 800 * attempt);
                OnProblem?.Invoke("الاتصال اتقطع، بحاول أرجع…");
                await Task.Delay(wait);
                try
                {
                    if (_ws != null) { try { _ws.Dispose(); } catch { } }
                    _ws = new ClientWebSocket();
                    _ws.Options.KeepAliveInterval = TimeSpan.FromSeconds(15);
                    var url = new Uri(Proto.Endpoint + "?key=" + Uri.EscapeDataString(_cfg.KeyGemini));
                    await _ws.ConnectAsync(url, _cts.Token);
                    string setup = Proto.Setup(ModelInUse ?? _cfg.Model, _cfg.Voice, Prompts.System,
                                               Actions.Declarations(), _cfg.SilenceMs, _cfg.PrefixPadMs, _resumeHandle);
                    await SendRaw(setup);
                    _rx = Task.Run(() => ReceiveLoop(_cts.Token));
                    Reconnects++;
                    OnProblem?.Invoke("رجع الاتصال");
                    Log.W("live: reconnected attempt " + attempt);
                    return;
                }
                catch (Exception ex) { Log.E("live.reconnect", ex); }
            }
        }

        async Task KeepAlive(CancellationToken ct)
        {
            var silence = new byte[1600];   // 50 ms of 16 kHz PCM16 silence
            while (!ct.IsCancellationRequested)
            {
                await Task.Delay(20000, ct).ContinueWith(_ => { });
                if (ct.IsCancellationRequested) break;
                try
                {
                    if (_ws != null && _ws.State == WebSocketState.Open && _ready)
                    {
                        long last = Interlocked.Read(ref LastAudioSentTicks);
                        if (DateTime.UtcNow.Ticks - last > TimeSpan.FromSeconds(18).Ticks)
                            await SendAudio(silence);
                    }
                }
                catch { }
            }
        }

        public void Dispose()
        {
            try { _cts?.Cancel(); } catch { }
            try { _ws?.Abort(); _ws?.Dispose(); } catch { }
        }
    }
}
