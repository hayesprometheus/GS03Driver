#include <stdint.h>
typedef struct Bridge Bridge;
typedef struct {
    uint64_t captured, signalFrames, breaks, usbIssues;
    double makeup;      // B 增强需要补回的音量，单位 dB
    double bufferMs;    // 环形缓冲的平均积压，毫秒
    int32_t captureError, sender, alive;
} Snapshot;
// sender：0 未连接，1 正在接管或交还，2 播放中，3 已结束，4 失败
Bridge *bridge_new(const char *path);
int32_t bridge_start(Bridge *, uint32_t input);
int bridge_bound(Bridge *, uint32_t input);
// 耳机孔输出（不经发送进程）
int32_t bridge_start_output(Bridge *, uint32_t output);
int bridge_output_bound(Bridge *, uint32_t output);
void bridge_volume(Bridge *, double db);
void bridge_mute(Bridge *, int);
void bridge_quit(Bridge *);
void bridge_message(Bridge *, char *out, int size);
void bridge_delete(Bridge *);
Snapshot bridge_stats(Bridge *);
void bridge_eq(Bridge *, const float *db);             // 10 段，±6 dB
void bridge_calibration(Bridge *, const float *left, const float *right);    // 左右耳各 10 段 GM550 校正，±6 dB
void bridge_fx(Bridge *, int enabled, int width, int pan, int compress, int cross);
void bridge_loudness(Bridge *, int on, double volume);    // 小音量响度补偿
void bridge_boost(Bridge *, double db);                   // 音量接近最大时的数字补偿，由限幅器保护
void bridge_tone(Bridge *, int hz, double db, int ear);    // 听测信号，0 Hz 关闭；ear：0 双耳，1 左耳，2 右耳
double bridge_equal_loudness(int band, double phon);
int bridge_spectrum(Bridge *, float *db);

typedef struct {
    double left, right, queuedMs;    // 限幅后、输出音量前的峰值（dBFS），实时排队时长
    int rate, clipped, limited;
} Monitor;
Monitor bridge_monitor(Bridge *);
void bridge_curve(const float *gains, float *db, int count);

// 每段 PEQ 三个数：频率、Q、增益。校正为左十段、右十段。
void bridge_begin_mix(Bridge *);
void bridge_studio(Bridge *, const float *peq, const float *ears, int dynamicBass, int split, int space);
Bridge *bridge_preview(void);
void bridge_preview_end(Bridge *, float *left, float *right, int count);
