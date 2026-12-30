// 音频引擎：BlackHole 输入 → 音效 → 共享环形缓冲。USB 发送由独立的管理员进程完成。
#include "Bridge.h"
#include "Core.h"
#include <AudioToolbox/AudioToolbox.h>
#include <CoreAudio/CoreAudio.h>
#include <complex.h>
#undef I
#include <dispatch/dispatch.h>
#include <fcntl.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <unistd.h>
#define MAXN 8192
#include "Effects.h"
#include "Limiter.h"
#include "Loudness.h"
#include "Response.h"
#include "Tone.h"
#include "Scope.h"
#include "Local.h"

struct Bridge {
    Shared *shared;
    int configuring;
    char *path;
    dispatch_source_t beat;
    AudioUnit in, out;
    Local local;
    Effects fx;
    Scope scope;
    Analyzer meter;
    _Atomic int peaks[2], clipped, limited;
    Limiter limiter;
    float level, push;    // 渲染线程独占，平滑后的预留余量与数字补偿
    Tone tone;
    double calDb[2][10];
    _Atomic int boost;     // 硬件音量补不回来的部分，千分之一 dB
    _Atomic int preamp;    // 目标余量，百万分之一
    _Atomic int makeup;    // 响度补偿，千分之一 dB
    _Atomic int error;
    _Atomic uint64_t captured, signal;
    float scratch[MAXN * 2];
};

static void refresh(Bridge *b) {
    if (b->configuring || !b->shared) return;
    double pre, makeup;
    headroom(&b->fx, &pre, &makeup);
    atomic_store(&b->preamp, (int)(1e6 * pre));
    atomic_store(&b->makeup, (int)lrint(1000 * makeup));
}

