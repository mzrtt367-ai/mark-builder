using System;
using System.Collections.Generic;

namespace Mark.Dsp
{
    /// <summary>In-place iterative radix-2 FFT.</summary>
    public static class Fft
    {
        public static void Run(double[] re, double[] im, bool inverse)
        {
            int n = re.Length;
            for (int i = 1, j = 0; i < n; i++)
            {
                int bit = n >> 1;
                for (; (j & bit) != 0; bit >>= 1) j ^= bit;
                j ^= bit;
                if (i < j)
                {
                    double tr = re[i]; re[i] = re[j]; re[j] = tr;
                    double ti = im[i]; im[i] = im[j]; im[j] = ti;
                }
            }
            for (int len = 2; len <= n; len <<= 1)
            {
                double ang = 2.0 * Math.PI / len * (inverse ? 1.0 : -1.0);
                double wRe = Math.Cos(ang), wIm = Math.Sin(ang);
                int half = len >> 1;
                for (int i = 0; i < n; i += len)
                {
                    double curRe = 1.0, curIm = 0.0;
                    for (int j = 0; j < half; j++)
                    {
                        int a = i + j, b = a + half;
                        double xRe = re[b] * curRe - im[b] * curIm;
                        double xIm = re[b] * curIm + im[b] * curRe;
                        re[b] = re[a] - xRe; im[b] = im[a] - xIm;
                        re[a] += xRe; im[a] += xIm;
                        double nRe = curRe * wRe - curIm * wIm;
                        curIm = curRe * wIm + curIm * wRe; curRe = nRe;
                    }
                }
            }
            if (inverse)
                for (int i = 0; i < n; i++) { re[i] /= n; im[i] /= n; }
        }
    }

    /// <summary>Second order high-pass (rumble removal), direct form 1.</summary>
    public sealed class HighPass
    {
        readonly double _b0, _b1, _b2, _a1, _a2;
        double _x1, _x2, _y1, _y2;

        public HighPass(double sampleRate, double cutoffHz)
        {
            double w0 = 2.0 * Math.PI * cutoffHz / sampleRate;
            double alpha = Math.Sin(w0) / (2.0 * 0.7071);
            double cosw = Math.Cos(w0);
            double a0 = 1.0 + alpha;
            _b0 = (1.0 + cosw) / 2.0 / a0;
            _b1 = -(1.0 + cosw) / a0;
            _b2 = (1.0 + cosw) / 2.0 / a0;
            _a1 = -2.0 * cosw / a0;
            _a2 = (1.0 - alpha) / a0;
        }

        public double Step(double x)
        {
            double y = _b0 * x + _b1 * _x1 + _b2 * _x2 - _a1 * _y1 - _a2 * _y2;
            _x2 = _x1; _x1 = x; _y2 = _y1; _y1 = y;
            return y;
        }

        public void Reset() { _x1 = _x2 = _y1 = _y2 = 0; }
    }

    /// <summary>
    /// Single channel spectral noise suppressor: 20 ms Hann frames, 50% overlap,
    /// 512 point FFT, minimum-tracking noise estimate, decision-directed a priori SNR,
    /// Wiener gain with over-subtraction, gain smoothing in time and frequency.
    /// </summary>
    public sealed class NoiseSuppressor
    {
        public const int SampleRate = 16000;
        const int Frame = 320;      // 20 ms
        const int Hop = 160;        // 50% overlap, sine window: sum of analysis x synthesis windows is exactly 1
        const int FftSize = 512;
        const int Bins = FftSize / 2 + 1;

        readonly double[] _win = new double[Frame];
        readonly double[] _inBuf = new double[Frame];
        readonly double[] _ola = new double[Frame];
        int _inFill;

        readonly double[] _re = new double[FftSize];
        readonly double[] _im = new double[FftSize];
        readonly double[] _smooth = new double[Bins];
        readonly double[] _minCur = new double[Bins];
        readonly double[] _minPrev = new double[Bins];
        readonly double[] _noise = new double[Bins];
        readonly double[] _prevGain2 = new double[Bins];
        readonly double[] _prevGamma = new double[Bins];
        readonly double[] _gainSmooth = new double[Bins];
        readonly double[] _gainTmp = new double[Bins];
        readonly double[] _power = new double[Bins];

        readonly HighPass _hp = new HighPass(SampleRate, 70);
        int _frameCount;
        const int MinWindow = 100;         // 1.0 s minimum-statistics window (hop is 10 ms)
        const double MinBias = 2.6;
        public double LastGainDb { get; private set; }
        public bool Bypass;
        public static readonly string BuildMarker = "v5-sine-wola";

        public NoiseSuppressor()
        {
            for (int i = 0; i < Frame; i++) _win[i] = Math.Sin(Math.PI * (i + 0.5) / Frame);
            for (int k = 0; k < Bins; k++) { _gainSmooth[k] = 1.0; _prevGain2[k] = 1.0; _minCur[k] = 1e-8; _minPrev[k] = 1e-8; }
        }

        /// <summary>Process 16 kHz mono PCM16; output has the same length, delayed by one hop (10 ms).</summary>
        public short[] Process(short[] input, int count)
        {
            var outp = new short[count];
            int oi = 0;
            for (int n = 0; n < count; n++)
            {
                _inBuf[_inFill++] = _hp.Step(input[n] / 32768.0);
                if (_inFill == Frame)
                {
                    var block = ProcessFrame();
                    for (int i = 0; i < Hop && oi < count; i++) outp[oi++] = ToPcm(block[i]);
                    _inFill = Hop;
                    Array.Copy(_inBuf, Hop, _inBuf, 0, Frame - Hop);
                }
            }
            while (oi < count) outp[oi++] = 0;
            return outp;
        }

