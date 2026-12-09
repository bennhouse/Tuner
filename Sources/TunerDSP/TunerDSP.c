#include "TunerDSP.h"
#include <Accelerate/Accelerate.h>
#include <math.h>
#include <string.h>

#include <stdlib.h>

#define NSDF_MAX 2048
#define TF_RING 16384   // power of two; > 1 s of decimated audio

struct TunerFeed {
    int buffer, stride, offset;          // where the channel is in the device's input buffers
    float b0, b1, b2, a1, a2;            // 1 kHz Butterworth low-pass (twice)
    float z1[2], z2[2];
    int decim, phase;
    double rate;                         // decimated sample rate
    float ring[TF_RING];
    _Atomic long writePos;               // samples written so far (monotonic)
    _Atomic float peak;
};

TunerFeed* tf_create(void) { TunerFeed* f = calloc(1, sizeof *f); f->buffer = -1; return f; }
void tf_destroy(TunerFeed* f) { free(f); }
void tf_set_channel(TunerFeed* f, int buffer, int stride, int offset) { f->buffer = buffer; f->stride = stride; f->offset = offset; }
double tf_rate(const TunerFeed* f) { return f->rate; }
float tf_take_peak(TunerFeed* f) { return atomic_exchange(&f->peak, 0.0f); }

OSStatus tf_set_stream_usage(AudioObjectID dev, AudioDeviceIOProcID proc, int inputStream)
{
    OSStatus last = noErr;
    const AudioObjectPropertyScope scopes[2] = { kAudioObjectPropertyScopeInput, kAudioObjectPropertyScopeOutput };
    for (int s = 0; s < 2; ++s) {
        AudioObjectPropertyAddress a = { kAudioDevicePropertyIOProcStreamUsage, scopes[s], kAudioObjectPropertyElementMain };
        UInt32 size = 0;
        if (AudioObjectGetPropertyDataSize(dev, &a, 0, NULL, &size) != noErr || size < sizeof(AudioHardwareIOProcStreamUsage)) continue;
        AudioHardwareIOProcStreamUsage* u = calloc(1, size);
        u->mIOProc = (void*)proc;
        if (AudioObjectGetPropertyData(dev, &a, 0, NULL, &size, u) == noErr) {
            for (UInt32 i = 0; i < u->mNumberStreams; ++i) u->mStreamIsOn[i] = (s == 0 && (int)i == inputStream);
            last = AudioObjectSetPropertyData(dev, &a, 0, NULL, size, u);
        }
        free(u);
    }
    return last;
}

void tf_configure(TunerFeed* f, double fs)
{
    // decimate to ~12 kHz whatever the device rate (b-rig: 4x at 48 kHz)
    int d = (int)lround(fs / 12000.0);
    if (d < 1) d = 1;
    f->decim = d; f->phase = 0; f->rate = fs / d;
    const double w = 2.0 * M_PI * 1000.0 / fs, cw = cos(w), al = sin(w) / (2.0 * 0.70710678);
    const double a0 = 1.0 + al;
    f->b0 = f->b2 = (float)((1.0 - cw) * 0.5 / a0);
    f->b1 = (float)((1.0 - cw) / a0);
    f->a1 = (float)(-2.0 * cw / a0);
    f->a2 = (float)((1.0 - al) / a0);
    f->z1[0] = f->z1[1] = f->z2[0] = f->z2[1] = 0;
    memset(f->ring, 0, sizeof f->ring);
    atomic_store(&f->writePos, 0);
    atomic_store(&f->peak, 0.0f);
}

