# GM550 Audio Studio

GM550 耳机在 Mac 上的音效软件，并解决 HECATE GS03 声卡（USB `2d99:0028`）播放时的沙沙声。

系统声音 → BlackHole 2ch → 音效 → GS03 声卡（绕开 macOS 驱动）或 Mac mini 耳机孔。

## 安装

需要：macOS 13 及以上、Xcode 命令行工具、`brew install libusb`、[BlackHole 2ch](https://existential.audio/blackhole/)（48000 Hz）。

```bash
./build.sh install      # 测试、打包并装到「应用程序」
./passwordless.sh       # 可选：开启 GS03 时不再输入密码
```

更新代码后重新执行 `./build.sh install`；发送程序有变化时再执行一次 `./passwordless.sh`。应用是本机临时签名，重新安装后系统可能再次询问麦克风权限。该权限只用来读取 BlackHole，不使用实体麦克风。

## 使用

1. 打开「GM550 Audio Studio」。
2. 「耳机插在」选 GS03 声卡或 Mac mini 耳机孔。
3. 点「开启」。听完点「关闭」，系统声音输出恢复原样。

| 耳机插在 | 软件 | 声音路线 | 音效 | 沙沙声 |
|---|---|---|---|---|
| GS03 声卡 | 关闭 | 系统 → GS03 | 无 | 可能有 |
| GS03 声卡 | 开启 | 系统 → 本软件 → GS03 | 可用 | 试听未出现 |
| Mac mini 耳机孔 | 关闭 | 系统 → 耳机孔 | 无 | 无 |
| Mac mini 耳机孔 | 开启 | 系统 → 本软件 → 耳机孔 | 可用 | 未试听 |

音量用软件里的滑块调。使用 GS03 时，开启期间它的麦克风和按键不可用。

延迟（按缓冲大小估算，未用仪器实测）：GS03 约 50–55 ms，耳机孔约 35–40 ms。其中软件缓冲约 21 ms（`MARGIN`，`Sources/Shared/Core.h`），GS03 另有 USB 发送队列约 22 ms（`TRANSFERS`，`Sources/Sender/Sender.c`）。再缩小更容易断音：模拟中 16 ms 的软件缓冲遇到一次 12 ms 的调度延迟就会断。

### 音效

「A 原声」不做任何处理（只有约 2 ms 延迟），「B 增强」包含：

- 预设和 10 段均衡、立体声宽度、左右平衡、压低突发响声。
- 小音量响度补偿：音量低时补低音和少量高音，约为 ISO 226 等响曲线差值的七成。
- 交叉馈送：只减弱低频的侧声道，居中人声不变。
- GM550 听测校正：7 个频段逐一与 1 kHz 比较响度。依赖听感，不等于仪器测量。
- A/B 响度自动匹配；音量接近最大时由前视限幅器补回，不削波。

设置保存在偏好域 `local.gm550.studio`，日志在 `~/Library/Logs/GM550 Audio Studio.log`。

## 沙沙声的原因

走 macOS 驱动播放时，48 kHz 下多在 40–80 秒后出现噪音。用 libusb 接管整个设备、只开播放端点则没有。盲测中故意把送数调慢 270、810 ppm 各 2 分钟仍无噪音，排除了「送数偏慢耗尽声卡缓冲」。尚未区分的是：macOS 驱动的问题，还是声卡固件在播放与麦克风同时打开时出错。

## 代码结构

| 目录 | 内容 |
|---|---|
| `Sources/App/` | SwiftUI 界面（`Views/`）、状态与开启流程（`Manager.swift`）、设备识别、输出切换 |
| `Sources/Audio/` | 读取 BlackHole、音效、限幅、耳机孔输出（C） |
| `Sources/Sender/` | 管理员进程：从共享内存取数，经 libusb 送到 GS03 |
| `Sources/Shared/` | 两个进程共用的环形缓冲与调速 |
| `Tests/` | 时钟偏差长时间模拟、音效指标、输出切换（`./build.sh test`） |

发送进程以管理员权限运行：它以启动用户的权限打开共享文件、不写任何文件、只向 GS03 的播放端点和音量控制发送数据；App 失联 5 秒会自动交还声卡。免密码只涉及 `/Library/PrivilegedHelperTools/local.gm550.studio.sender` 和 `/etc/sudoers.d/gm550-studio`，`./passwordless.sh --uninstall` 可撤销。

## 尚未验证

耳机孔模式的听感、长时间播放、睡眠唤醒、播放中拔插声卡。

旧版本、诊断工具和实验记录保留在原目录 `~/Documents/Codex/2026-12-29/ant-3/GS03Driver`，本项目不依赖它们。
