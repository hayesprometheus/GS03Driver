// 前视限幅：提前约 2 ms 看到峰值并平滑压低，输出保证不超过上限。未触发时只有延迟，数据逐位不变。
#define LOOK 96
typedef struct {
    float d[LOOK][2];
    double g[LOOK], h[LOOK], hold, release, least;
    unsigned pos, ones;
    int hot;
} Limiter;
static void limiter_init(Limiter *l, double rate) {
    for (int i = 0; i < LOOK; i++) l->g[i] = l->h[i] = 1;
    l->hold = l->least = 1;
    l->ones = LOOK;
    l->release = 1 - exp(-1 / (.08 * rate));
}
static void limit(Limiter *l, float *p, double top) {
    unsigned i = l->pos;
    double peak = fmax(fabs(p[0]), fabs(p[1])), need = peak > top ? top / peak : 1, low = 1, gain = 1;
    l->d[i][0] = p[0];
    l->d[i][1] = p[1];
    l->g[i] = need;
    if (need < 1) l->hot = LOOK;
    if (l->hot > 0) {
        l->hot--;
        for (int k = 0; k < LOOK; k++)
            if (l->g[k] < low) low = l->g[k];
    }
    l->hold = fmin(low, l->hold + (1 - l->hold) * l->release);
    if (low == 1 && l->hold > 1 - 1e-5) l->hold = 1;
    l->h[i] = l->hold;
    l->ones = l->hold == 1 ? (l->ones < LOOK ? l->ones + 1 : LOOK) : 0;
    if (l->ones < LOOK) {
        double sum = 0;
        for (int k = 0; k < LOOK; k++) sum += l->h[k];
        gain = sum / LOOK;
        l->least = fmin(l->least, gain);
    }
    l->pos = i = (i + 1) % LOOK;
    for (int c = 0; c < 2; c++) p[c] = gain == 1 ? l->d[i][c] : (float)(l->d[i][c] * gain);
}
