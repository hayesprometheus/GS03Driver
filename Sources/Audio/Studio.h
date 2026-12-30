// 主线程计算滤波器，渲染线程只在块边界接收完整配置。
typedef struct {
    double b, a1, a2, gain[2];
} Bell;
typedef struct {
    Bell bands[13];    // 前三段 PEQ，后十段分耳校正
    int dynamic, split, space;
} StudioPlan;
typedef struct {
    StudioPlan slots[3];
    Bell current[3];
    int writer, reader;
    _Atomic int pending;
    double z1[13][2], z2[13][2], gain[13][2];
    double bass[2], envelope, reduction, sideLow, split, shadow[2], game, cinema;
    double history[2][1024], filtered[2][32];
    unsigned cursor;
    double bassA, shadowA;
} Studio;

static Bell bell(double hz, double q, double left, double right) {
    double w = 6.283185307179586 * hz / RATE, alpha = sin(w) / (2 * q);
    return (Bell){.b = alpha / (1 + alpha), .a1 = -2 * cos(w) / (1 + alpha), .a2 = (1 - alpha) / (1 + alpha),
                  .gain = {pow(10, left / 20) - 1, pow(10, right / 20) - 1}};
}

static const StudioPlan *receive_plan(Studio *s) {
    // 低两位是空闲槽，下一个位表示有新数据。双方只交换自己独占的槽。
    if (atomic_load(&s->pending) & 4) s->reader = atomic_exchange(&s->pending, s->reader) & 3;
    return &s->slots[s->reader];
}

static void filter_range(Studio *s, const StudioPlan *plan, double *x, int start, int end, double fade) {
    for (int i = start; i < end; i++) {
        const Bell *f = &plan->bands[i];
        // 改变中心频率或 Q 时先淡出旧滤波器，清空状态后再切换系数。
        int retune = 0;
        if (i < 3) {
            Bell *active = &s->current[i];
            if (s->gain[i][0] == 0) *active = *f;
            retune = active->a1 != f->a1 || active->a2 != f->a2;
            if (retune) f = active;
        }
        for (int c = 0; c < 2; c++) {
            double target = retune ? 0 : f->gain[c];
            double g = s->gain[i][c] = approach(s->gain[i][c], target, fade);
            if (g == 0) {
                s->z1[i][c] = s->z2[i][c] = 0;
                continue;
            }
            double v = f->b * x[c], y = v + s->z1[i][c];
            s->z1[i][c] = s->z2[i][c] - f->a1 * y;
            s->z2[i][c] = -v - f->a2 * y;
            if (fabs(s->z1[i][c]) + fabs(s->z2[i][c]) < 1e-24) s->z1[i][c] = s->z2[i][c] = 0;
            x[c] += g * y;
        }
    }
}

// 低架动态均衡，左右联动，峰值超过 -12 dBFS 后逐步压低低频。
static void dynamic_bass(Studio *s, const StudioPlan *plan, double *x, double release) {
    for (int c = 0; c < 2; c++) low_pass(&s->bass[c], s->bassA, x[c]);
    s->envelope = fmax(s->envelope * release, fmax(fabs(s->bass[0]), fabs(s->bass[1])));
    double goal = plan->dynamic ? .55 * (1 - .25 / fmax(.25, s->envelope)) : 0;
    s->reduction += (goal - s->reduction) * .006;
    for (int c = 0; c < 2; c++) x[c] -= s->reduction * s->bass[c];
}

// 双虚拟扬声器的简化 HRTF。近耳有耳廓反射，远耳延时和低通模拟头影，影院另加早期反射。
static void binaural(Studio *s, int mode, double *x, double fade) {
    s->game = approach(s->game, mode == 1, fade);
    s->cinema = approach(s->cinema, mode == 2, fade);
    unsigned pos = s->cursor++ & 1023;
    for (int c = 0; c < 2; c++) {
        s->history[c][pos] = x[c];
        s->filtered[c][pos & 31] = low_pass(&s->shadow[c], s->shadowA, x[c]);
    }
    for (int c = 0; c < 2; c++) {
        const double *near = s->history[c], *far = s->history[1 - c];
        double pinna = near[(pos - 5) & 1023] - near[(pos - 8) & 1023];
        double game = .83 * x[c] + .06 * pinna + .23 * s->filtered[1 - c][(pos - 15) & 31];
        double cinema = .76 * x[c] + .05 * pinna + .32 * s->filtered[1 - c][(pos - 25) & 31]
                        + .10 * near[(pos - 523) & 1023] - .08 * far[(pos - 877) & 1023];
        x[c] += s->game * (game - x[c]) + s->cinema * (cinema - x[c]);
    }
}
