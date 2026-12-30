// 发送端：由 App 通过系统密码弹窗以管理员身份启动。只从共享内存取数并送往 GS03 播放端点。
// 不写任何文件；状态和错误都经共享内存交给 App。不打开麦克风端点。
#include <libusb-1.0/libusb.h>
#include <fcntl.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <mach/thread_policy.h>
#include <pthread.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#include "Core.h"

#define VID 0x2d99
#define PID 0x0028
#define EP_OUT 0x01
#define OUT_MAX 200
#define TRANSFERS 5    // 共 25 ms 队列
#define FU_SPEAKER 9

static Shared *shared;
static Feeder feeder;
static _Atomic int quitting, fatal, stopping, inflight, eventsRun = 1;
static _Atomic uint64_t sentFrames, errors, gaps;
static double winMin, prevMin;
static int winCount, winSeen;

static void on_signal(int s) {
    (void)s;
    atomic_store(&quitting, 1);
}
static void say(const char *fmt, ...) {
    char b[sizeof shared->message];
    va_list a;
    va_start(a, fmt);
    vsnprintf(b, sizeof b, fmt, a);
    va_end(a);
    puts(b);
    if (shared && !shared->message[0]) memcpy(shared->message, b, sizeof b);    // 保留最早的原因
}
static Shared *open_shared(const char *path, uid_t owner) {
    // 以该用户的权限打开，管理员权限不能被用来碰该用户本来无权访问的文件。
    int root = geteuid() == 0;
    if (root && seteuid(owner)) {
        puts("切换用户失败");
        return NULL;
    }
    int fd = open(path, O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (root && seteuid(0)) {
        puts("恢复权限失败");
        return NULL;
    }
    struct stat st;
    if (fd < 0) {
        perror("共享文件");
        return NULL;
    }
    if (fstat(fd, &st) || !S_ISREG(st.st_mode) || st.st_uid != owner || st.st_nlink != 1 || st.st_size != sizeof(Shared)) {
        close(fd);
        puts("共享文件不符合预期，已停止");
        return NULL;
    }
    Shared *s = mmap(NULL, sizeof(Shared), PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    close(fd);
    if (s == MAP_FAILED || s->magic != MAGIC || s->size != sizeof(Shared)) {
        puts("共享文件无效");
        return NULL;
    }
    return s;
}
// 等待密码和接管期间积压的旧声音不播放。
static void discard_backlog(void) {
    atomic_store(&shared->read, atomic_load(&shared->write));
    atomic_store(&shared->dropped, 0);
}
static double wanted(void) {
    return fmax(-100, fmin(0, atomic_load(&shared->volume) / 100.0));
}

// ---------- USB ----------
static int set_mute(libusb_device_handle *h, int on) {
    unsigned char v = !!on;
    return libusb_control_transfer(h, 0x21, 0x01, 0x0100, FU_SPEAKER << 8, &v, 1, 500) == 1 ? 0 : -1;
}
static void fill(struct libusb_transfer *t) {
    int lens[PACKETS];
    int total = feeder_fill(&feeder, shared, (int16_t *)t->buffer, lens);
    for (int k = 0; k < PACKETS; k++) t->iso_packet_desc[k].length = (unsigned)lens[k] * 4;
    t->length = total * 4;
}
static void done(struct libusb_transfer *t) {
    if (t->status == LIBUSB_TRANSFER_COMPLETED) {
        for (int k = 0; k < PACKETS; k++)
            if (t->iso_packet_desc[k].status) atomic_fetch_add(&errors, 1);
        // 完成时刻 − 已送帧数：每秒取最小值，相邻两秒突然增大说明漏送了帧。
        double late = now_ns() / 1e9 - (atomic_fetch_add(&sentFrames, PACKETS) + PACKETS) / 1000.0;
        if (!winCount || late < winMin) winMin = late;
        if (++winCount == 1000 / PACKETS) {
            if (winSeen && winMin - prevMin > 0.0015) atomic_fetch_add(&gaps, 1);
            prevMin = winMin;
            winSeen = 1;
            winCount = 0;
        }
    } else if (t->status == LIBUSB_TRANSFER_NO_DEVICE)
        atomic_store(&fatal, 1);
    else
        atomic_fetch_add(&errors, PACKETS);
    if (atomic_load(&stopping) || atomic_load(&fatal)) {
        atomic_fetch_sub(&inflight, 1);
        return;
    }
    fill(t);
    if (libusb_submit_transfer(t)) {
        atomic_store(&fatal, 1);
        atomic_fetch_sub(&inflight, 1);
    }
}
static void realtime(void) {
    mach_timebase_info_data_t tb;
    mach_timebase_info(&tb);
    double ms = 1e6 * tb.denom / tb.numer;
    thread_time_constraint_policy_data_t p = {(uint32_t)(10 * ms), (uint32_t)ms, (uint32_t)(5 * ms), 1};
    thread_policy_set(pthread_mach_thread_np(pthread_self()), THREAD_TIME_CONSTRAINT_POLICY, (thread_policy_t)&p,
                      THREAD_TIME_CONSTRAINT_POLICY_COUNT);
}
static void *event_loop(void *ctx) {
    struct timeval tv = {0, 100000};
    realtime();
    while (atomic_load(&eventsRun)) libusb_handle_events_timeout_completed(ctx, &tv, NULL);
    return NULL;
}
static double volMin, volMax, volNow;
static int get_vol(libusb_device_handle *h, int req, double *db) {
    unsigned char d[2] = {0};
    int r = libusb_control_transfer(h, 0xA1, (uint8_t)req, 0x0201, FU_SPEAKER << 8, d, 2, 500);
    *db = (int16_t)(d[0] | d[1] << 8) / 256.0;
    return r == 2 ? 0 : -1;
}
static int set_vol(libusb_device_handle *h, double db) {
    db = fmax(volMin, fmin(volMax, db));
    int raw = (int)lrint(db * 256), ok = 1;
    unsigned char d[2] = {raw & 255, (raw >> 8) & 255};
    for (int ch = 1; ch <= 2; ch++)
        if (libusb_control_transfer(h, 0x21, 0x01, (uint16_t)(0x0200 | ch), FU_SPEAKER << 8, d, 2, 500) != 2) ok = 0;
    if (ok) volNow = db;
    return ok ? 0 : -1;
}
static libusb_device *find(libusb_context *ctx) {
    libusb_device **list, *hit = NULL;
    ssize_t n = libusb_get_device_list(ctx, &list);
    int matches = 0;
    for (ssize_t i = 0; i < n; i++) {
        struct libusb_device_descriptor d;
        if (!libusb_get_device_descriptor(list[i], &d) && d.idVendor == VID && d.idProduct == PID) {
            hit = list[i];
            matches++;
        }
    }
    int ok = 0;
    struct libusb_config_descriptor *c;
    if (matches == 1 && !libusb_get_config_descriptor(hit, 0, &c)) {
        if (c->bNumInterfaces > 1 && c->interface[1].num_altsetting > 1) {
            const struct libusb_interface_descriptor *a = &c->interface[1].altsetting[1];
            ok = a->bInterfaceNumber == 1 && a->bNumEndpoints == 1 && a->endpoint[0].bEndpointAddress == EP_OUT &&
                 a->endpoint[0].wMaxPacketSize == OUT_MAX;
        }
        libusb_free_config_descriptor(c);
    }
    if (ok)
        libusb_ref_device(hit);
    else {
        say(matches ? "GS03 端点不符或接了多块，已停止" : "打不开 GS03：请确认已插好，并退出其他正在使用 GS03 的程序");
        hit = NULL;
    }
    if (n >= 0) libusb_free_device_list(list, 1);
    return hit;
}

// ---------- 控制：执行 App 的音量、静音、停止请求，并回报状态 ----------
static void publish(void) {
    atomic_store(&shared->under, atomic_load(&feeder.under));
    atomic_store(&shared->over, atomic_load(&feeder.over));
    atomic_store(&shared->errors, atomic_load(&errors));
    atomic_store(&shared->gaps, atomic_load(&gaps));
    atomic_store(&shared->senderBeat, now_ns());
}
static void control_loop(libusb_device_handle *h) {
    int muted = 0;
    publish();
    atomic_store(&shared->sender, SEND_PLAYING);
    while (!atomic_load(&quitting) && !atomic_load(&fatal) && !atomic_load(&shared->quit)) {
        uint64_t t = now_ns();
        // App 崩溃或被强制退出时，自动交还声卡。
        if (t > atomic_load(&shared->captureBeat) + 5000000000ull) {
            say("App 已失去响应，发送端自动停止");
            break;
        }
        double goal = fmax(volMin, fmin(volMax, wanted()));
        if (fabs(goal - volNow) > 0.01) {    // 每 50 ms 最多变化 2 dB
            double next = volNow + fmax(-2, fmin(2, goal - volNow));
            set_vol(h, next);
        }
        int m = atomic_load(&shared->mute) != 0;
        if (m != muted && !set_mute(h, m)) muted = m;
        publish();
        usleep(50000);
    }
    publish();
    atomic_store(&shared->sender, SEND_BUSY);    // 交还可能需要数秒，期间不更新心跳
}

static int play(libusb_context *ctx, libusb_device *dev) {
    libusb_device_handle *h = NULL;
    struct libusb_transfer *t[TRANSFERS] = {0};
    pthread_t thread;
    int rc, captured = 0, claimed = 0, alt = 0, threadOn = 0, haveVol = 0, leaked = 0, config = 0;
    double original = 0;
#define STEP(expr, what)                                                                                                         \
    do {                                                                                                                         \
        if ((rc = (expr)) < 0) {                                                                                                 \
            say("%s失败：%s", what, libusb_error_name(rc));                                                                      \
            goto end;                                                                                                            \
        }                                                                                                                        \
    } while (0)
    STEP(libusb_open(dev, &h), "打开设备");
    STEP(libusb_detach_kernel_driver(h, 1), "接管设备");
    captured = 1;
    if (libusb_get_configuration(h, &config) || config != 1) STEP(libusb_set_configuration(h, 1), "设置 USB 配置");
    STEP(libusb_claim_interface(h, 1), "占用播放接口");
    claimed = 1;
    pthread_create(&thread, NULL, event_loop, ctx);
    threadOn = 1;
    if (get_vol(h, 0x82, &volMin) || get_vol(h, 0x83, &volMax) || get_vol(h, 0x81, &volNow) || volMin >= volMax) {
        say("读取声卡音量失败，为避免突然过响，已停止");
        rc = -1;
        goto end;
    }
    original = volNow;
    haveVol = 1;
    if (set_vol(h, fmin(volNow, wanted()))) {
        say("设置音量失败，已停止");
        rc = -1;
        goto end;
    }
    set_mute(h, 0);
    STEP(libusb_set_interface_alt_setting(h, 1, 1), "启用播放接口");
    alt = 1;
    unsigned char hz[3] = {RATE & 255, (RATE >> 8) & 255, (RATE >> 16) & 255};
    STEP(libusb_control_transfer(h, 0x22, 0x01, 0x0100, EP_OUT, hz, 3, 500), "设置采样率");
    discard_backlog();
    for (int k = 0; k < TRANSFERS; k++) {
        unsigned char *b = calloc(PACKETS, OUT_MAX);
        t[k] = libusb_alloc_transfer(PACKETS);
        if (!b || !t[k]) {
            free(b);
            rc = -1;
            goto end;
        }
        libusb_fill_iso_transfer(t[k], h, EP_OUT, b, PACKETS * OUT_MAX, PACKETS, done, NULL, 0);
        fill(t[k]);
    }
    for (int k = 0; k < TRANSFERS; k++) {
        atomic_fetch_add(&inflight, 1);
        rc = libusb_submit_transfer(t[k]);
        if (rc) {
            atomic_fetch_sub(&inflight, 1);
            say("提交 USB 传输失败：%s", libusb_error_name(rc));
            goto end;
        }
    }
    control_loop(h);
    if (atomic_load(&fatal)) {
        say("USB 传输中断，GS03 可能已断开");
        rc = -1;
    }
end:
    if (haveVol) {
        set_mute(h, 1);
        usleep(20000);
    }    // 先静音，避免截断波形的响声
    atomic_store(&stopping, 1);
    for (int k = 0; k < 40 && atomic_load(&inflight) > 0; k++) usleep(50000);
    if (atomic_load(&inflight) > 0) {
        for (int k = 0; k < TRANSFERS; k++)
            if (t[k]) libusb_cancel_transfer(t[k]);
        for (int k = 0; k < 40 && atomic_load(&inflight) > 0; k++) usleep(50000);
    }
    leaked = atomic_load(&inflight) > 0;
    if (alt) libusb_set_interface_alt_setting(h, 1, 0);
    if (haveVol) {
        set_vol(h, original);
        set_mute(h, 0);
    }
    if (claimed) libusb_release_interface(h, 1);
    if (captured) {
        int r = libusb_attach_kernel_driver(h, 1);
        if (r && !atomic_load(&fatal)) {
            say("交还声卡失败（%s），请重新插拔 GS03", libusb_error_name(r));
            rc = -1;
        }
    }
    if (threadOn) {
        atomic_store(&eventsRun, 0);
        pthread_join(thread, NULL);
    }
    if (!leaked)
        for (int k = 0; k < TRANSFERS; k++)
            if (t[k]) {
                free(t[k]->buffer);
                libusb_free_transfer(t[k]);
            }
    if (h) libusb_close(h);
    return rc < 0;
}

int main(int argc, char **argv) {
    const char *path = NULL;
    const char *su = getenv("SUDO_UID");
    uid_t owner = getuid();
    for (int i = 1; i < argc; i++) {
        int more = i + 1 < argc;
        if (!strcmp(argv[i], "--ping")) {
            printf("euid %d\n", geteuid());
            return 0;
        }
        if (!strcmp(argv[i], "--shm") && more)
            path = argv[++i];
        else if (!strcmp(argv[i], "--uid") && more)
            owner = (uid_t)strtoul(argv[++i], NULL, 10);
        else {
            puts("请从 GM550 Audio Studio 启动");
            return 64;
        }
    }
    if (geteuid() == 0 && su) owner = (uid_t)strtoul(su, NULL, 10);    // 经 sudo 启动时以 sudo 记录的用户为准
    setvbuf(stdout, NULL, _IOLBF, 0);
    if (!path || !(shared = open_shared(path, owner))) return 1;
    if (atomic_load(&shared->quit)) return 0;    // 输入密码期间已取消
    atomic_store(&shared->senderBeat, now_ns());
    atomic_store(&shared->sender, SEND_BUSY);
    signal(SIGINT, on_signal);
    signal(SIGTERM, on_signal);
    signal(SIGHUP, on_signal);
    signal(SIGPIPE, SIG_IGN);
    libusb_context *ctx;
    int rc = libusb_init(&ctx);
    if (rc)
        say("libusb 初始化失败：%s", libusb_error_name(rc));
    else {
        libusb_device *dev = find(ctx);
        rc = !dev;
        if (dev && geteuid()) {
            say("接管声卡需要管理员权限");
            rc = 1;
        } else if (dev)
            rc = play(ctx, dev);
        if (dev) libusb_unref_device(dev);
        libusb_exit(ctx);
    }
    atomic_store(&shared->sender, rc ? SEND_FAILED : SEND_DONE);
    return rc != 0;
}
