using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Threading;
using Mark.Dsp;

namespace Mark
{
    /// <summary>Microphone capture: waveIn at 16 kHz mono PCM16, optional spectral noise suppression, real RMS.</summary>
    public sealed class AudioIn : IDisposable
    {
        const uint WIM_DATA = 0x3C0, CALLBACK_FUNCTION = 0x00030000;
        const int BlockMs = 50, Buffers = 4;
        int _rate = 16000;
        int BlockBytes => _rate * 2 * BlockMs / 1000;
        Resampler _rs;
        int _killStreak;

        [StructLayout(LayoutKind.Sequential)]
        struct WAVEFORMATEX
        {
            public ushort wFormatTag, nChannels; public uint nSamplesPerSec, nAvgBytesPerSec;
            public ushort nBlockAlign, wBitsPerSample, cbSize;
        }

        [StructLayout(LayoutKind.Sequential)]
        struct WAVEHDR
        {
            public IntPtr lpData; public uint dwBufferLength, dwBytesRecorded; public IntPtr dwUser;
            public uint dwFlags, dwLoops; public IntPtr lpNext, reserved;
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct WAVEINCAPS
        {
            public ushort wMid, wPid; public uint vDriverVersion;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string szPname;
            public uint dwFormats; public ushort wChannels, wReserved1;
        }

        delegate void WaveInProc(IntPtr hwi, uint msg, IntPtr inst, IntPtr p1, IntPtr p2);

        [DllImport("winmm.dll")] static extern int waveInGetNumDevs();
        [DllImport("winmm.dll", CharSet = CharSet.Unicode)] static extern int waveInGetDevCapsW(IntPtr id, ref WAVEINCAPS caps, int size);
        [DllImport("winmm.dll")] static extern int waveInOpen(out IntPtr hwi, int device, ref WAVEFORMATEX fmt, WaveInProc cb, IntPtr inst, uint flags);
        [DllImport("winmm.dll")] static extern int waveInPrepareHeader(IntPtr hwi, IntPtr hdr, int size);
        [DllImport("winmm.dll")] static extern int waveInUnprepareHeader(IntPtr hwi, IntPtr hdr, int size);
        [DllImport("winmm.dll")] static extern int waveInAddBuffer(IntPtr hwi, IntPtr hdr, int size);
        [DllImport("winmm.dll")] static extern int waveInStart(IntPtr hwi);
        [DllImport("winmm.dll")] static extern int waveInStop(IntPtr hwi);
        [DllImport("winmm.dll")] static extern int waveInReset(IntPtr hwi);
        [DllImport("winmm.dll")] static extern int waveInClose(IntPtr hwi);

        readonly object _lock = new object();
        readonly Queue<short[]> _blocks = new Queue<short[]>();
        IntPtr _hwi = IntPtr.Zero;
        IntPtr[] _hdrs = new IntPtr[Buffers];
        IntPtr[] _bufs = new IntPtr[Buffers];
        WaveInProc _proc;
        Thread _worker;
        volatile bool _run;
        public bool Suppress = true;
        public volatile int LevelPermille;
        public volatile bool MicOpen;
        public long LastBlockTicks;
        public int BlocksReceived;
        public string LastError = "";
        public string DeviceName = "";
        public string Mode = "";
        WasapiCapture _wasapi;
        public int DeviceIndex = -1;

        /// <summary>Called with 16 kHz mono PCM16, already cleaned. Runs on the audio worker thread.</summary>
        public event Action<short[], int> OnAudio;

        public static List<string> Devices()
        {
            var list = new List<string>();
            int n = waveInGetNumDevs();
            for (int i = 0; i < n; i++)
            {
                var caps = new WAVEINCAPS();
                if (waveInGetDevCapsW((IntPtr)i, ref caps, Marshal.SizeOf(typeof(WAVEINCAPS))) == 0)
                    list.Add(caps.szPname);
            }
            return list;
        }

