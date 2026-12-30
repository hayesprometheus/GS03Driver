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
void bridge_calibration(Bridge *, const float *db);    // 10 段 GM550 校正，±6 dB
void bridge_fx(Bridge *, int enabled, int width, int pan, int compress, int cross);
void bridge_loudness(Bridge *, int on, double volume);    // 小音量响度补偿
void bridge_boost(Bridge *, double db);                   // 音量接近最大时的数字补偿，由限幅器保护
void bridge_tone(Bridge *, int hz, double db);            // 听测信号，0 Hz 关闭
double bridge_equal_loudness(int band, double phon);
int bridge_spectrum(Bridge *, float *db);
