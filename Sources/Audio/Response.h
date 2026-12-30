// 由当前音效设置求：1. 不过载所需的整体衰减；2. 衰减后与原声的响度差（由音量补回）。
// 听感加权（ITU-R BS.1770 的 K 加权近似），再乘上典型音乐频谱：1 kHz 以上每倍频程比粉红噪声低 1.5 dB。
static double hearing(double hz) {
    double low = hz * hz / (hz * hz + 38. * 38.);
    double r = hz / 1500, shelf = (1 + 2.51 * r * r * r * r) / (1 + r * r * r * r);
    return low * low * shelf * (hz > 1000 ? pow(hz / 1000, -.5) : 1);
}
static double complex bank_at(const Bank *k, double complex z, int c) {
    double complex h = 1;
    for (int j = 0; j < 10; j++) {
        const Band *f = &k->band[j];
        h += f->target[c] * 1e-6 * f->b * (1 - z * z) / (1 + f->a1 * z + f->a2 * z * z);
    }
    return h;
}
static double complex pole_at(double a, double complex z) {
    return a / (1 - (1 - a) * z);
}
static double complex delay_at(double hz) {
    return cexp(-_Complex_I * 6.283185307179586 * hz / RATE);
}
// 中置声道的完整频率响应（校正、响度补偿、均衡依次相乘）
static double response(const Effects *e, double hz, int c) {
    double complex z = delay_at(hz);
    double complex shelf = 1 + e->low * 1e-6 * pole_at(e->lowA, z) + e->high * 1e-6 * (1 - pole_at(e->highA, z));
    return cabs(bank_at(&e->cal, z, c) * shelf * bank_at(&e->eq, z, c));
}
// 输入为同相（mid）或反相（side）时，每耳的静态传递函数。动态处理按未触发计算。
static double bell_at(const Bell *f, double complex z, int c) {
    return cabs(1 + f->gain[c] * f->b * (1 - z * z) / (1 + f->a1 * z + f->a2 * z * z));
}
static void stereo_at(const Effects *e, double hz, double *mid, double *side) {
    double complex z = delay_at(hz);
    double common = 1;
    for (int i = 0; i < 3; i++) common *= bell_at(&e->design.bands[i], z, 0);
    double complex near = 1, far = 0;
    if (e->design.space) {
        int game = e->design.space == 1;
        double complex pinna = delay_at(5 * hz) - delay_at(8 * hz);
        near = game ? .83 + .06 * pinna : .76 + .05 * pinna + .10 * delay_at(523 * hz);
        far = pole_at(e->studio.shadowA, z) * (game ? .23 * delay_at(15 * hz) : .32 * delay_at(25 * hz));
        if (!game) far -= .08 * delay_at(877 * hz);
    }
    double complex split = e->design.split ? 1 - pole_at(e->studio.bassA, z) : 1;
    double width = cabs((1 + e->width * .01 * split) * (1 - e->cross * .001 * pole_at(e->crossA, z)));
    for (int c = 0; c < 2; c++) {
        double g = common * response(e, hz, c) * (1 - fmax(0, (c ? -1 : 1) * e->pan * .01));
        for (int i = 3; i < 13; i++) g *= bell_at(&e->design.bands[i], z, c);
        mid[c] = g * cabs(near + far);
        side[c] = g * width * cabs(near - far);
    }
}
// pre 为线性增益，makeup 单位 dB。
static void headroom(const Effects *e, double *pre, double *makeup) {
    *pre = 1;
    *makeup = 0;
    if (!e->enabled) return;
    double top = 1, sum = 0, ref = 0;
    double width = e->width * .01, side = .1;    // 典型混音的侧声道能量约为中置的十分之一
    for (int k = 0; k <= 400; k++) {
        double hz = 20 * pow(1000, k / 400.), v = hearing(hz), m[2], s[2];
        stereo_at(e, hz, m, s);
        for (int c = 0; c < 2; c++) {
            top = fmax(top, fmax(m[c], s[c] / (1 + fmax(0, width))));
            sum += .5 * v * (m[c] * m[c] + side * s[c] * s[c]);
        }
        ref += v * (1 + side);
    }
    *pre = 1 / (top * (1 + fmax(0, width) * .5));
    *makeup = fmax(0, fmin(-20 * log10(*pre), -10 * log10(sum / ref * (*pre) * (*pre))));    // 补回量不超过衰减量
}
