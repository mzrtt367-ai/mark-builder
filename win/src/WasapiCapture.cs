using System;
using System.Runtime.InteropServices;
using System.Threading;
using Mark.Dsp;

namespace Mark
{
    /// <summary>
    /// WASAPI capture on the default microphone with the Communications stream category, which is
    /// what makes Windows apply its own echo cancellation, noise suppression and gain control
    /// (the driver's audio processing objects) before the audio ever reaches this app.
    /// Falls back to nothing gracefully: the caller keeps its waveIn path.
    /// </summary>
    public sealed class WasapiCapture : IDisposable
    {
        const int CLSCTX_ALL = 23;
        const int eCapture = 1, eConsole = 0;
        const int AUDCLNT_SHAREMODE_SHARED = 0;
        const int AUDCLNT_STREAMFLAGS_EVENTCALLBACK = 0x00040000;
        const int AUDIO_STREAM_CATEGORY_COMMUNICATIONS = 3;
        const int AUDCLNT_BUFFERFLAGS_SILENT = 0x2;
        const int WAVE_FORMAT_PCM = 1, WAVE_FORMAT_IEEE_FLOAT = 3, WAVE_FORMAT_EXTENSIBLE = 0xFFFE;

        static readonly Guid CLSID_MMDeviceEnumerator = new Guid("BCDE0395-E52F-467C-8E3D-C4579291692E");
        static readonly Guid IID_IMMDeviceEnumerator = new Guid("A95664D2-9614-4F35-A746-DE8DB63617E6");
        static readonly Guid IID_IAudioClient2 = new Guid("726778CD-F60A-4EDA-82DE-E47610CD78AA");
        static readonly Guid IID_IAudioCaptureClient = new Guid("C8ADBD64-E71E-48a0-A4DE-185C395CD317");

        [StructLayout(LayoutKind.Sequential, Pack = 2)]
        struct WAVEFORMATEX
        {
            public ushort wFormatTag, nChannels; public uint nSamplesPerSec, nAvgBytesPerSec;
            public ushort nBlockAlign, wBitsPerSample, cbSize;
        }

        [StructLayout(LayoutKind.Sequential)]
        struct AudioClientProperties { public uint cbSize; public int eCategory, bIsOffload, eOptions; }