void tf_push(TunerFeed* f, const float* x, int frames, int stride)
{
    long w = atomic_load_explicit(&f->writePos, memory_order_relaxed);
    float pk = 0;
    const float b0 = f->b0, b1 = f->b1, b2 = f->b2, a1 = f->a1, a2 = f->a2;
    float z10 = f->z1[0], z20 = f->z2[0], z11 = f->z1[1], z21 = f->z2[1];
    int ph = f->phase; const int d = f->decim;
    for (int i = 0; i < frames; ++i) {
        const float s = x[(long)i * stride];
        const float a = fabsf(s); if (a > pk) pk = a;
        // two biquads (transposed direct form II, as b-rig's Lp)
        float y = b0 * s + z10; z10 = b1 * s - a1 * y + z20; z20 = b2 * s - a2 * y;
        const float y2 = b0 * y + z11; z11 = b1 * y - a1 * y2 + z21; z21 = b2 * y - a2 * y2;
        if (++ph >= d) { ph = 0; f->ring[w & (TF_RING - 1)] = y2; ++w; }
    }
    // keep denormals away when the input is silent
    if (fabsf(z10) < 1e-20f) z10 = 0; if (fabsf(z20) < 1e-20f) z20 = 0;
    if (fabsf(z11) < 1e-20f) z11 = 0; if (fabsf(z21) < 1e-20f) z21 = 0;
    f->z1[0] = z10; f->z2[0] = z20; f->z1[1] = z11; f->z2[1] = z21; f->phase = ph;
    atomic_store_explicit(&f->writePos, w, memory_order_release);
    float old = atomic_load_explicit(&f->peak, memory_order_relaxed);
    if (pk > old) atomic_store_explicit(&f->peak, pk, memory_order_relaxed);
}

long tf_write_pos(const TunerFeed* f) { return atomic_load_explicit(&((TunerFeed*)f)->writePos, memory_order_acquire); }

void tf_copy(const TunerFeed* f, float* out, int n, long end)
{
    for (int i = 0; i < n; ++i) out[i] = f->ring[(end - n + i) & (TF_RING - 1)];
}

OSStatus tf_ioproc(AudioObjectID dev, const AudioTimeStamp* now,
                   const AudioBufferList* inData, const AudioTimeStamp* inTime,
                   AudioBufferList* outData, const AudioTimeStamp* outTime, void* client)
{
    (void)dev; (void)now; (void)inTime; (void)outTime;
    TunerFeed* f = (TunerFeed*)client;
    // nothing ever goes out (output streams are switched off for this IOProc; this is the safety net)
    if (outData) for (UInt32 b = 0; b < outData->mNumberBuffers; ++b)
        if (outData->mBuffers[b].mData) memset(outData->mBuffers[b].mData, 0, outData->mBuffers[b].mDataByteSize);
    if (!inData || f->buffer < 0 || (UInt32)f->buffer >= inData->mNumberBuffers) return noErr;
    const AudioBuffer* b = &inData->mBuffers[f->buffer];
    if (!b->mData || b->mNumberChannels == 0) return noErr;
    const int stride = (int)b->mNumberChannels;
    const int frames = (int)(b->mDataByteSize / (sizeof(float) * (UInt32)stride));
    if (f->offset >= stride) return noErr;
    tf_push(f, (const float*)b->mData + f->offset, frames, stride);
    return noErr;
}

// ---------------------------------------------------------------------------------------------- MPM

static int pick_peak(const float* nsdf, int maxLag, float* best)
{
    // first local maximum >= 0.8 x the highest, after the central lobe (b-amp)
    int lag = 2;
    while (lag < maxLag && nsdf[lag] > 0) ++lag;
    int pl[64]; float pv[64]; int np = 0; float gmax = 0;
    for (; lag < maxLag && np < 64; ++lag)
        if (nsdf[lag] > 0 && nsdf[lag] >= nsdf[lag - 1] && nsdf[lag] > nsdf[lag + 1]) {
            pl[np] = lag; pv[np] = nsdf[lag]; if (pv[np] > gmax) gmax = pv[np]; ++np;
        }
    *best = 0;
    if (np == 0 || gmax < 0.3f) return 0;
    for (int k = 0; k < np; ++k) if (pv[k] >= 0.8f * gmax) { *best = pv[k]; return pl[k]; }
    return 0;
}

static float parabola(const float* nsdf, int lag)
{
    const float y0 = nsdf[lag - 1], y1 = nsdf[lag], y2 = nsdf[lag + 1];
    const float den = y0 - 2 * y1 + y2;
    return (float)lag + (fabsf(den) > 1e-12f ? 0.5f * (y0 - y2) / den : 0.0f);
}

