// 耳机孔输出：本进程内从同一环形缓冲取数。两端时钟不同，按积压量微调读取速度（4 点插值）。
// 音量与静音在这里以数字方式施加；增益不超过 0 dB，音效链已保证峰值不超过满幅，所以不会削波。
typedef struct {
    double phase, smooth;
    float gain, fade;
    int primed;
} Local;
static inline float hermite(float a, float b, float c, float d, float t) {
    float c1 = .5f * (c - a), c2 = a - 2.5f * b + 2 * c - .5f * d, c3 = .5f * (d - a) + 1.5f * (b - c);
    return ((c3 * t + c2) * t + c1) * t + b;
}
static void local_pull(Local *l, Shared *s, float *out, unsigned n) {
    memset(out, 0, n * 2 * sizeof(float));
    uint64_t w = atomic_load_explicit(&s->write, memory_order_acquire);
    uint64_t r = atomic_load_explicit(&s->read, memory_order_relaxed);
    int quit = atomic_load(&s->quit);
    uint64_t TARGET = ring_target(s);
    if (w - r > RING) {
        r = w;
        l->primed = 0;
    }
    if (l->primed && w - r > TARGET + 4800) {
        r = w - TARGET;
        l->fade = 0;
        l->smooth = 0;
        atomic_fetch_add(&s->over, 1);
    }
    if (!l->primed && w - r >= TARGET) {
        r = w - TARGET + 1;
        l->primed = 1;
        l->phase = 0;
        l->smooth = 0;
        l->fade = 0;
    }
    float goal = quit || atomic_load(&s->mute) ? 0 : powf(10, atomic_load(&s->volume) / 2000.f);
    double step = 1;
    if (l->primed) {
        l->smooth += fmin(1, n / 48000.) * (((double)(w - r) - (double)TARGET) - l->smooth);
        double ppm = fmax(-PPM_LIMIT * 3, fmin(PPM_LIMIT * 3, l->smooth * 2));
        step = 1 + ppm * 1e-6;
    }
    for (unsigned i = 0; i < n; i++) {
        l->gain += (goal - l->gain) * .004f;    // 约 5 ms，避免咔嗒声
        if (!l->primed) continue;
        if (r + 3 > w) {
            l->primed = 0;
            atomic_fetch_add(&s->under, 1);
            continue;
        }
        if (l->fade < 1) l->fade = fminf(1, l->fade + 1.f / 480);
        for (int c = 0; c < 2; c++)
            out[2 * i + c] = l->gain * l->fade *
                             hermite(s->data[(r - 1) & (RING - 1)][c], s->data[r & (RING - 1)][c],
                                     s->data[(r + 1) & (RING - 1)][c], s->data[(r + 2) & (RING - 1)][c], (float)l->phase);
        l->phase += step;
        unsigned k = (unsigned)l->phase;
        r += k;
        l->phase -= k;
    }
    atomic_store_explicit(&s->read, r, memory_order_release);
    atomic_store(&s->senderBeat, now_ns());
    if (quit && l->gain < .001f) atomic_store(&s->sender, SEND_DONE);
}