        public bool Start(int device)
        {
            // default device: try WASAPI with the Communications category first, so Windows runs
            // its own echo cancellation and noise suppression before our filter sees the audio
            if (device < 0)
            {
                try
                {
                    _wasapi = new WasapiCapture();
                    int wasapiBlocks = 0;
                    _wasapi.OnData += (block, n) => { lock (_lock) { if (_blocks.Count < 40) _blocks.Enqueue(block); } Interlocked.Increment(ref wasapiBlocks); };
                    if (_wasapi.Start())
                    {
                        // an opened stream that never delivers a block would leave the app deaf,
                        // so give it 1.5 s of real audio before trusting it
                        for (int i = 0; i < 15 && Volatile.Read(ref wasapiBlocks) == 0; i++) Thread.Sleep(100);
                        if (Volatile.Read(ref wasapiBlocks) > 0)
                        {
                            Mode = _wasapi.Mode;
                            DeviceName = "الافتراضي";
                            MicOpen = true;
                            LastBlockTicks = DateTime.UtcNow.Ticks;
                            DeviceIndex = -1;
                            _worker = new Thread(Worker) { IsBackground = true, Priority = ThreadPriority.AboveNormal, Name = "mic" };
                            _worker.Start();
                            Log.W("mic: " + Mode);
                            return true;
                        }
                        Mode = "waveIn (WASAPI opened but sent no audio)";
                        Log.W("mic: WASAPI opened but delivered no audio in 1.5 s, falling back to waveIn");
                        try { _wasapi.Stop(); } catch { }
                        _wasapi.Dispose(); _wasapi = null;
                        lock (_lock) _blocks.Clear();
                    }
                    Mode = "waveIn (WASAPI: " + _wasapi.LastError + ")";
                    Log.W("mic: WASAPI refused (" + _wasapi.LastError + "), using waveIn");
                    _wasapi.Dispose(); _wasapi = null;
                }
                catch (Exception ex) { Log.E("mic.wasapi", ex); Mode = "waveIn (WASAPI threw)"; }
            }

            // Drivers are fussy: try 16 kHz first, then fall back to the rates every card accepts
            // and resample down to 16 kHz ourselves. Without this a card that refuses 16 kHz
            // leaves the app looking alive while it hears nothing.
            foreach (int rate in new[] { 16000, 48000, 44100, 32000, 22050 })
            {
                if (OpenAt(device, rate)) return true;
            }
            LastError = "المايك رفض كل الصيغ";
            return false;
        }

        bool OpenAt(int device, int rate)
        {
            try
            {
                _rate = rate;
                _rs = rate == 16000 ? null : new Resampler(rate, 16000);
                var fmt = new WAVEFORMATEX
                {
                    wFormatTag = 1, nChannels = 1, nSamplesPerSec = (uint)rate,
                    nAvgBytesPerSec = (uint)(rate * 2), nBlockAlign = 2, wBitsPerSample = 16, cbSize = 0
                };
                _proc = OnWaveIn;
                int rc = waveInOpen(out _hwi, device, ref fmt, _proc, IntPtr.Zero, CALLBACK_FUNCTION);
                if (rc != 0)
                {
                    Log.W("mic: waveInOpen failed rc=" + rc + " device=" + device + " rate=" + rate);
                    return false;
                }
                for (int i = 0; i < Buffers; i++)
                {
                    _bufs[i] = Marshal.AllocHGlobal(BlockBytes);
                    var hdr = new WAVEHDR { lpData = _bufs[i], dwBufferLength = (uint)BlockBytes };
                    _hdrs[i] = Marshal.AllocHGlobal(Marshal.SizeOf(typeof(WAVEHDR)));
                    Marshal.StructureToPtr(hdr, _hdrs[i], false);
                    waveInPrepareHeader(_hwi, _hdrs[i], Marshal.SizeOf(typeof(WAVEHDR)));
                    waveInAddBuffer(_hwi, _hdrs[i], Marshal.SizeOf(typeof(WAVEHDR)));
                }
                _run = true;
                waveInStart(_hwi);
                MicOpen = true;
                LastBlockTicks = DateTime.UtcNow.Ticks;
                _worker = new Thread(Worker) { IsBackground = true, Priority = ThreadPriority.AboveNormal, Name = "mic" };
                _worker.Start();
                DeviceIndex = device;
                var devs = Devices();
                DeviceName = (device >= 0 && device < devs.Count) ? devs[device] : "الافتراضي";
                if (string.IsNullOrEmpty(Mode)) Mode = "waveIn " + rate + " Hz";
                Log.W("mic: open at " + rate + " Hz mono PCM16 (feeding 16000), device=" + DeviceName);
                return true;
            }
            catch (Exception ex) { Log.E("mic.start", ex); LastError = ex.Message; return false; }
        }

