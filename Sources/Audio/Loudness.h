// ISO 226:2003 等响曲线：某频率要与 1 kHz 的 phon 一样响所需的声压级。只取校正用到的频点。
static double equal_loudness(int j, double phon) {
    static const double af[10] = {.480, .409, .349, .301, .267, .250, .243, .242, .254, .301},
                        lu[10] = {-23, -13, -6.2, -2, 0, 0, -1, 1.2, -11.2, -3.1},
                        tf[10] = {59.5, 37.5, 22.1, 11.4, 4.4, 2.4, -1.3, -5.4, 12.6, 12.3};
    double a = 4.47e-3 * (pow(10, .025 * phon) - 1.15) + pow(.4 * pow(10, (tf[j] + lu[j]) / 10 - 9), af[j]);
    return 10 / af[j] * log10(a) - lu[j] + 94;
}
