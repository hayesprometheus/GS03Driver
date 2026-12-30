// 音效链，仅渲染线程持有滤波器和包络状态。顺序：
// GM550 校正 → 小音量响度补偿 → 10 段均衡 → PEQ → 动态低频 → 分频宽度 → 交叉馈送 → 双耳空间 → 分耳校正 → 压低突发响声 → 平衡 →（补偿增益）→ 前视限幅
static double approach(double a, double b, double speed);
static double low_pass(double *z, double a, double x);
#include "Studio.h"

typedef struct {
    double b, a1, a2, z1[2], z2[2], mix[2];
    _Atomic int target[2];    // 左、右声道的线性增益减一，百万分之一
} Band;
typedef struct {
    Band band[10];
} Bank;
typedef struct {
    Bank cal, eq;
    Studio studio;
    StudioPlan design;    // 主线程独占
    _Atomic int enabled, width, pan, compress, cross, low, high;    // cross 千分之一；low、high 为线性增益减一，百万分之一
    double lowA, highA, crossA, lowZ[2], highZ[2], crossZ;
    double fade, wet, side, balance, amount, feed, lowMix, highMix, peak, release;
} Effects;
static const double centers[10] = {31, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16000};
#define LOW_HZ 80.
#define HIGH_HZ 10000.
#define CROSS_HZ 700.

static double pole(double hz, double rate) {
    return 1 - exp(-6.283185307179586 * hz / rate);
}
static void bank_init(Bank *k, double rate) {
    for (int j = 0; j < 10; j++) {
        Band *f = &k->band[j];
        double w = 6.283185307179586 * centers[j] / rate, alpha = sin(w) / 2.8;
        f->b = alpha / (1 + alpha);
        f->a1 = -2 * cos(w) / (1 + alpha);
        f->a2 = (1 - alpha) / (1 + alpha);
    }
}
static void effects_init(Effects *e, double rate) {
    e->studio.writer = 1;
    e->studio.pending = 2;
    e->studio.bassA = pole(150, rate);
    e->studio.shadowA = pole(1800, rate);
    e->fade = 1 / (0.015 * rate);
    e->release = exp(-1 / (0.12 * rate));
    e->lowA = pole(LOW_HZ, rate);
    e->highA = pole(HIGH_HZ, rate);
    e->crossA = pole(CROSS_HZ, rate);
    bank_init(&e->cal, rate);
    bank_init(&e->eq, rate);
}
static double approach(double a, double b, double speed) {
    return a + fmin(speed, fmax(-speed, b - a));
}
typedef struct {
    const StudioPlan *plan;
    double cal[10][2], eq[10][2], wet, side, pan, amount, cross, low, high;
} Settings;
static Settings settings(Effects *e) {
    Settings s = {.plan = receive_plan(&e->studio), .wet = e->enabled,
                  .side = e->width * .01,
                  .pan = e->pan * .01,
                  .amount = e->compress,
                  .cross = e->cross * .001,
                  .low = e->low * 1e-6,
                  .high = e->high * 1e-6};
    for (int j = 0; j < 10; j++)
        for (int c = 0; c < 2; c++) {
            s.cal[j][c] = e->cal.band[j].target[c] * 1e-6;
            s.eq[j][c] = e->eq.band[j].target[c] * 1e-6;
        }
    return s;
}
static void bank_run(Bank *k, const double (*mix)[2], double fade, double *x) {
    double in[] = {x[0], x[1]};
    for (int j = 0; j < 10; j++) {
        Band *f = &k->band[j];
        for (int c = 0; c < 2; c++) {
            f->mix[c] = approach(f->mix[c], mix[j][c], fade);
            double v = f->b * in[c], y = v + f->z1[c];
            f->z1[c] = f->z2[c] - f->a1 * y;
            f->z2[c] = -v - f->a2 * y;
            if (fabs(f->z1[c]) + fabs(f->z2[c]) < 1e-24) f->z1[c] = f->z2[c] = 0;
            x[c] += y * f->mix[c];
        }
    }
}
static double low_pass(double *z, double a, double x) {
    *z += a * (x - *z);
    if (fabs(*z) < 1e-24) *z = 0;
    return *z;
}
static void process(Effects *e, const Settings *s, float *p, float gain) {
    double x[] = {p[0], p[1]};
    e->wet = approach(e->wet, s->wet, e->fade);
    e->side = approach(e->side, s->side, e->fade);
    e->balance = approach(e->balance, s->pan, e->fade);
    e->amount = approach(e->amount, s->amount, e->fade);
    e->feed = approach(e->feed, s->cross, e->fade);
    e->lowMix = approach(e->lowMix, s->low, e->fade);
    e->highMix = approach(e->highMix, s->high, e->fade);
    bank_run(&e->cal, s->cal, e->fade, x);
    for (int c = 0; c < 2; c++) {
        double low = low_pass(&e->lowZ[c], e->lowA, x[c]), high = x[c] - low_pass(&e->highZ[c], e->highA, x[c]);
        x[c] += e->lowMix * low + e->highMix * high;
    }
    bank_run(&e->eq, s->eq, e->fade, x);
    Studio *studio = &e->studio;
    filter_range(studio, s->plan, x, 0, 3, e->fade);
    dynamic_bass(studio, s->plan, x, e->release);
    // 交叉馈送只减弱低频的侧声道：等于把对侧低频以约 0.2 ms 延迟混入，居中的人声与单声道完全不变。
    double mid = (x[0] + x[1]) * .5, diff = (x[0] - x[1]) * .5;
    studio->split = approach(studio->split, s->plan->split, e->fade);
    double bass = low_pass(&studio->sideLow, studio->bassA, diff);
    diff += e->side * (diff - studio->split * bass);
    diff -= e->feed * low_pass(&e->crossZ, e->crossA, diff);
    x[0] = mid + diff;
    x[1] = mid - diff;
    binaural(studio, s->plan->space, x, e->fade);
    filter_range(studio, s->plan, x, 3, 13, e->fade);
    e->peak = fmax(e->peak * e->release, fmax(fabs(x[0]), fabs(x[1])));
    double linked = 1 - e->amount * .75 * (1 - .25 / fmax(.25, e->peak));
    for (int c = 0; c < 2; c++) {
        double fx = x[c] * linked * (1 - fmax(0, c ? -e->balance : e->balance));
        p[c] = (float)((p[c] + e->wet * (fx - p[c])) * gain);
    }
}