        void OnWaveIn(IntPtr hwi, uint msg, IntPtr inst, IntPtr p1, IntPtr p2)
        {
            if (msg != WIM_DATA) return;
            try
            {
                var hdr = (WAVEHDR)Marshal.PtrToStructure(p1, typeof(WAVEHDR));
                int bytes = (int)hdr.dwBytesRecorded;
                if (bytes > 0)
                {
                    LastBlockTicks = DateTime.UtcNow.Ticks;
                    BlocksReceived++;
                    var block = new short[bytes / 2];
                    Marshal.Copy(hdr.lpData, block, 0, block.Length);
                    lock (_lock) { if (_blocks.Count < 40) _blocks.Enqueue(block); }
                }
                waveInAddBuffer(hwi, p1, Marshal.SizeOf(typeof(WAVEHDR)));
            }
            catch (Exception ex) { Log.E("mic.callback", ex); }
        }

        void Worker()
        {
            var sup = new NoiseSuppressor();
            while (_run)
            {
                short[] block = null;
                lock (_lock) { if (_blocks.Count > 0) block = _blocks.Dequeue(); }
                if (block == null) { Thread.Sleep(5); continue; }

                double rms = Levels.Rms(block, block.Length);
                int lvl = (int)Math.Min(1000, Math.Round(Math.Sqrt(rms) * 2200));
                LevelPermille = LevelPermille * 6 / 10 + lvl * 4 / 10;

                short[] pcm = block;
                if (_rs != null)
                {
                    var tmp = new short[block.Length * 16000 / _rate + 64];
                    int n = _rs.Process(block, block.Length, tmp);
                    if (n > 0) { pcm = new short[n]; Array.Copy(tmp, pcm, n); }
                }

                short[] clean = pcm;
                if (Suppress)
                {
                    try
                    {
                        var filtered = sup.Process(pcm, pcm.Length);
                        double inRms = Levels.Rms(pcm, pcm.Length);
                        double outRms = Levels.Rms(filtered, filtered.Length);
                        if (inRms > 0.012 && outRms < inRms * 0.25)
                        {
                            // the filter is eating the voice: stop trusting it
                            if (++_killStreak > 15)
                            {
                                Log.W("mic: noise filter was killing speech, bypassing it");
                                Suppress = false;
                                _killStreak = 0;
                            }
                            clean = pcm;
                        }
                        else { _killStreak = 0; clean = filtered; }
                    }
                    catch (Exception ex) { Log.E("mic.suppress", ex); clean = pcm; }
                }
                try { OnAudio?.Invoke(clean, clean.Length); }
                catch (Exception ex) { Log.E("mic.emit", ex); }
            }
        }

        /// <summary>Closes and reopens the device. Used by the watchdog when the stream dies.</summary>
        public bool Restart()
        {
            int dev = DeviceIndex;
            Log.W("mic: restarting on device " + dev);
            Stop();
            Thread.Sleep(150);
            return Start(dev);
        }

        public bool Stale => MicOpen && (DateTime.UtcNow.Ticks - LastBlockTicks) > TimeSpan.FromSeconds(3).Ticks;

        public void Stop()
        {
            _run = false;
            try { _wasapi?.Dispose(); } catch { }
            _wasapi = null;
            try
            {
                if (_hwi != IntPtr.Zero)
                {
                    waveInStop(_hwi);
                    waveInReset(_hwi);
                    for (int i = 0; i < Buffers; i++)
                    {
                        if (_hdrs[i] != IntPtr.Zero)
                        {
                            waveInUnprepareHeader(_hwi, _hdrs[i], Marshal.SizeOf(typeof(WAVEHDR)));
                            Marshal.FreeHGlobal(_hdrs[i]); _hdrs[i] = IntPtr.Zero;
                        }
                        if (_bufs[i] != IntPtr.Zero) { Marshal.FreeHGlobal(_bufs[i]); _bufs[i] = IntPtr.Zero; }
                    }
                    waveInClose(_hwi);
                    _hwi = IntPtr.Zero;
                }
            }
            catch (Exception ex) { Log.E("mic.stop", ex); }
            MicOpen = false;
            lock (_lock) _blocks.Clear();
            LevelPermille = 0;
        }

        public void Dispose() => Stop();
    }