        double[] ProcessFrame()
        {
            Array.Clear(_re, 0, FftSize);
            Array.Clear(_im, 0, FftSize);
            for (int i = 0; i < Frame; i++) _re[i] = _inBuf[i] * _win[i];
            Fft.Run(_re, _im, false);

            for (int k = 0; k < Bins; k++) _power[k] = _re[k] * _re[k] + _im[k] * _im[k];

            _frameCount++;
            for (int k = 0; k < Bins; k++)
            {
                _smooth[k] = 0.85 * _smooth[k] + 0.15 * _power[k];
                if (_frameCount % MinWindow == 0) { _minPrev[k] = _minCur[k]; _minCur[k] = _smooth[k]; }
                if (_smooth[k] < _minCur[k]) _minCur[k] = _smooth[k];
                double smin = Math.Min(_minCur[k], _minPrev[k]);
                double nz = MinBias * smin;
                _noise[k] = nz < 1e-12 ? 1e-12 : nz;
            }

            double totalGain = 0;
            for (int k = 0; k < Bins; k++)
            {
                double gamma = Math.Min(200.0, _power[k] / _noise[k]);
                double g = Bypass ? 1.0 : Math.Sqrt(Math.Max(0.0, 1.0 - 2.2 / gamma));
                if (g < 0.08) g = 0.08;
                g = 0.35 * _gainSmooth[k] + 0.65 * g;
                _gainTmp[k] = g;
                _prevGamma[k] = gamma;
                _prevGain2[k] = g * g;
                _gainSmooth[k] = g;
                totalGain += g;
            }

            for (int k = 0; k < Bins; k++)
            {
                int a = Math.Max(0, k - 1), b = Math.Min(Bins - 1, k + 1);
                double g = (_gainTmp[a] + 2.0 * _gainTmp[k] + _gainTmp[b]) * 0.25;
                _re[k] *= g; _im[k] *= g;
                if (k > 0 && k < FftSize / 2) { _re[FftSize - k] *= g; _im[FftSize - k] *= g; }
            }

            Fft.Run(_re, _im, true);

            for (int i = 0; i < Frame; i++) _ola[i] += _re[i] * _win[i];
            var res = new double[Hop];
            for (int i = 0; i < Hop; i++) res[i] = _ola[i];
            Array.Copy(_ola, Hop, _ola, 0, Frame - Hop);
            Array.Clear(_ola, Frame - Hop, Hop);
            LastGainDb = 20.0 * Math.Log10(Math.Max(1e-6, totalGain / Bins));
            return res;
        }

        static short ToPcm(double v)
        {
            double s = v * 32767.0;
            if (s > 32767.0) s = 32767.0;
            if (s < -32768.0) s = -32768.0;
            return (short)s;
        }
    }

    /// <summary>Streaming resampler: windowed-sinc low pass at the input rate, then linear interpolation.</summary>
    public sealed class Resampler
    {
        readonly double _step;
        readonly double[] _fir;
        readonly double[] _hist;
        readonly List<double> _pending = new List<double>(4096);
        double _pos;

        public Resampler(int inRate, int outRate = 16000)
        {
            _step = (double)inRate / outRate;
            int taps = 63;
            double fc = Math.Min(0.45 * outRate, 0.45 * inRate) / inRate; // normalised cutoff
            _fir = new double[taps];
            double sum = 0;
            int m = taps / 2;
            for (int i = 0; i < taps; i++)
            {
                int n = i - m;
                double s = n == 0 ? 2 * fc : Math.Sin(2 * Math.PI * fc * n) / (Math.PI * n);
                double w = 0.54 - 0.46 * Math.Cos(2 * Math.PI * i / (taps - 1));
                _fir[i] = s * w;
                sum += _fir[i];
            }
            for (int i = 0; i < taps; i++) _fir[i] /= sum;
            _hist = new double[taps];
        }

        public int OutputCount(int inputCount) => (int)Math.Floor((inputCount + 0) / _step);

        public int Process(short[] input, int count, short[] output)
        {
            int taps = _fir.Length;
            for (int n = 0; n < count; n++)
            {
                for (int i = taps - 1; i > 0; i--) _hist[i] = _hist[i - 1];
                _hist[0] = input[n];
                double y = 0;
                for (int i = 0; i < taps; i++) y += _fir[i] * _hist[i];
                _pending.Add(y);
            }

            int oi = 0;
            while (_pos + 1 < _pending.Count && oi < output.Length)
            {
                int i0 = (int)_pos;
                double frac = _pos - i0;
                double v = _pending[i0] * (1 - frac) + _pending[i0 + 1] * frac;
                double s = v * 32767.0;
                if (s > 32767) s = 32767; if (s < -32768) s = -32768;
                output[oi++] = (short)s;
                _pos += _step;
            }
            int consume = (int)_pos;
            if (consume > 0)
            {
                _pending.RemoveRange(0, Math.Min(consume, _pending.Count));
                _pos -= consume;
            }
            return oi;
        }
    }

    public static class Levels
    {
        public static double Rms(short[] buf, int count)
        {
            if (count <= 0) return 0;
            double acc = 0;
            for (int i = 0; i < count; i++) { double v = buf[i] / 32768.0; acc += v * v; }
            return Math.Sqrt(acc / count);
        }
    }
}
