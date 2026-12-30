// 由当前音效设置求：1. 不过载所需的整体衰减；2. 衰减后与原声的响度差（由音量补回）。
// 听感加权（ITU-R BS.1770 的 K 加权近似），再乘上典型音乐频谱：1 kHz 以上每倍频程比粉红噪声低 1.5 dB。
static double hearing(double hz) {
    double low = hz * hz / (hz * hz + 38. * 38.);
    double r = hz / 1500, shelf = (1 + 2.51 * r * r * r * r) / (1 + r * r * r * r);
    return low * low * shelf * (hz > 1000 ? pow(hz / 1000, -.5) : 1);
}
static double complex bank_at(const Bank *k, double complex z) {
    double complex h = 1;
    for (int j = 0; j < 10; j++) {
        const Band *f = &k->band[j];
        h += f->target * 1e-6 * f->b * (1 - z * z) / (1 + f->a1 * z + f->a2 * z * z);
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
static double response(const Effects *e, double hz) {
    double complex z = delay_at(hz);
    double complex shelf = 1 + e->low * 1e-6 * pole_at(e->lowA, z) + e->high * 1e-6 * (1 - pole_at(e->highA, z));
    return cabs(bank_at(&e->cal, z) * shelf * bank_at(&e->eq, z));
}
// pre 为线性增益，makeup 单位 dB。
static void headroom(const Effects *e, double *pre, double *makeup) {
    *pre = 1;
    *makeup = 0;
    if (!e->enabled) return;
    double top = 1, sum = 0, ref = 0;
    double width = e->width * .01, side = .1;    // 典型混音的侧声道能量约为中置的十分之一
    for (int k = 0; k <= 400; k++) {
        double hz = 20 * pow(1000, k / 400.), g = response(e, hz), v = hearing(hz);
        double s = (1 + width) * cabs(1 - e->cross * .001 * pole_at(e->crossA, delay_at(hz)));
        top = fmax(top, g);
        sum += v * g * g * (1 + side * s * s);
        ref += v * (1 + side);
    }
    *pre = 1 / (top * (1 + fmax(0, width) * .5));
    *makeup = fmax(0, fmin(-20 * log10(*pre), -10 * log10(sum / ref * (*pre) * (*pre))));    // 补回量不超过衰减量
}
