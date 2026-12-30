// The render thread publishes one complete stereo pair. Never wait for the UI.
// The UI reads only while ready is set. Release/acquire protects the samples.
#define NFFT 4096
typedef struct {
    _Atomic int ready;
    unsigned pos;
    float pair[4][NFFT];
    double rate;
} Scope;
static void collect(Scope *s, float l, float r, const float *out) {
    if (atomic_load_explicit(&s->ready, memory_order_acquire)) return;
    unsigned i = s->pos++;
    s->pair[0][i] = l;
    s->pair[1][i] = r;
    s->pair[2][i] = out[0];
    s->pair[3][i] = out[1];
    if (s->pos == NFFT) {
        s->pos = 0;
        atomic_store_explicit(&s->ready, 1, memory_order_release);
    }
}
#include <Accelerate/Accelerate.h>
typedef struct {
    FFTSetup setup;
    float win[NFFT], samples[NFFT], re[NFFT / 2], im[NFFT / 2];
} Analyzer;
static void analyze(Analyzer *a, Scope *s, float *db) {
    const double edges[] = {20, 45, 90, 180, 355, 710, 1420, 2840, 5680, 11360, 20000};
    double energy[20] = {0};
    for (int ch = 0; ch < 4; ch++) {
        vDSP_vmul(s->pair[ch], 1, a->win, 1, a->samples, 1, NFFT);
        DSPSplitComplex split = {a->re, a->im};
        vDSP_ctoz((const DSPComplex *)a->samples, 2, &split, 1, NFFT / 2);
        vDSP_fft_zrip(a->setup, &split, 1, 12, FFT_FORWARD);
        int band = 0;
        for (int i = 1; i < NFFT / 2; i++) {
            double hz = i * s->rate / NFFT;
            if (hz < 20) continue;
            while (band < 10 && hz >= edges[band + 1]) band++;
            if (band == 10) break;
            double x = a->re[i], y = a->im[i];
            energy[10 * (ch / 2) + band] += x * x + y * y;
        }
    }
    // Stereo mean power, periodic Hann mean square 3/8, vDSP real FFT scale 2.
    for (int i = 0; i < 20; i++) db[i] = (float)(10 * log10(fmax(1e-12, energy[i] / (1.5 * NFFT * NFFT))));
}
