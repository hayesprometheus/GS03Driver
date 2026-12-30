// 听测信号：1 kHz 参考音与待测音交替，各 0.55 秒，带轻微颤音以避开耳道的尖锐共振。
#define TONE_REF .0141    // 峰值 -37 dBFS，App 另把音量提高 8 dB；按平时听歌的音量播放时约 60 phon
typedef struct {
    _Atomic int hz, db, ear;                   // db 为千分之一 dB；hz 为 0 表示关闭；ear：0 双耳，1 左耳，2 右耳
    double mix, phase, clock, now, side[2];    // 渲染线程独占
} Tone;
static double tone_sample(Tone *g, int hz, double db) {
    double t = g->clock;
    g->clock += 1. / RATE;
    if (g->clock >= 1.6) g->clock -= 1.6;
    int test = t >= .7;
    double u = test ? t - .7 : t, env = u < .55 ? fmin(1, fmin(u, .55 - u) / .04) : 0;
    g->now += .002 * (db - g->now);    // 拖动滑块时平滑
    double f = (test ? hz : 1000) * (1 + .1 * sin(6.283185307179586 * 5 * u));
    g->phase = fmod(g->phase + 6.283185307179586 * f / RATE, 6.283185307179586);
    double amp = TONE_REF * (test ? pow(10, g->now / 20) : 1);
    return fmin(.95, amp) * env * sin(g->phase);
}