    /// <summary>
    /// Plays the model's voice: one continuous waveOut stream at a fixed rate, a dedicated
    /// writer thread and a 600 ms ring of buffers. Chunks are split to the buffer size, never
    /// truncated, and the device is opened once and left open.
    /// </summary>
    public sealed class AudioOut : IDisposable
    {
        const uint WOM_DONE = 0x3BC, CALLBACK_FUNCTION = 0x00030000;
        const int Buffers = 6;

        [StructLayout(LayoutKind.Sequential)]
        struct WAVEFORMATEX { public ushort wFormatTag, nChannels; public uint nSamplesPerSec, nAvgBytesPerSec; public ushort nBlockAlign, wBitsPerSample, cbSize; }
        [StructLayout(LayoutKind.Sequential)]
        struct WAVEHDR { public IntPtr lpData; public uint dwBufferLength, dwBytesRecorded; public IntPtr dwUser; public uint dwFlags, dwLoops; public IntPtr lpNext, reserved; }

        delegate void WaveOutProc(IntPtr hwo, uint msg, IntPtr inst, IntPtr p1, IntPtr p2);
        [DllImport("winmm.dll")] static extern int waveOutOpen(out IntPtr hwo, int dev, ref WAVEFORMATEX fmt, WaveOutProc cb, IntPtr inst, uint flags);
        [DllImport("winmm.dll")] static extern int waveOutPrepareHeader(IntPtr hwo, IntPtr hdr, int size);
        [DllImport("winmm.dll")] static extern int waveOutWrite(IntPtr hwo, IntPtr hdr, int size);
        [DllImport("winmm.dll")] static extern int waveOutReset(IntPtr hwo);
        [DllImport("winmm.dll")] static extern int waveOutClose(IntPtr hwo);

        readonly object _lock = new object();
        readonly Queue<byte[]> _q = new Queue<byte[]>();
        readonly AutoResetEvent _signal = new AutoResetEvent(false);
        IntPtr[] _hdr = new IntPtr[Buffers];
        IntPtr[] _buf = new IntPtr[Buffers];
        bool[] _busy = new bool[Buffers];
        IntPtr _hwo = IntPtr.Zero;
        WaveOutProc _proc;
        Thread _thread;
        volatile bool _run;
        byte[] _pending;
        int _pendingOff;
        int _rate = 24000;
        Resampler _rs;

        public volatile bool Muted;
        public volatile bool Speaking;
        /// <summary>The PCM block that was just handed to the sound card (what the mic may hear back).</summary>
        public event Action<short[], int> OnFed;
        public long BytesPlayed;
        public int Rate => _rate;

        int BufBytes => _rate * 2 * 100 / 1000;

        public bool Start()
        {
            foreach (int rate in new[] { 24000, 48000, 44100, 32000, 16000 })
                if (OpenAt(rate)) return true;
            Log.W("speaker: every rate refused");
            return false;
        }

        bool OpenAt(int rate)
        {
            try
            {
                _rate = rate;
                _rs = rate == 24000 ? null : new Resampler(24000, rate);
                var fmt = new WAVEFORMATEX { wFormatTag = 1, nChannels = 1, nSamplesPerSec = (uint)rate, nAvgBytesPerSec = (uint)(rate * 2), nBlockAlign = 2, wBitsPerSample = 16 };
                _proc = OnDone;
                int rc = waveOutOpen(out _hwo, -1, ref fmt, _proc, IntPtr.Zero, CALLBACK_FUNCTION);
                if (rc != 0) { Log.W("speaker: waveOutOpen failed rc=" + rc + " rate=" + rate); _hwo = IntPtr.Zero; return false; }

                _hdr = new IntPtr[Buffers]; _buf = new IntPtr[Buffers]; _busy = new bool[Buffers];
                for (int i = 0; i < Buffers; i++)
                {
                    _buf[i] = Marshal.AllocHGlobal(BufBytes);
                    IntPtr h = Marshal.AllocHGlobal(Marshal.SizeOf(typeof(WAVEHDR)));
                    var hdr = new WAVEHDR { lpData = _buf[i], dwBufferLength = (uint)BufBytes };
                    Marshal.StructureToPtr(hdr, h, false);
                    waveOutPrepareHeader(_hwo, h, Marshal.SizeOf(typeof(WAVEHDR)));
                    _hdr[i] = h;
                }
                _run = true;
                _thread = new Thread(Writer) { IsBackground = true, Priority = ThreadPriority.Highest, Name = "speaker" };
                _thread.Start();
                Log.W("speaker: open at " + rate + " Hz mono PCM16, " + Buffers + " buffers of " + (BufBytes / 2) + " samples");
                return true;
            }
            catch (Exception ex) { Log.E("speaker.open", ex); return false; }
        }

