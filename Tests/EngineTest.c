#include "Bridge.c"
#include <assert.h>
#include <stdio.h>
#undef NDEBUG
static const float presets[7][10] = {{4, 5, 3, 0, -2, -1, 1, 3, 4, 2},
                                     {0, 0, -1, -2, -2, 0, 2, 4, 5, 3},
                                     {2, 3, 1, 0, -1, 0, 1, 2, 2, 1},
                                     {-3, -3, -2, -1, 0, 1, 3, 2, 0, -1},
                                     {6, 6, 5, 2, -1, -1, 0, 0, 0, 0},
                                     {2, 3, 1, 0, -1, 1, 2, 1, 1, 0},
                                     {0}};
static const int widths[7] = {30, 15, 80, 0, 0, 55, 0};
static Bridge *make(void) {
    static int id;
    char p[96];
    snprintf(p, sizeof p, "%s/ring%d", getenv("TEST_DIR"), id++);
    Bridge *b = bridge_new(p);
    assert(b);
    return b;
}
static void drain(Bridge *b) {
    atomic_store(&b->shared->read, atomic_load(&b->shared->write));
}
static void apply(Bridge *b, int k) {
    bridge_eq(b, presets[k]);
    bridge_fx(b, 1, widths[k], 0, 0, 0);
}
// BS.1770 标准的两级 K 加权滤波器，与引擎里的近似曲线相互独立。
typedef struct {
    double x1, x2, y1, y2;
} Two;
static double biquad(Two *s, const double *c, double x) {
    double y = c[0] * x + c[1] * s->x1 + c[2] * s->x2 - c[3] * s->y1 - c[4] * s->y2;
    s->x2 = s->x1;
    s->x1 = x;
    s->y2 = s->y1;
    s->y1 = y;
    return y;
}
typedef struct {
    Two a[2], b[2];
    double sum;
} Meter;
static void measure(Meter *m, const float *p) {
    const double shelf[] = {1.53512485958697, -2.69169618940638, 1.19839281085285, -1.69065929318241, .73248077421585};
    const double high[] = {1, -2, 1, -1.99004745483398, .99007225036621};
    for (int c = 0; c < 2; c++) {
        double v = biquad(&m->b[c], high, biquad(&m->a[c], shelf, p[c]));
        m->sum += v * v;
    }
}
static double pink(double *s) {
    const double p[] = {.99765, .963, .57}, g[] = {.099046, .2965164, 1.0526913};
    double w = rand() / (double)RAND_MAX * 2 - 1, o = w * .1848;
    for (int i = 0; i < 3; i++) {
        s[i] = p[i] * s[i] + w * g[i];
        o += s[i];
    }
    return o;
}
static void loudness_test(void) {
    static float x[1024];
    for (int dark = 0; dark < 3; dark++)
        for (int k = 0; k < 7; k++) {
            Bridge *b = make();
            apply(b, k);
            if (dark == 2) {    // 全部开启：-25 dB 小音量、交叉馈送、一条校正曲线
                const float cal[10] = {3, 3, -2, 1, 0, 0, 2, -4, 3, 2};
                bridge_calibration(b, cal, cal);
                bridge_loudness(b, 1, -25);
                bridge_fx(b, 1, widths[k], 0, 0, 50);
            }
            double m[3] = {0}, s[3] = {0}, lm = 0, ls = 0;
            Meter in = {0}, out = {0};
            srand(3);
            for (int n = 0; n < 940; n++) {
                for (int i = 0; i < 512; i++) {
                    double mid = pink(m) * .03, side = pink(s) * .0095;
                    if (dark == 1) {
                        lm += .23 * (mid - lm);
                        ls += .23 * (side - ls);
                        mid = lm + .35 * (mid - lm);
                        side = ls + .35 * (side - ls);
                    }    // 高频更弱的素材
                    x[2 * i] = (float)(mid + side);
                    x[2 * i + 1] = (float)(mid - side);
                }
                if (n >= 94)
                    for (int i = 0; i < 512; i++) measure(&in, x + 2 * i);
                render(b, x, 512);
                drain(b);
                if (n >= 94)
                    for (int i = 0; i < 512; i++) measure(&out, x + 2 * i);
            }
            double raw = 10 * log10(out.sum / in.sum), fix = b->makeup * .001;
            printf("%s 预设 %d  补偿前 %+.1f dB  补偿 %.1f dB  补偿后 %+.1f dB\n",
                   dark == 2 ? "全部开启"
                   : dark    ? "偏暗素材"
                             : "粉红噪声",
                   k, raw, fix, raw + fix);
            assert(fabs(raw + fix) < (dark == 2 ? 1.6 : 1));    // 低频补得很多时，近似曲线误差略大
            assert(fix <= -20 * log10(b->preamp * 1e-6) + .01);
            bridge_delete(b);
        }
}
// 耳机孔取数：不同时钟偏差下模拟 30 分钟，不应断音；音量、静音、停止按预期。
static void local_test(void) {
    static float in[1024], out[1024];
    const double drift[] = {0, 100, -100};
    for (int d = 0; d < 3; d++) {
        Bridge *b = make();
        Shared *s = b->shared;
        s->volume = 0;
        long t = 0, made = 0;
        double due = 0, peak = 0, err = 0, prev = 0;
        for (long n = 0; n < 30 * 60 * 48000L / 512; n++) {
            for (due += 512 * (1 + drift[d] * 1e-6); made < (long)due;) {
                for (int i = 0; i < 512; i++, t++)
                    in[2 * i] = in[2 * i + 1] = (float)(.5 * sin(6.283185307179586 * 1000 * t / RATE));
                ring_push(s, in, 512);
                made += 512;
            }
            local_pull(&b->local, s, out, 512);
            if (n > 100)
                for (int i = 0; i < 512; i++) {
                    peak = fmax(peak, fabs(out[2 * i]));
                    err = fmax(err, fabs(out[2 * i] - prev));
                    prev = out[2 * i];
                }
            else
                prev = out[1022];
        }
        printf("耳机孔 时钟差 %+.0f ppm：断音 %llu/%llu  峰值 %.3f  最大相邻差 %.4f\n", drift[d], (unsigned long long)s->under,
               (unsigned long long)s->over, peak, err);
        assert(!s->under && !s->over && !s->dropped && peak < .502 && err < .067);
        atomic_store(&s->volume, -2000);
        for (int n = 0; n < 200; n++) {
            ring_push(s, in, 512);
            local_pull(&b->local, s, out, 512);
        }
        assert(fabs(b->local.gain - .1) < .001);
        atomic_store(&s->quit, 1);
        for (int n = 0; n < 20; n++) {
            ring_push(s, in, 512);
            local_pull(&b->local, s, out, 512);
        }
        assert(s->sender == SEND_DONE && fabs(out[1022]) < .001);
        bridge_delete(b);
    }
}
// A 原声：音效关闭时只有限幅器的固定延迟，数据逐位不变。
static void bypass_test(void) {
    Bridge *b = make();
    float x[1024], before[8 * 1024 + 2 * LOOK] = {0};
    for (int k = 0; k < 8; k++) {
        for (int i = 0; i < 1024; i++) x[i] = (float)((i * 7919 + k * 104729) % 65536 - 32768) / 32768.f;
        memcpy(before + 2 * (LOOK - 1) + 1024 * k, x, sizeof x);
        render(b, x, 512);
        drain(b);
        assert(!memcmp(x, before + 1024 * k, sizeof x));
    }
    bridge_delete(b);
}
static double level_at(Bridge *b, double hz, double l, double r, double *right) {
    static float x[1024];
    double a = 0, z = 0, w = 0;
    long t = 0;
    for (int n = 0; n < 140; n++) {
        for (int i = 0; i < 512; i++, t++) {
            double v = .05 * sin(6.283185307179586 * hz * t / RATE);
            x[2 * i] = (float)(l * v);
            x[2 * i + 1] = (float)(r * v);
            if (n >= 46) a += v * v;
        }
        render(b, x, 512);
        drain(b);
        if (n >= 46)
            for (int i = 0; i < 512; i++) {
                z += x[2 * i] * x[2 * i];
                w += x[2 * i + 1] * x[2 * i + 1];
            }
    }
    double pre = 20 * log10(b->preamp * 1e-6);
    if (right) *right = 10 * log10(w / a + 1e-12) - pre;
    return 10 * log10(z / a + 1e-12) - pre;
}
static void new_effects_test(void) {
    const float flat[10] = {0};
    // 等响曲线：1 kHz 处按定义等于 phon 值，低频明显更高
    for (int p = 40; p <= 80; p += 20) assert(fabs(equal_loudness(5, p) - p) < .3);
    printf("60 phon 等响曲线：");
    for (int j = 0; j < 10; j++) printf(" %.1f", equal_loudness(j, 60));
    puts("");
    // 响度补偿与等响曲线的变化相比（80 → 60 phon，即音量低 20 dB）
    Bridge *b = make();
    bridge_eq(b, flat);
    bridge_fx(b, 1, 0, 0, 0, 0);
    bridge_loudness(b, 1, -25);
    printf("音量低 20 dB 的响度补偿（实测/等响曲线）：");
    double mid = level_at(b, 1000, 1, 1, NULL);
    for (int j = 0; j < 10; j++) {
        double got = level_at(b, centers[j], 1, 1, NULL) - mid;
        double iso = 20 - (equal_loudness(j, 80) - equal_loudness(j, 60));
        printf(" %.1f/%.1f", got, iso);
        if (j < 8) assert(got > .45 * iso - .6 && got < iso + 1);    // 有意只补约七成，全补通常偏轰
    }
    puts("");
    fflush(stdout);
    bridge_loudness(b, 1, -5);
    assert(!b->fx.low && !b->fx.high);
    // 校正：中心频率处的实际增益准确
    const float cal[10] = {3, 4, -3, 2, -1, 0, 2, -5, 6, 3};
    bridge_loudness(b, 0, 0);
    bridge_calibration(b, cal, cal);
    double worst = 0;
    for (int j = 0; j < 10; j++) worst = fmax(worst, fabs(level_at(b, centers[j], 1, 1, NULL) - cal[j]));
    printf("校正曲线最大误差 %.2f dB\n", worst);
    assert(worst < .15);
    // 左右耳不同的校正互不影响
    const float other[10] = {-2, -3, 1, 4, 0, 0, -4, 3, 2, 1};
    bridge_calibration(b, cal, other);
    worst = 0;
    for (int j = 0; j < 10; j++) {
        double right, left = level_at(b, centers[j], 1, 1, &right), m[2], s[2];
        worst = fmax(worst, fmax(fabs(left - cal[j]), fabs(right - other[j])));
        stereo_at(&b->fx, centers[j], m, s);
        assert(fabs(20 * log10(m[0]) - left) < .1 && fabs(20 * log10(m[1]) - right) < .1);
    }
    printf("左右耳分别校正最大误差 %.2f dB\n", worst);
    assert(worst < .15);
    // 交叉馈送：居中声音不变；单侧低频漏到对侧，高频基本不漏
    bridge_calibration(b, flat, flat);
    bridge_fx(b, 1, 0, 0, 0, 60);
    for (int j = 0; j < 10; j++) assert(fabs(level_at(b, centers[j], 1, 1, NULL)) < .02);
    double r1, r2, l1 = level_at(b, 100, 1, 0, &r1), l2 = level_at(b, 8000, 1, 0, &r2);
    printf("交叉馈送 60%%：100 Hz 左 %.1f 右 %.1f dB，8 kHz 左 %.1f 右 %.1f dB\n", l1, r1, l2, r2);
    assert(r1 > -14 && r1 < -9 && r2 < -28 && fabs(l2) < .3);
    bridge_delete(b);
    // 限幅：满幅突发加 9 dB 补偿不越界，低于上限时不介入
    b = make();
    bridge_eq(b, flat);
    bridge_fx(b, 1, 0, 0, 0, 0);
    bridge_boost(b, 9);
    static float x[1024];
    double peak = 0, quiet = 0;
    long t = 0;
    for (int n = 0; n < 1200; n++) {
        int loud = (n / 120) % 2;
        for (int i = 0; i < 512; i++, t++)
            for (int c = 0; c < 2; c++)
                x[2 * i + c] = (float)((loud ? 1 : .2) * (rand() % 5 == 0 && loud ? (rand() % 2 ? 1 : -1) : sin(.0131 * t)));
        render(b, x, 512);
        drain(b);
        for (int i = 0; i < 1024; i++) peak = fmax(peak, fabs(x[i]));
        if (!loud && n % 120 == 119) {
            quiet = 0;
            for (int i = 0; i < 1024; i++) quiet = fmax(quiet, fabs(x[i]));
            assert(b->limiter.least == 1);
        }
    }
    printf("补偿 9 dB：满幅输出峰值 %.4f，安静段峰值 %.3f（应为 %.3f）\n", peak, quiet, .2 * pow(10, .45));
    assert(peak <= .97001 && fabs(quiet - .2 * pow(10, .45)) < .01);
    // 听测信号：参考音与待测音电平正确，结束后恢复音乐
    bridge_tone(b, 125, 12, 0);
    double ref = 0, test = 0;
    for (int n = 0; n < 900; n++) {
        for (int i = 0; i < 1024; i++) x[i] = .3f;
        double at = b->tone.clock;
        render(b, x, 512);
        drain(b);
        if (n < 200) continue;
        double m = 0;
        for (int i = 0; i < 1024; i++) m = fmax(m, fabs(x[i]));
        if (at > .1 && at < .4) ref = fmax(ref, m);
        if (at > .8 && at < 1.1) test = fmax(test, m);
    }
    printf("听测信号：参考 %.1f dBFS，待测 %+.1f dB\n", 20 * log10(ref), 20 * log10(test / ref));
    assert(fabs(20 * log10(ref) + 37) < .1 && fabs(20 * log10(test / ref) - 12) < .1);
    // 单耳听测：另一耳完全静音，换耳时没有突跳
    for (int ear = 1; ear <= 2; ear++) {
        bridge_tone(b, 1000, 0, ear);
        double on = 0, off = 0, jump = 0, last[2] = {x[1022], x[1023]};
        for (int n = 0; n < 400; n++) {
            for (int i = 0; i < 1024; i++) x[i] = .3f;
            render(b, x, 512);
            drain(b);
            for (int i = 0; i < 1024; i++) {
                jump = fmax(jump, fabs(x[i] - last[i & 1]));
                last[i & 1] = x[i];
                if (n > 10) {
                    double *m = (i & 1) == ear - 1 ? &on : &off;
                    *m = fmax(*m, fabs(x[i]));
                }
            }
        }
        assert(fabs(20 * log10(on) + 37) < .1 && off == 0 && jump < .003);
    }
    bridge_tone(b, 0, 0, 0);
    bridge_fx(b, 0, 0, 0, 0, 0);
    bridge_boost(b, 0);
    for (int n = 0; n < 50; n++) {
        for (int i = 0; i < 1024; i++) x[i] = .3f;
        render(b, x, 512);
        drain(b);
    }
    for (int i = 0; i < 1024; i++) assert(x[i] == .3f);
    bridge_delete(b);
}
static void test_monitor(void) {
    Bridge *b = make();
    float samples[512] = {.5f, -.25f};
    render(b, samples, 256);
    Monitor m = bridge_monitor(b);
    assert(fabs(m.left + 6.02) < .01 && fabs(m.right + 12.04) < .01);
    assert(m.rate == RATE && fabs(m.queuedMs - 256. / 48) < .001);
    assert(!m.clipped && !m.limited && bridge_monitor(b).left == -120);
    samples[0] = 1.2f;
    render(b, samples, 256);
    assert(bridge_monitor(b).clipped && !bridge_monitor(b).clipped);
    float curve[301], gains[10] = {0};
    bridge_curve(gains, curve, 301);
    for (int i = 0; i <= 300; i++) assert(fabs(curve[i]) < .001);
    gains[5] = 6;
    bridge_curve(gains, curve, 301);
    assert(fabs(curve[170] - 6) < .01);
    bridge_delete(b);
}
static void studio_test(void) {
    Bridge *b = make();
    float peq[] = {1000, 2, 4, 200, 1, 0, 5000, 1, 0}, ears[20] = {0};
    ears[15] = -3;
    bridge_fx(b, 1, 0, 0, 0, 0);
    bridge_studio(b, peq, ears, 0, 0, 0);
    double right, left = level_at(b, 1000, 1, 1, &right);
    assert(fabs(left - 4) < .02 && fabs(right - 1) < .02);
    peq[2] = 0;
    for (int i = 0; i < 20; i++) ears[i] = (float)(i % 7 - 3);
    bridge_studio(b, peq, ears, 0, 0, 0);
    for (int i = 0; i < 10; i++) {
        double mid[2], side[2];
        stereo_at(&b->fx, centers[i], mid, side);
        for (int c = 0; c < 2; c++) assert(fabs(20 * log10(mid[c]) - ears[10 * c + i]) < .05);
    }
    memset(ears, 0, sizeof ears);
    bridge_fx(b, 1, 60, 0, 0, 0);
    bridge_studio(b, peq, ears, 1, 1, 0);
    assert(level_at(b, 30, 1, -1, NULL) < 1 && level_at(b, 4000, 1, -1, NULL) > 3);
    assert(level_at(b, 60, 12, 12, NULL) < 20);
    bridge_fx(b, 1, 0, 0, 0, 0);
    for (int mode = 1; mode <= 2; mode++) {
        bridge_studio(b, peq, ears, 0, 0, mode);
        level_at(b, 500, 1, 0, &right);
        assert(right > -20 && right < -6);
        double m[2], s[2];
        stereo_at(&b->fx, 2000, m, s);
        assert(fabs(level_at(b, 2000, 1, 1, NULL) - 20 * log10(m[0])) < .02);
    }
    bridge_fx(b, 0, 0, 0, 0, 0);
    assert(fabs(level_at(b, 500, 1, 0, &right)) < .01 && right < -100);
    bridge_delete(b);
}
int main(void) {
    studio_test();
    test_monitor();
    bypass_test();
    new_effects_test();
    loudness_test();
    local_test();
    static float x[1024];
    // 满幅正弦扫过各频点：自动余量足够，峰值保护不介入，输出不削波。
    for (int k = 0; k < 7; k++) {
        Bridge *b = make();
        apply(b, k);
        double peak = 0, least = 1, phase = 0;
        for (int f = 0; f < 60; f++) {
            double hz = 25 * pow(700, f / 59.);
            for (int n = 0; n < 40; n++) {
                for (int i = 0; i < 512; i++) {
                    x[2 * i] = x[2 * i + 1] = (float)sin(phase);
                    phase = fmod(phase + 6.283185307179586 * hz / RATE, 6.283185307179586);
                }
                render(b, x, 512);
                drain(b);
                if (n > 20) {
                    for (int i = 0; i < 1024; i++) peak = fmax(peak, fabs(x[i]));
                    least = fmin(least, b->limiter.least);
                }
            }
        }
        printf("预设 %d  余量 %+.1f dB  满幅输出峰值 %.3f\n", k, 20 * log10(b->preamp * 1e-6), peak);
        assert(peak <= 1);
        assert(peak <= .9701 && least > .93);    // 余量足够，限幅最多介入约 0.5 dB
        bridge_delete(b);
    }
    // 单段 +6 dB：扣除余量后中心增益准确，频谱差值不受余量影响。
    const double hz[] = {31, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16000};
    for (int j = 0; j < 10; j++) {
        Bridge *b = make();
        float one[10] = {0};
        one[j] = 6;
        bridge_eq(b, one);
        bridge_fx(b, 1, 0, 0, 0, 0);
        double a = 0, z = 0;
        float db[20];
        long t = 0;
        for (int n = 0; n < 188; n++) {
            for (int i = 0; i < 512; i++, t++) x[2 * i] = x[2 * i + 1] = (float)(.1 * sin(6.283185307179586 * hz[j] * t / RATE));
            float in[1024];
            memcpy(in, x, sizeof x);
            render(b, x, 512);
            drain(b);
            if (n >= 94)
                for (int i = 0; i < 512; i++) {
                    a += in[2 * i] * in[2 * i];
                    z += x[2 * i] * x[2 * i];
                }
            if (n % 8 == 7) bridge_spectrum(b, db);
        }
        double got = 10 * log10(z / a), pre = 20 * log10(b->preamp * 1e-6);
        assert(fabs(got - pre - 6) < .02);
        if (j > 2) assert(fabs(db[j + 10] - db[j] - 6) < .1);
        bridge_delete(b);
    }
    // 反复切换 A/B 与预设无突跳，回到 A 后恢复逐位一致。
    Bridge *b = make();
    float last = 0, step = 0;
    long t = 0;
    for (int n = 0; n < 2000; n++) {
        if (n % 25 == 0) apply(b, (n / 25) % 7);
        if (n % 25 == 12) bridge_fx(b, 0, 0, 0, 0, 0);
        for (int i = 0; i < 512; i++, t++) x[2 * i] = x[2 * i + 1] = (float)(.5 * sin(6.283185307179586 * 200 * t / RATE));
        render(b, x, 512);
        drain(b);
        for (int i = 0; i < 512; i++) {
            step = fmaxf(step, fabsf(x[2 * i] - last));
            last = x[2 * i];
        }
    }
    printf("切换时最大相邻差 %.4f\n", step);
    assert(step < .04);
    bridge_fx(b, 0, 0, 0, 0, 0);
    for (int n = 0; n < 200; n++) {
        memset(x, 0, sizeof x);
        render(b, x, 512);
        drain(b);
    }
    for (int i = 0; i < 1024; i++) x[i] = (float)((i * 7919) % 65536 - 32768) / 32768.f;
    float y[1024];
    memcpy(y, x, sizeof x);
    render(b, x, 512);
    assert(!memcmp(x + 2 * (LOOK - 1), y, sizeof x - 2 * (LOOK - 1) * sizeof(float)));
    drain(b);
    uint64_t t0 = now_ns();
    apply(b, 0);
    bridge_boost(b, 6);
    for (int n = 0; n < 9375; n++) {
        render(b, x, 512);
        drain(b);
    }
    printf("音效处理 100 秒音频耗时 %.2f 秒\n", (now_ns() - t0) / 1e9);
    bridge_delete(b);
    puts("音效引擎测试通过");
}