static void nsdf_fast(const float* x, int n, int maxLag, float* nsdf)
{
    // m(lag) = sum_{i<n-lag} x[i]^2 + x[i+lag]^2 = P[n-lag] + (P[n] - P[lag]), P = prefix sums of squares
    double P[n + 1]; P[0] = 0;
    for (int i = 0; i < n; ++i) P[i + 1] = P[i] + (double)x[i] * x[i];
    nsdf[0] = 1;
    for (int lag = 1; lag <= maxLag; ++lag) {
        float acf = 0;
        vDSP_dotpr(x, 1, x + lag, 1, &acf, (vDSP_Length)(n - lag));
        const double m = P[n - lag] + (P[n] - P[lag]);
        nsdf[lag] = m > 1e-12 ? (float)(2.0 * acf / m) : 0.0f;
    }
}

float tf_mpm(const float* x, int n, double fs, int maxLag, float* clarity)
{
    float nsdf[NSDF_MAX];
    if (maxLag > NSDF_MAX - 2) maxLag = NSDF_MAX - 2;
    if (maxLag > n - 2) maxLag = n - 2;
    nsdf_fast(x, n, maxLag + 1, nsdf);
    float best; const int lag = pick_peak(nsdf, maxLag, &best);
    *clarity = best;
    return lag ? (float)(fs / parabola(nsdf, lag)) : 0.0f;
}

float tf_mpm_reference(const float* x, int n, double fs, int maxLag, float* clarity)
{
    static float nsdf[1024];
    if (maxLag > 1023) maxLag = 1023;
    for (int lag = 1; lag <= maxLag; ++lag) {
        double acf = 0, m = 0;
        for (int i = 0; i + lag < n; ++i) { acf += (double)x[i] * x[i + lag]; m += (double)x[i] * x[i] + (double)x[i + lag] * x[i + lag]; }
        nsdf[lag] = m > 1e-12 ? (float)(2.0 * acf / m) : 0.0f;
    }
    float best; const int lag = pick_peak(nsdf, maxLag, &best);
    *clarity = best;
    if (!lag) return 0.0f;
    const float y0 = nsdf[lag - 1], y1 = nsdf[lag], y2 = nsdf[lag + 1];
    const float den = y0 - 2 * y1 + y2;
    const float lagF = (float)lag + (fabsf(den) > 1e-12f ? 0.5f * (y0 - y2) / den : 0.0f);
    return (float)(fs / lagF);
}

float tf_mpm_refined(const float* x, int n, double fs, int maxLag, float* clarity)
{
    float nsdf[NSDF_MAX];
    // look as far as half the window: the overlap stays >= n/2 samples
    int far = n / 2; if (far > NSDF_MAX - 2) far = NSDF_MAX - 2;
    if (maxLag > far) maxLag = far;
    nsdf_fast(x, n, far + 1, nsdf);
    float best; const int lag = pick_peak(nsdf, maxLag, &best);
    *clarity = best;
    if (!lag) return 0.0f;
    const float T = parabola(nsdf, lag);
    const int k = (int)floorf((float)(far - 1) / T);
    if (k < 2) return (float)(fs / T);
    // the k-th period: local maximum near k*T
    const int c = (int)lroundf(k * T), r = (int)fmaxf(2.0f, T * 0.25f);
    int bl = 0; float bv = -2;
    for (int l = c - r; l <= c + r; ++l)
        if (l > 1 && l < far && nsdf[l] > bv && nsdf[l] >= nsdf[l - 1] && nsdf[l] >= nsdf[l + 1]) { bv = nsdf[l]; bl = l; }
    // a weak far peak (vibrato, decay) is not trusted: keep the single-period estimate
    if (!bl || bv < 0.6f * best) return (float)(fs / T);
    const float Tk = parabola(nsdf, bl) / (float)k;
    if (fabsf(Tk - T) > 0.02f * T) return (float)(fs / T);
    return (float)(fs / Tk);
}

OSStatus tf_create_ioproc(AudioObjectID dev, TunerFeed* f, AudioDeviceIOProcID* out)
{
    return AudioDeviceCreateIOProcID(dev, tf_ioproc, f, out);
}
