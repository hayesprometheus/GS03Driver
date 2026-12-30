// App（采集、音效、界面）与发送进程共用的环形缓冲和控制区，以及发送端的取数、调速逻辑。可离线测试。
#pragma once
#include <math.h>
#include <stdlib.h>
#include <stdatomic.h>
#include <stdint.h>
#include <string.h>
#include <time.h>

#define RATE 48000
#define NOMINAL 48              // 每个 1 ms USB 帧的标称采样数
#define RING 32768              // 帧，2 的幂
// 目标积压 = 采集每次回调的帧数 + MARGIN。MARGIN 容得下一次约 12 ms 的调度延迟，外加取数一次的量。
#define MARGIN 1024
#define PACKETS 5               // 每个 USB 传输 5 ms
#define CAPTURE_FRAMES 128      // 向 BlackHole 请求的每次回调帧数（约 2.7 ms）
#define MAX_PACKET_FRAMES 50    // 端点最大包长 200 字节
#define PPM_LIMIT 300.0
#define MAGIC 0x47533231u

// 发送端状态
enum { SEND_WAIT, SEND_BUSY, SEND_PLAYING, SEND_DONE, SEND_FAILED };    // BUSY：正在接管或交还声卡

typedef struct {
    uint32_t magic, size;
    _Atomic uint64_t write;    // 仅 App 推进
    _Atomic uint64_t read;     // 仅发送端推进
    _Atomic uint64_t captureBeat, senderBeat;
    _Atomic uint64_t dropped;
    // App → 发送端。发送端会限幅，不信任数值。
    _Atomic int quit, volume, mute, target;    // volume 单位 0.01 dB
    // 发送端 → App
    _Atomic int sender;
    _Atomic uint64_t under, over, errors, gaps;
    char message[256];    // 先写内容，再发布 sender 状态
    float data[RING][2];
} Shared;
_Static_assert(ATOMIC_LLONG_LOCK_FREE == 2 && ATOMIC_INT_LOCK_FREE == 2, "需要无锁原子量");

static inline uint64_t now_ns(void) {
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}

// 目标积压（帧）。对端写入的值先限幅再用。
static inline uint64_t ring_target(Shared *s) {
    int t = atomic_load_explicit(&s->target, memory_order_relaxed);
    return (uint64_t)(t < 480 ? 480 : t > 4800 ? 4800 : t);
}

// ---------- 采集端 ----------
static inline void ring_push(Shared *s, const float *src, unsigned n) {
    uint64_t w = atomic_load_explicit(&s->write, memory_order_relaxed);
    uint64_t r = atomic_load_explicit(&s->read, memory_order_acquire);
    if (n > RING || w - r > RING - n) {
        atomic_fetch_add(&s->dropped, n);
        return;
    }
    for (unsigned i = 0; i < n; i++) {
        s->data[(w + i) & (RING - 1)][0] = src[2 * i];
        s->data[(w + i) & (RING - 1)][1] = src[2 * i + 1];
    }
    atomic_store_explicit(&s->write, w + n, memory_order_release);
}

// ---------- 发送端 ----------
typedef struct {
    double acc, smooth;
    int primed, fade;
    int16_t last[2];
    _Atomic double ppm;
    _Atomic uint64_t under, over;
} Feeder;

static inline int16_t to16(float x) {
    if (!isfinite(x)) return 0;
    return (int16_t)lrintf(fmaxf(-32768.f, fminf(32767.f, x * 32768.f)));
}
static inline int plan_next(Feeder *f, double ppm) {
    f->acc += NOMINAL * (1 + ppm * 1e-6);
    int n = (int)floor(f->acc + 1e-9);
    f->acc -= n;
    return n;
}

// 填满一个传输，返回总帧数。lens 为每个包的帧数。
static inline int feeder_fill(Feeder *f, Shared *s, int16_t *out, int lens[PACKETS]) {
    uint64_t w = atomic_load_explicit(&s->write, memory_order_acquire);
    uint64_t r = atomic_load_explicit(&s->read, memory_order_relaxed);
    uint64_t level = w - r, TARGET = ring_target(s);
    if (level > RING) {
        r = w;
        level = 0;
        f->primed = 0;
    }                                            // 不信任对端索引
    if (f->primed && level > TARGET + 4800) {    // 积压超过约 100 ms，跳到最新位置
        r = w - TARGET;
        level = TARGET;
        f->smooth = 0;
        f->fade = 0;
        atomic_fetch_add(&f->over, 1);
    }
    if (!f->primed && level >= TARGET) {
        r = w - TARGET;
        level = TARGET;
        f->primed = 1;
        f->smooth = 0;
        f->fade = 0;
    }
    double ppm = 0;
    if (f->primed) {
        // 声卡会跟随发送速率，因此只调整每包帧数，不做重采样。
        f->smooth += 0.001 * PACKETS * (((double)level - (double)TARGET) - f->smooth);    // 时间常数约 1 秒
        ppm = fmax(-PPM_LIMIT, fmin(PPM_LIMIT, f->smooth));
        atomic_store_explicit(&f->ppm, ppm, memory_order_relaxed);
    }
    int total = 0;
    for (int k = 0; k < PACKETS; k++) total += lens[k] = plan_next(f, ppm);

    if (f->primed && level < (uint64_t)total) {    // 数据不足：短淡出，等缓冲重新积满
        f->primed = 0;
        atomic_fetch_add(&f->under, 1);
        for (int i = 0; i < total; i++)
            for (int c = 0; c < 2; c++) out[2 * i + c] = i < 64 ? (int16_t)(f->last[c] * (63 - i) / 64) : 0;
        f->last[0] = f->last[1] = 0;
    } else if (!f->primed) {
        memset(out, 0, (size_t)total * 4);
    } else {
        for (int i = 0; i < total; i++) {
            const float *x = s->data[(r + (uint64_t)i) & (RING - 1)];
            for (int c = 0; c < 2; c++) {
                int v = to16(x[c]);
                if (f->fade < 480) v = v * f->fade / 480;
                out[2 * i + c] = (int16_t)v;
            }
            if (f->fade < 480) f->fade++;
        }
        r += (uint64_t)total;
        f->last[0] = out[2 * total - 2];
        f->last[1] = out[2 * total - 1];
    }
    atomic_store_explicit(&s->read, r, memory_order_release);
    return total;
}
