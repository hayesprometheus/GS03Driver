// 离线模拟：采集端 512 帧一块并带调度抖动，发送端 10 ms 一次，两端时钟有偏差。
#include <stdio.h>
#include <stdlib.h>
#include "Core.h"

static Shared *s;
static int16_t out[PACKETS * MAX_PACKET_FRAMES * 2];
static uint64_t made;
// 每帧写入可还原的 32 位计数器，用来验证逐采样连续、无修改。
static void produce(unsigned n) {
    float b[1024];
    for (unsigned i = 0; i < n; i++, made++) {
        b[2 * i] = (float)((int)(made & 0x7fff)) / 32768.f;
        b[2 * i + 1] = (float)((int)((made >> 15) & 0x7fff)) / 32768.f;
    }
    ring_push(s, b, n);
}
static int check(const char *what, int ok) {
    if (!ok) printf("失败：%s\n", what);
    return !ok;
}

static int run(double drift, double hours) {
    Feeder f = {0};
    memset(s, 0, sizeof *s);
    made = 0;
    srand(7);
    double tIn = 0, periodIn = 512.0 / (RATE * (1 + drift * 1e-6)), late = 0;
    int64_t prev = -1;
    int lo = 99, hi = 0, bad = 0;
    long ticks = (long)(hours * 360000), skipped = 0;
    uint64_t minLevel = RING, maxLevel = 0;
    for (long k = 0; k < ticks; k++) {
        double t = k * 0.010 + (rand() % 1000) * 1e-6;    // 发送端抖动 1 ms
        while (tIn + late <= t) {
            produce(512);
            tIn += periodIn;
            late = (rand() % 50 == 0 ? 12e-3 : 2e-3) * rand() / RAND_MAX;
        }
        int fading = !f.primed || f.fade < 480;    // 本次输出含淡入，不做逐采样比对
        int lens[PACKETS], total = feeder_fill(&f, s, out, lens), sum = 0;
        for (int i = 0; i < PACKETS; i++) {
            sum += lens[i];
            if (lens[i] < lo) lo = lens[i];
            if (lens[i] > hi) hi = lens[i];
        }
        if (sum != total || hi > MAX_PACKET_FRAMES) return check("包长", 0);
        if (fading || !f.primed) {
            skipped++;
            prev = -1;
            continue;
        }
        for (int i = 0; i < total; i++) {
            int64_t v = out[2 * i] | (int64_t)out[2 * i + 1] << 15;
            if (prev >= 0 && v != ((prev + 1) & 0x3fffffff)) bad++;
            prev = v;
        }
        uint64_t level = s->write - s->read;
        if (k > 12000) {
            if (level < minLevel) minLevel = level;
            if (level > maxLevel) maxLevel = level;
        }
    }
    printf(
        "时钟差 %+4.0f ppm，%.0f 小时：欠载 %llu，溢出 %llu，不连续 %d，包长 %d–%d，稳定调速 %+.0f ppm，剩余积压 %llu–%llu 帧\n",
        drift, hours, f.under, f.over, bad, lo, hi, atomic_load(&f.ppm), minLevel, maxLevel);
    return check("长时间播放", !f.under && !f.over && !bad && !s->dropped && skipped < 20 && fabs(f.ppm - drift) < 60);
}

int main(void) {
    int bad = 0;
    s = calloc(1, sizeof *s);
    const double drift[] = {0, 13, -13, 100, -100, 250};
    for (int i = 0; i < 6; i++) bad += run(drift[i], 2);

    // 采集中断后静音，恢复后继续；积压过多时跳到最新位置；异常索引不越界。
    Feeder f = {0};
    int lens[PACKETS];
    memset(s, 0, sizeof *s);
    made = 12345;
    for (int i = 0; i < 5; i++) produce(512);
    for (int i = 0; i < 10; i++) feeder_fill(&f, s, out, lens);
    bad += check("中断后欠载计一次并输出静音", f.under == 1 && !f.primed && !out[0] && !out[479]);
    for (int i = 0; i < 5; i++) produce(512);
    feeder_fill(&f, s, out, lens);
    bad += check("恢复播放", f.primed == 1);
    for (int i = 0; i < 20; i++) produce(512);
    feeder_fill(&f, s, out, lens);
    bad += check("积压跳转", f.over == 1 && s->write - s->read < TARGET);
    for (int i = 0; i < 100; i++) produce(512);
    bad += check("写满时丢弃而不覆盖", s->dropped > 0 && s->write - s->read <= RING);
    atomic_store(&s->write, UINT64_MAX / 3);
    feeder_fill(&f, s, out, lens);
    bad += check("异常索引", !f.primed && !out[0]);
    bad += check("满幅与非法值", to16(1.f) == 32767 && to16(-1.f) == -32768 && to16(NAN) == 0 && to16(9.f) == 32767 &&
                                     to16(12345 / 32768.f) == 12345);
    puts(bad ? "核心测试失败" : "核心测试通过");
    free(s);
    return bad != 0;
}
