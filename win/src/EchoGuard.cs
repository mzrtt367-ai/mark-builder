using System;
using System.Collections.Generic;

namespace Mark
{
    /// <summary>
    /// Tells Mark's own voice (coming back through the laptop mic) apart from Moataz actually talking.
    /// Pure math on 16-bit PCM, no Windows calls, so it can be tested without a microphone.
    /// The mic block is correlated against the last ~700 ms of what the speaker was fed; a strong
    /// match at a plausible delay means echo, not a barge-in.
    /// </summary>
    public sealed class EchoGuard
    {
        public const int Rate = 8000;          // both sides are decimated to this before comparing
        public const int Block = 400;          // 50 ms
        const int MaxLagBlocks = 14;           // up to 700 ms of speaker-to-mic delay
        const double CorrEcho = 0.35;          // correlation that counts as "this is my own audio"
        const double LoudRatio = 2.0;          // mic this much louder than the reference is not echo
        const int SilenceRms = 90;             // ~ -51 dBFS: nothing worth sending
        const int BargeBlocks = 4;             // 200 ms of real speech before an interrupt counts

        readonly object _lock = new object();
        readonly List<short[]> _ref = new List<short[]>();
        short[] _refNow = new short[Block];
        int _refFill;

        public bool LastWasEcho { get; private set; } = true;
        public int BargeInBlocks { get; private set; }
        public double LastCorrelation { get; private set; }
        public int EchoBlocks, NearBlocks, SilentBlocks;

        /// <summary>Feed what the speaker is playing (any rate; 16 k and 24 k are the ones we use).</summary>
        public void PushReference(short[] pcm, int count, int rate)
        {
            if (pcm == null || count <= 0) return;
            var block = ToRate(pcm, count, rate, Rate);
            lock (_lock)
            {
                for (int i = 0; i < block.Length; i++)
                {
                    _refNow[_refFill++] = block[i];
                    if (_refFill == Block)
                    {
                        _ref.Insert(0, _refNow);
                        if (_ref.Count > MaxLagBlocks + 1) _ref.RemoveAt(_ref.Count - 1);
                        _refNow = new short[Block];
                        _refFill = 0;
                    }
                }
            }
        }

        /// <summary>Feed one mic block (16 kHz PCM16) and update the barge-in state.</summary>
        public void Update(short[] mic, int count)
        {
            if (mic == null || count <= 0) return;
            var m = ToRate(mic, count, 16000, Rate);
            if (m.Length < Block / 2) return;

            double micRms = Rms(m, m.Length);
            double best = 0;
            bool echo;
            if (micRms < SilenceRms)
            {
                echo = true;
            }
            else
            {
                echo = false;
                lock (_lock)
                {
                    for (int lag = 0; lag < _ref.Count; lag++)
                    {
                        var r = _ref[lag];
                        double refRms = Rms(r, r.Length);
                        if (refRms < SilenceRms) continue;
                        double c = Correlation(m, r);
                        if (c > best) best = c;
                        if (c >= CorrEcho && micRms <= refRms * LoudRatio) { echo = true; break; }
                    }
                }
            }

            LastCorrelation = best;
            LastWasEcho = echo;
            if (echo)
            {
                EchoBlocks++;
                BargeInBlocks = 0;
                if (micRms < SilenceRms) SilentBlocks++;
            }
            else
            {
                NearBlocks++;
                if (BargeInBlocks < BargeBlocks) BargeInBlocks++;
            }
        }

        /// <summary>True once he has spoken over Mark long enough to mean it.</summary>
        public bool BargeIn => BargeInBlocks >= BargeBlocks;

        public void Reset()
        {
            lock (_lock) { _ref.Clear(); _refNow = new short[Block]; _refFill = 0; }
            BargeInBlocks = 0;
            LastWasEcho = true;
        }

        // ---- math ----

        static short[] ToRate(short[] src, int count, int from, int to)
        {
            if (from == to)
            {
                var same = new short[count];
                Array.Copy(src, same, count);
                return same;
            }
            int step = Math.Max(1, from / to);
            int n = count / step;
            var dst = new short[n];
            for (int i = 0; i < n; i++)
            {
                int sum = 0;
                for (int k = 0; k < step; k++) sum += src[i * step + k];
                dst[i] = (short)(sum / step);
            }
            return dst;
        }

        static double Rms(short[] a, int n)
        {
            if (n <= 0) return 0;
            double s = 0;
            for (int i = 0; i < n; i++) { double v = a[i]; s += v * v; }
            return Math.Sqrt(s / n);
        }

        static double Correlation(short[] a, short[] b)
        {
            int n = Math.Min(a.Length, b.Length);
            if (n < 32) return 0;
            double sa = 0, sb = 0, sab = 0;
            for (int i = 0; i < n; i++) { double x = a[i], y = b[i]; sa += x * x; sb += y * y; sab += x * y; }
            if (sa <= 0 || sb <= 0) return 0;
            return sab / Math.Sqrt(sa * sb);
        }
    }
}