Bridge *bridge_new(const char *path) {
    Bridge *b = calloc(1, sizeof *b);
    if (!b) return NULL;
    b->meter.setup = vDSP_create_fftsetup(12, kFFTRadix2);
    b->path = strdup(path);
    int fd = open(path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
    if (fd >= 0 && !ftruncate(fd, sizeof(Shared))) {
        void *p = mmap(NULL, sizeof(Shared), PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
        if (p != MAP_FAILED) b->shared = p;
    }
    if (fd >= 0) close(fd);
    if (!b->shared || !b->meter.setup || !b->path) {
        bridge_delete(b);
        return NULL;
    }
    vDSP_hann_window(b->meter.win, NFFT, vDSP_HANN_DENORM);
    b->scope.rate = RATE;
    b->level = b->push = 1;
    b->preamp = 1000000;
    effects_init(&b->fx, RATE);
    limiter_init(&b->limiter, RATE);
    Shared *s = b->shared;
    atomic_store(&s->volume, -2000);
    atomic_store(&s->target, 512 + MARGIN);
    atomic_store(&s->captureBeat, now_ns());
    s->size = sizeof(Shared);
    s->magic = MAGIC;
    // 心跳不放在主线程，界面忙或弹窗时发送端不会误判 App 已退出。
    b->beat = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0));
    dispatch_source_set_timer(b->beat, DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC, 50 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(b->beat, ^{
      atomic_store(&s->captureBeat, now_ns());
    });
    dispatch_resume(b->beat);
    return b;
}
void bridge_volume(Bridge *b, double db) {
    atomic_store(&b->shared->volume, (int)lrint(100 * fmax(-100, fmin(0, db))));
}
void bridge_mute(Bridge *b, int on) {
    atomic_store(&b->shared->mute, !!on);
}
void bridge_quit(Bridge *b) {
    atomic_store(&b->shared->quit, 1);
}
static int gain_code(double db) {
    return (int)lrint(1e6 * (pow(10, db / 20) - 1));
}
static void set_eq(Bank *bank, const float *db) {
    for (int j = 0; j < 10; j++) bank->band[j].target[0] = bank->band[j].target[1] = gain_code(fmax(-6, fmin(6, db[j])));
}
void bridge_curve(const float *gains, float *db, int count) {
    Bank bank = {0};
    bank_init(&bank, RATE);
    set_eq(&bank, gains);
    for (int i = 0; i < count; i++) {
        double hz = 20 * pow(1000, i / fmax(1, count - 1));
        double amplitude = cabs(bank_at(&bank, delay_at(hz), 0));
        db[i] = (float)(20 * log10(fmax(1e-6, amplitude)));
    }
}
void bridge_eq(Bridge *b, const float *db) {
    set_eq(&b->fx.eq, db);
    refresh(b);
}
// 校正曲线要求各中心频率处的实际增益准确，相邻频段会互相叠加，所以迭代求出各段的设置。
void bridge_calibration(Bridge *b, const float *left, const float *right) {
    Bank *k = &b->fx.cal;
    const float *db[] = {left, right};
    double want[2][10], set[10];
    int same = 1;
    for (int c = 0; c < 2; c++)
        for (int j = 0; j < 10; j++) {
            want[c][j] = fmax(-6, fmin(6, db[c][j]));
            same &= want[c][j] == b->calDb[c][j];
        }
    if (same) return;
    for (int c = 0; c < 2; c++) {
        memcpy(set, want[c], sizeof set);
        for (int n = 0; n < 25; n++) {
            for (int j = 0; j < 10; j++) k->band[j].target[c] = gain_code(set[j]);
            for (int j = 0; j < 10; j++)
                set[j] = fmax(-14, fmin(10, set[j] + .7 * (want[c][j] - 20 * log10(cabs(bank_at(k, delay_at(centers[j]), c))))));
        }
    }
    memcpy(b->calDb, want, sizeof want);
    refresh(b);
}
void bridge_fx(Bridge *b, int enabled, int width, int pan, int compress, int cross) {
    b->fx.width = (int)fmax(-100, fmin(100, width));
    b->fx.pan = (int)fmax(-100, fmin(100, pan));
    b->fx.compress = !!compress;
    b->fx.cross = (int)(8 * fmax(0, fmin(100, cross)));    // 100% 对应低频侧声道减弱 80%
    b->fx.enabled = !!enabled;
    refresh(b);
}
// 小音量响度补偿：音量每低 1 dB，最低频补 0.35 dB，最高频补 0.07 dB，约为 ISO 226 等响曲线差值的七成。
void bridge_loudness(Bridge *b, int on, double volume) {
    double down = on ? fmax(0, fmin(32, -5 - volume)) : 0;
    b->fx.low = gain_code(.35 * down);
    b->fx.high = gain_code(.07 * down);
    refresh(b);
}
void bridge_boost(Bridge *b, double db) {
    atomic_store(&b->boost, (int)lrint(1000 * fmax(0, fmin(9, db))));
}
void bridge_tone(Bridge *b, int hz, double db, int ear) {
    atomic_store(&b->tone.ear, ear);
    atomic_store(&b->tone.db, (int)lrint(1000 * db));
    atomic_store(&b->tone.hz, hz);
}
double bridge_equal_loudness(int j, double phon) {
    return j < 0 || j > 9 ? 0 : equal_loudness(j, phon);
}
int bridge_spectrum(Bridge *b, float *db) {
    if (!atomic_load_explicit(&b->scope.ready, memory_order_acquire)) return 0;
    analyze(&b->meter, &b->scope, db);
    atomic_store_explicit(&b->scope.ready, 0, memory_order_release);
    return 1;
}
void bridge_message(Bridge *b, char *out, int size) {
    if (size < 1) return;
    int n = 0;
    for (; n < size - 1 && n < (int)sizeof b->shared->message && b->shared->message[n]; n++) out[n] = b->shared->message[n];
    out[n] = 0;
}

static void render(Bridge *b, float *x, unsigned n) {
    Settings fx = settings(&b->fx);
    float goal = atomic_load(&b->preamp) >= 1000000 ? 1 : atomic_load(&b->preamp) * 1e-6f;
    int boost = atomic_load(&b->boost), hz = atomic_load(&b->tone.hz), ear = atomic_load(&b->tone.ear);
    double toneDb = atomic_load(&b->tone.db) * .001;
    if (hz) fx.wet = 0;    // 听测时不经过任何音效
    float push = boost && fx.wet > 0 ? powf(10, boost / 20000.f) : 1;
    if (!hz && b->tone.mix == 0) {
        b->tone.clock = 0;
        b->tone.now = toneDb;
    }
    unsigned active = 0;
    float peak[2] = {0};
    int clipped = 0;
    b->limiter.least = 1;
    for (unsigned i = 0; i < n; i++) {
        float *p = x + 2 * i;
        clipped |= fabsf(p[0]) > 1 || fabsf(p[1]) > 1;
        for (int c = 0; c < 2; c++) p[c] = isfinite(p[c]) ? fminf(1, fmaxf(-1, p[c])) : 0;
        if (hz || b->tone.mix > 0) {
            b->tone.mix = approach(b->tone.mix, hz ? 1 : 0, 1 / (.02 * RATE));
            double v = hz ? tone_sample(&b->tone, hz, toneDb) : 0;
            for (int c = 0; c < 2; c++) {
                b->tone.side[c] = approach(b->tone.side[c], !ear || ear == c + 1, 1 / (.02 * RATE));    // 换耳时淡入淡出
                p[c] = (float)(p[c] * (1 - b->tone.mix) + v * b->tone.side[c] * b->tone.mix);
            }
        }
        active += fabsf(p[0]) + fabsf(p[1]) > 0.00001f;
        float level = hz ? 1 : goal;
        b->level += fminf(.0005f, fmaxf(-.0005f, level - b->level));
        if (fabsf(level - b->level) < 1e-6f) b->level = level;
        b->push += fminf(.0005f, fmaxf(-.0005f, push - b->push));
        if (fabsf(push - b->push) < 1e-6f) b->push = push;
        float l = p[0] * b->level, r = p[1] * b->level;
        process(&b->fx, &fx, p, b->level);
        collect(&b->scope, l, r, p);
        if (b->push != 1)
            for (int c = 0; c < 2; c++) p[c] *= b->push;
        limit(&b->limiter, p, 1 - .03 * b->fx.wet);
        for (int c = 0; c < 2; c++) peak[c] = fmaxf(peak[c], fabsf(p[c]));
    }
    // 每块只发布一次，界面读取后归零，保留两次刷新之间的瞬时峰值。
    for (int c = 0; c < 2; c++) {
        int next = (int)lrintf(peak[c] * 1000000);
        int prior = atomic_load(&b->peaks[c]);
        if (next > prior) atomic_store(&b->peaks[c], next);
    }
    if (clipped) atomic_store(&b->clipped, 1);
    if (b->limiter.least < 1) atomic_store(&b->limited, 1);
    atomic_fetch_add(&b->signal, active);
    atomic_fetch_add(&b->captured, n);
    ring_push(b->shared, x, n);
}
static OSStatus capture(void *ctx, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *ts, UInt32 bus, UInt32 n,
                        AudioBufferList *unused) {
    (void)bus;
    (void)unused;
    Bridge *b = ctx;
    if (n > MAXN) {
        atomic_store(&b->error, kAudioUnitErr_TooManyFramesToProcess);
        return noErr;
    }
    AudioBufferList list = {.mNumberBuffers = 1, .mBuffers = {{2, n * 8, b->scratch}}};
    OSStatus s = AudioUnitRender(b->in, flags, ts, 1, n, &list);
    if (s) {
        atomic_store(&b->error, s);
        return noErr;
    }
    if (*flags & kAudioUnitRenderAction_OutputIsSilence) memset(b->scratch, 0, n * 8);
    render(b, b->scratch, n);
    return noErr;
}
#define CHECK(expr)                                                                                                              \
    do {                                                                                                                         \
        OSStatus s_ = (expr);                                                                                                    \
        if (s_) return s_;                                                                                                       \
    } while (0)
int bridge_bound(Bridge *b, uint32_t id) {
    UInt32 v = 0, size = 4;
    return b->in && !AudioUnitGetProperty(b->in, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &v, &size) &&
           v == id;
}
int32_t bridge_start(Bridge *b, uint32_t id) {
    if (!id || b->in) return kAudio_ParamError;
    AudioComponentDescription desc = {kAudioUnitType_Output, kAudioUnitSubType_HALOutput, kAudioUnitManufacturer_Apple, 0, 0};
    AudioComponent comp = AudioComponentFindNext(NULL, &desc);
    if (!comp) return kAudio_ParamError;
    CHECK(AudioComponentInstanceNew(comp, &b->in));
    UInt32 on = 1, off = 0;
    CHECK(AudioUnitSetProperty(b->in, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &on, 4));
    CHECK(AudioUnitSetProperty(b->in, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &off, 4));
    CHECK(AudioUnitSetProperty(b->in, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, 4));
    AudioStreamBasicDescription f = {RATE, kAudioFormatLinearPCM, kAudioFormatFlagsNativeFloatPacked, 8, 1, 8, 2, 32, 0};
    CHECK(AudioUnitSetProperty(b->in, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &f, sizeof f));
    AURenderCallbackStruct cb = {capture, b};
    CHECK(AudioUnitSetProperty(b->in, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0, &cb, sizeof cb));
    // 缩短每次回调的帧数以降低延迟。只影响本进程；设备不接受时沿用默认值。
    UInt32 frames = CAPTURE_FRAMES;
    UInt32 size = 4;
    AudioUnitSetProperty(b->in, kAudioDevicePropertyBufferFrameSize, kAudioUnitScope_Global, 0, &frames, 4);
    if (AudioUnitGetProperty(b->in, kAudioDevicePropertyBufferFrameSize, kAudioUnitScope_Global, 0, &frames, &size) || frames > 4096)
        frames = 512;
    atomic_store(&b->shared->target, (int)frames + MARGIN);
    CHECK(AudioUnitInitialize(b->in));
    if (!bridge_bound(b, id)) return kAudio_ParamError;    // 绝不落到实体麦克风
    return AudioOutputUnitStart(b->in);
}
static OSStatus play_local(void *ctx, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *ts, UInt32 bus, UInt32 n,
                           AudioBufferList *io) {
    (void)flags;
    (void)ts;
    (void)bus;
    Bridge *b = ctx;
    if (io->mNumberBuffers != 1 || io->mBuffers[0].mDataByteSize < n * 8) return noErr;
    local_pull(&b->local, b->shared, io->mBuffers[0].mData, n);
    return noErr;
}
int bridge_output_bound(Bridge *b, uint32_t id) {
    UInt32 v = 0, size = 4;
    return b->out &&
           !AudioUnitGetProperty(b->out, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &v, &size) && v == id;
}
int32_t bridge_start_output(Bridge *b, uint32_t id) {
    if (!id || b->out) return kAudio_ParamError;
    AudioComponentDescription desc = {kAudioUnitType_Output, kAudioUnitSubType_HALOutput, kAudioUnitManufacturer_Apple, 0, 0};
    AudioComponent comp = AudioComponentFindNext(NULL, &desc);
    if (!comp) return kAudio_ParamError;
    CHECK(AudioComponentInstanceNew(comp, &b->out));
    CHECK(AudioUnitSetProperty(b->out, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, 4));
    AudioStreamBasicDescription f = {RATE, kAudioFormatLinearPCM, kAudioFormatFlagsNativeFloatPacked, 8, 1, 8, 2, 32, 0};
    CHECK(AudioUnitSetProperty(b->out, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &f, sizeof f));
    AURenderCallbackStruct cb = {play_local, b};
    CHECK(AudioUnitSetProperty(b->out, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &cb, sizeof cb));
    UInt32 frames = 256;    // 耳机孔输出每次约 5 ms
    AudioUnitSetProperty(b->out, kAudioDevicePropertyBufferFrameSize, kAudioUnitScope_Global, 0, &frames, 4);
    CHECK(AudioUnitInitialize(b->out));
    if (!bridge_output_bound(b, id)) return kAudio_ParamError;
    atomic_store(&b->shared->read, atomic_load(&b->shared->write));
    atomic_store(&b->shared->senderBeat, now_ns());
    atomic_store(&b->shared->sender, SEND_PLAYING);
    return AudioOutputUnitStart(b->out);
}
void bridge_delete(Bridge *b) {
    if (!b) return;
    if (b->out) {
        AudioOutputUnitStop(b->out);
        AudioUnitUninitialize(b->out);
        AudioComponentInstanceDispose(b->out);
    }
    if (b->in) {
        AudioOutputUnitStop(b->in);
        AudioUnitUninitialize(b->in);
        AudioComponentInstanceDispose(b->in);
    }
    if (b->beat) {
        // 等待正在执行的心跳结束后再解除映射。
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        dispatch_source_set_cancel_handler(b->beat, ^{
          dispatch_semaphore_signal(done);
        });
        dispatch_source_cancel(b->beat);
        dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
        dispatch_release(b->beat);
        dispatch_release(done);
    }
    if (b->shared) {
        atomic_store(&b->shared->quit, 1);
        munmap(b->shared, sizeof(Shared));
        if (b->path) unlink(b->path);
    }
    if (b->meter.setup) vDSP_destroy_fftsetup(b->meter.setup);
    free(b->path);
    free(b);
}
Snapshot bridge_stats(Bridge *b) {
    Shared *s = b->shared;
    uint64_t beat = atomic_load(&s->senderBeat);
    return (Snapshot){.captured = b->captured,
                      .signalFrames = b->signal,
                      .breaks = s->under + s->over,
                      .usbIssues = s->errors + s->gaps,
                      .makeup = atomic_load(&b->makeup) / 1000.,
                      .captureError = b->error, .bufferMs = (atomic_load(&s->target) - PACKETS * NOMINAL / 2) / 48.,
                      .sender = s->sender,
                      .alive = beat && now_ns() < beat + 3000000000ull};
}

Monitor bridge_monitor(Bridge *b) {
    uint64_t read = atomic_load(&b->shared->read);
    uint64_t queued = atomic_load(&b->shared->write) - read;
    return (Monitor){.left = 20 * log10(fmax(1, atomic_exchange(&b->peaks[0], 0)) / 1e6),
                     .right = 20 * log10(fmax(1, atomic_exchange(&b->peaks[1], 0)) / 1e6),
                     .queuedMs = queued <= RING ? queued * 1000. / RATE : 0,
                     .rate = RATE,
                     .clipped = atomic_exchange(&b->clipped, 0),
                     .limited = atomic_exchange(&b->limited, 0)};
}

static double bounded(double x, double lo, double hi) {
    return fmax(lo, fmin(hi, x));
}
// 将每个中心频率的期望校正量转换为串联滤波器的设置，消除相邻频段的叠加误差。
static void fit_ears(StudioPlan *plan, const float *ears) {
    double set[2][10], next[2][10], want[2][10];
    int flat = 1;
    for (int c = 0; c < 2; c++) {
        for (int i = 0; i < 10; i++) {
            set[c][i] = want[c][i] = bounded(ears[c * 10 + i], -6, 6);
            flat &= set[c][i] == 0;
        }
    }
    for (int step = 0; step <= 10; step++) {
        for (int i = 0; i < 10; i++) plan->bands[3 + i] = bell(centers[i], 2, set[0][i], set[1][i]);
        if (flat || step == 10) break;
        double error = 0;
        for (int i = 0; i < 10; i++) {
            double complex z = delay_at(centers[i]);
            for (int c = 0; c < 2; c++) {
                double gain = 1;
                for (int j = 3; j < 13; j++) gain *= bell_at(&plan->bands[j], z, c);
                double delta = want[c][i] - 20 * log10(gain);
                error = fmax(error, fabs(delta));
                next[c][i] = bounded(set[c][i] + .85 * delta, -12, 10);
            }
        }
        if (error < .01) break;
        memcpy(set, next, sizeof set);
    }
}
void bridge_begin_mix(Bridge *b) { b->configuring = 1; }
void bridge_studio(Bridge *b, const float *peq, const float *ears, int dynamicBass, int split, int space) {
    StudioPlan *plan = &b->fx.design;
    plan->dynamic = !!dynamicBass;
    plan->split = !!split;
    plan->space = space == 1 || space == 2 ? space : 0;
    for (int i = 0; i < 3; i++) {
        double db = bounded(peq[3 * i + 2], -6, 6);
        plan->bands[i] = bell(bounded(peq[3 * i], 20, 20000), bounded(peq[3 * i + 1], .3, 8), db, db);
    }
    fit_ears(plan, ears);
    Studio *s = &b->fx.studio;
    s->slots[s->writer] = *plan;
    s->writer = atomic_exchange(&s->pending, s->writer | 4) & 3;
    b->configuring = 0;
    refresh(b);
}

// 仅用于曲线预览，无设备、文件或定时器。
Bridge *bridge_preview(void) {
    Bridge *b = calloc(1, sizeof *b);
    if (b) effects_init(&b->fx, RATE);
    return b;
}
void bridge_preview_end(Bridge *b, float *left, float *right, int count) {
    for (int i = 0; i < count; i++) {
        double mid[2], side[2];
        stereo_at(&b->fx, 20 * pow(1000, i / fmax(1, count - 1)), mid, side);
        left[i] = (float)(20 * log10(fmax(1e-6, hypot(mid[0], side[0]) / sqrt(2))));
        right[i] = (float)(20 * log10(fmax(1e-6, hypot(mid[1], side[1]) / sqrt(2))));
    }
    free(b);
}