        public void Play(byte[] pcm24)
        {
            if (pcm24 == null || pcm24.Length == 0) return;
            if (Muted || _hwo == IntPtr.Zero) return;
            byte[] pcm = pcm24;
            if (_rs != null)
            {
                var src = new short[pcm24.Length / 2];
                Buffer.BlockCopy(pcm24, 0, src, 0, src.Length * 2);
                var dst = new short[src.Length * _rate / 24000 + 64];
                int n = _rs.Process(src, src.Length, dst);
                pcm = new byte[n * 2];
                Buffer.BlockCopy(dst, 0, pcm, 0, n * 2);
            }
            lock (_lock)
            {
                _q.Enqueue(pcm);
                if (_q.Count > 400) _q.Dequeue();
            }
            _signal.Set();
        }

        void OnDone(IntPtr hwo, uint msg, IntPtr inst, IntPtr p1, IntPtr p2)
        {
            if (msg != WOM_DONE) return;
            lock (_lock)
            {
                for (int i = 0; i < _hdr.Length; i++)
                    if (_hdr[i] == p1) { _busy[i] = false; break; }
                bool any = false;
                for (int i = 0; i < _busy.Length; i++) if (_busy[i]) { any = true; break; }
                if (!any && _q.Count == 0 && _pending == null) Speaking = false;
            }
            _signal.Set();
        }

        void Writer()
        {
            while (_run)
            {
                _signal.WaitOne(40);
                try { Feed(); } catch (Exception ex) { Log.E("speaker.feed", ex); }
            }
        }

        void Feed()
        {
            while (true)
            {
                lock (_lock)
                {
                    if (!_run || _hwo == IntPtr.Zero) return;
                    int idx = -1;
                    for (int i = 0; i < _busy.Length; i++) if (!_busy[i]) { idx = i; break; }
                    if (idx < 0) return;

                    int need = BufBytes;
                    var block = new byte[need];
                    int got = 0;
                    while (got < need)
                    {
                        if (_pending == null)
                        {
                            if (_q.Count == 0) break;
                            _pending = _q.Dequeue();
                            _pendingOff = 0;
                        }
                        int take = Math.Min(need - got, _pending.Length - _pendingOff);
                        Buffer.BlockCopy(_pending, _pendingOff, block, got, take);
                        _pendingOff += take; got += take;
                        if (_pendingOff >= _pending.Length) _pending = null;
                    }
                    if (got == 0) return;
                    if (got < block.Length) Array.Resize(ref block, got);

                    Marshal.Copy(block, 0, _buf[idx], block.Length);
                    var fedHandler = OnFed;
                    if (fedHandler != null)
                    {
                        var fed = new short[block.Length / 2];
                        Buffer.BlockCopy(block, 0, fed, 0, block.Length - (block.Length & 1));
                        try { fedHandler(fed, fed.Length); } catch { }
                    }
                    var h = (WAVEHDR)Marshal.PtrToStructure(_hdr[idx], typeof(WAVEHDR));
                    h.dwBufferLength = (uint)block.Length;
                    Marshal.StructureToPtr(h, _hdr[idx], false);
                    _busy[idx] = true;
                    Speaking = true;
                    waveOutWrite(_hwo, _hdr[idx], Marshal.SizeOf(typeof(WAVEHDR)));
                    BytesPlayed += block.Length;
                }
            }
        }

        /// <summary>Stop talking now (barge-in or a stop). The device stays open.</summary>
        public void Flush()
        {
            lock (_lock)
            {
                _q.Clear();
                _pending = null;
                if (_hwo != IntPtr.Zero) waveOutReset(_hwo);
                for (int i = 0; i < _busy.Length; i++) _busy[i] = false;
                Speaking = false;
            }
            _signal.Set();
        }

        public void Dispose()
        {
            _run = false;
            try { _signal.Set(); } catch { }
            try
            {
                lock (_lock)
                {
                    if (_hwo != IntPtr.Zero) { waveOutReset(_hwo); waveOutClose(_hwo); _hwo = IntPtr.Zero; }
                }
            }
            catch { }
        }
    }
}