        [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        interface IMMDeviceEnumerator
        {
            [PreserveSig] int EnumAudioEndpoints(int dataFlow, int stateMask, out IntPtr devices);
            [PreserveSig] int GetDefaultAudioEndpoint(int dataFlow, int role, out IntPtr device);
            [PreserveSig] int GetDevice([MarshalAs(UnmanagedType.LPWStr)] string id, out IntPtr device);
            [PreserveSig] int RegisterEndpointNotificationCallback(IntPtr cb);
            [PreserveSig] int UnregisterEndpointNotificationCallback(IntPtr cb);
        }

        [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        interface IMMDevice
        {
            [PreserveSig] int Activate(ref Guid iid, int clsCtx, IntPtr activationParams, out IntPtr iface);
            [PreserveSig] int OpenPropertyStore(int access, out IntPtr store);
            [PreserveSig] int GetId([MarshalAs(UnmanagedType.LPWStr)] out string id);
            [PreserveSig] int GetState(out int state);
        }

        [ComImport, Guid("726778CD-F60A-4EDA-82DE-E47610CD78AA"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        interface IAudioClient2
        {
            [PreserveSig] int Initialize(int shareMode, int streamFlags, long bufferDuration, long periodicity, IntPtr format, IntPtr sessionGuid);
            [PreserveSig] int GetBufferSize(out uint frames);
            [PreserveSig] int GetStreamLatency(out long latency);
            [PreserveSig] int GetCurrentPadding(out uint frames);
            [PreserveSig] int IsFormatSupported(int shareMode, IntPtr format, out IntPtr closest);
            [PreserveSig] int GetMixFormat(out IntPtr format);
            [PreserveSig] int GetDevicePeriod(out long defaultPeriod, out long minPeriod);
            [PreserveSig] int Start();
            [PreserveSig] int Stop();
            [PreserveSig] int Reset();
            [PreserveSig] int SetEventHandle(IntPtr handle);
            [PreserveSig] int GetService(ref Guid iid, out IntPtr service);
            [PreserveSig] int IsOffloadCapable(int category, out int capable);
            [PreserveSig] int SetClientProperties(ref AudioClientProperties props);
            [PreserveSig] int GetBufferSizeLimits(IntPtr format, bool eventDriven, out long min, out long max);
        }

        [ComImport, Guid("C8ADBD64-E71E-48a0-A4DE-185C395CD317"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        interface IAudioCaptureClient
        {
            [PreserveSig] int GetBuffer(out IntPtr data, out uint frames, out uint flags, out ulong devicePosition, out ulong qpcPosition);
            [PreserveSig] int ReleaseBuffer(uint frames);
            [PreserveSig] int GetNextPacketSize(out uint frames);
        }

        [DllImport("ole32.dll")] static extern int CoCreateInstance(ref Guid clsid, IntPtr outer, int ctx, ref Guid iid, out IntPtr obj);
        [DllImport("ole32.dll")] static extern void CoTaskMemFree(IntPtr p);

        readonly object _lock = new object();
        IAudioClient2 _client;
        IAudioCaptureClient _capture;
        ManualResetEvent _event;
        Thread _thread;
        volatile bool _run;
        int _rate, _channels, _bits;
        bool _isFloat;
        Resampler _rs;
        short[] _pending;
        int _pendingFill;

        public string Mode { get; private set; } = "";
        public bool DspActive { get; private set; }
        public bool Open { get; private set; }
        public string LastError { get; private set; } = "";
        public event Action<short[], int> OnData;

        /// <summary>Opens the default capture endpoint with the Communications category. Returns false without throwing.</summary>
        public bool Start()
        {
            try
            {
                IntPtr pEnum = IntPtr.Zero;
                var clsid = CLSID_MMDeviceEnumerator; var iidEnum = IID_IMMDeviceEnumerator;
                int hr = CoCreateInstance(ref clsid, IntPtr.Zero, CLSCTX_ALL, ref iidEnum, out pEnum);
                if (hr != 0 || pEnum == IntPtr.Zero) { LastError = "CoCreateInstance 0x" + hr.ToString("X8"); return false; }
                var enumerator = (IMMDeviceEnumerator)Marshal.GetObjectForIUnknown(pEnum);
                Marshal.Release(pEnum);

                IntPtr pDevice;
                hr = enumerator.GetDefaultAudioEndpoint(eCapture, eConsole, out pDevice);
                if (hr != 0 || pDevice == IntPtr.Zero)
                {
                    LastError = "no default microphone (0x" + hr.ToString("X8") + ")";
                    return false;
                }
                var device = (IMMDevice)Marshal.GetObjectForIUnknown(pDevice);
                Marshal.Release(pDevice);

                var iidClient = IID_IAudioClient2;
                IntPtr pClient;
                hr = device.Activate(ref iidClient, CLSCTX_ALL, IntPtr.Zero, out pClient);
                if (hr != 0 || pClient == IntPtr.Zero) { LastError = "Activate 0x" + hr.ToString("X8"); return false; }
                _client = (IAudioClient2)Marshal.GetObjectForIUnknown(pClient);
                Marshal.Release(pClient);

                // the whole point: tell Windows this is a conversation, so its AEC/NS/AGC chain runs
                var props = new AudioClientProperties
                {
                    cbSize = (uint)Marshal.SizeOf(typeof(AudioClientProperties)),
                    eCategory = AUDIO_STREAM_CATEGORY_COMMUNICATIONS,
                    bIsOffload = 0,
                    eOptions = 0
                };
                int hrProps = _client.SetClientProperties(ref props);
                DspActive = hrProps == 0;
                Log.W("wasapi: SetClientProperties(Communications) -> 0x" + hrProps.ToString("X8"));

                IntPtr fmtPtr = IntPtr.Zero;
                bool opened = false;
                // first choice: exactly what the rest of the app wants
                var want = new WAVEFORMATEX
                {
                    wFormatTag = WAVE_FORMAT_PCM, nChannels = 1, nSamplesPerSec = 16000,
                    nAvgBytesPerSec = 32000, nBlockAlign = 2, wBitsPerSample = 16, cbSize = 0
                };
                fmtPtr = Marshal.AllocHGlobal(Marshal.SizeOf(typeof(WAVEFORMATEX)));
                Marshal.StructureToPtr(want, fmtPtr, false);
                _event = new ManualResetEvent(false);
                hr = _client.Initialize(AUDCLNT_SHAREMODE_SHARED, AUDCLNT_STREAMFLAGS_EVENTCALLBACK, 2000000, 0, fmtPtr, IntPtr.Zero);
                if (hr == 0)
                {
                    _rate = 16000; _channels = 1; _bits = 16; _isFloat = false;
                    opened = true;
                }
                Marshal.FreeHGlobal(fmtPtr);

                if (!opened)
                {
                    // fall back to the device's own mix format and resample ourselves
                    IntPtr mix;
                    hr = _client.GetMixFormat(out mix);
                    if (hr != 0 || mix == IntPtr.Zero) { LastError = "GetMixFormat 0x" + hr.ToString("X8"); return false; }
                    var mf = (WAVEFORMATEX)Marshal.PtrToStructure(mix, typeof(WAVEFORMATEX));
                    _rate = (int)mf.nSamplesPerSec; _channels = mf.nChannels; _bits = mf.wBitsPerSample;
                    _isFloat = mf.wFormatTag == WAVE_FORMAT_IEEE_FLOAT ||
                               (mf.wFormatTag == WAVE_FORMAT_EXTENSIBLE && _bits == 32);
                    hr = _client.Initialize(AUDCLNT_SHAREMODE_SHARED, AUDCLNT_STREAMFLAGS_EVENTCALLBACK, 2000000, 0, mix, IntPtr.Zero);
                    CoTaskMemFree(mix);
                    if (hr != 0) { LastError = "Initialize 0x" + hr.ToString("X8"); return false; }
                }

                hr = _client.SetEventHandle(_event.SafeWaitHandle.DangerousGetHandle());
                if (hr != 0) { LastError = "SetEventHandle 0x" + hr.ToString("X8"); return false; }

                var iidCapture = IID_IAudioCaptureClient;
                IntPtr pCapture;
                hr = _client.GetService(ref iidCapture, out pCapture);
                if (hr != 0 || pCapture == IntPtr.Zero) { LastError = "GetService 0x" + hr.ToString("X8"); return false; }
                _capture = (IAudioCaptureClient)Marshal.GetObjectForIUnknown(pCapture);
                Marshal.Release(pCapture);

                if (_rate != 16000) _rs = new Resampler(_rate, 16000);

                hr = _client.Start();
                if (hr != 0) { LastError = "Start 0x" + hr.ToString("X8"); return false; }

                _run = true; Open = true;
                _thread = new Thread(Loop) { IsBackground = true, Priority = ThreadPriority.AboveNormal, Name = "wasapi" };
                _thread.Start();
                Mode = "WASAPI " + _rate + " Hz " + _channels + "ch " + (_isFloat ? "float" : "pcm") +
                       (DspActive ? " · Communications DSP (AEC/NS/AGC)" : " · no DSP (category refused)");
                Log.W("wasapi: open " + Mode);
                return true;
            }
            catch (Exception ex)
            {
                LastError = ex.GetType().Name + ": " + ex.Message;
                Log.E("wasapi.start", ex);
                return false;
            }
        }

        void Loop()
        {
            while (_run)
            {
                try
                {
                    if (!_event.WaitOne(200)) continue;
                    while (_run)
                    {
                        uint next;
                        if (_capture.GetNextPacketSize(out next) != 0 || next == 0) break;
                        IntPtr data; uint frames, flags; ulong devPos, qpc;
                        int hr = _capture.GetBuffer(out data, out frames, out flags, out devPos, out qpc);
                        if (hr != 0) break;
                        if (frames > 0)
                        {
                            var block = new short[frames];
                            if ((flags & AUDCLNT_BUFFERFLAGS_SILENT) != 0)
                            {
                                Array.Clear(block, 0, block.Length);
                            }
                            else if (_isFloat)
                            {
                                var f = new float[frames * _channels];
                                Marshal.Copy(data, f, 0, f.Length);
                                for (int i = 0; i < frames; i++)
                                {
                                    double acc = 0;
                                    for (int c = 0; c < _channels; c++) acc += f[i * _channels + c];
                                    acc /= _channels;
                                    double v = acc * 32767.0;
                                    if (v > 32767) v = 32767; if (v < -32768) v = -32768;
                                    block[i] = (short)v;
                                }
                            }
                            else
                            {
                                if (_channels == 1 && _bits == 16)
                                {
                                    var raw16 = new byte[frames * 2];
                                    Marshal.Copy(data, raw16, 0, raw16.Length);
                                    Buffer.BlockCopy(raw16, 0, block, 0, raw16.Length);
                                }
                                else
                                {
                                    int bps = _bits / 8;
                                    var raw = new byte[frames * _channels * bps];
                                    Marshal.Copy(data, raw, 0, raw.Length);
                                    for (int i = 0; i < frames; i++)
                                    {
                                        int acc = 0;
                                        for (int c = 0; c < _channels; c++)
                                        {
                                            int off = (i * _channels + c) * bps;
                                            acc += BitConverter.ToInt16(raw, off);
                                        }
                                        block[i] = (short)(acc / _channels);
                                    }
                                }
                            }
                            Emit(block);
                        }
                        _capture.ReleaseBuffer(frames);
                    }
                }
                catch (Exception ex) { Log.E("wasapi.loop", ex); Thread.Sleep(50); }
            }
        }

        void Emit(short[] block)
        {
            short[] pcm = block;
            if (_rs != null)
            {
                var tmp = new short[block.Length * 16000 / _rate + 64];
                int n = _rs.Process(block, block.Length, tmp);
                if (n <= 0) return;
                pcm = new short[n];
                Array.Copy(tmp, pcm, n);
            }
            // hand out fixed 50 ms blocks, same as the waveIn path
            int off = 0;
            while (off < pcm.Length)
            {
                if (_pending == null) _pending = new short[800];
                int take = Math.Min(800 - _pendingFill, pcm.Length - off);
                Array.Copy(pcm, off, _pending, _pendingFill, take);
                _pendingFill += take; off += take;
                if (_pendingFill == 800)
                {
                    var outBlock = _pending;
                    _pending = null; _pendingFill = 0;
                    try { OnData?.Invoke(outBlock, outBlock.Length); } catch { }
                }
            }
        }

        public void Stop()
        {
            _run = false;
            try { _event?.Set(); } catch { }
            try { _client?.Stop(); } catch { }
            Open = false;
        }

        public void Dispose()
        {
            Stop();
            try { if (_capture != null) Marshal.ReleaseComObject(_capture); } catch { }
            try { if (_client != null) Marshal.ReleaseComObject(_client); } catch { }
            try { _event?.Dispose(); } catch { }
        }
    }
}
