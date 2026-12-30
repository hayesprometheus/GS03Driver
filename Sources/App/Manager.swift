import AVFoundation
import CoreAudio
import SwiftUI

enum Phase { case idle, starting, playing, stopping }

/// 应用状态与开启/关闭流程。声音处理在 Audio/，向 GS03 发送在 Sender/。
@MainActor final class Manager: ObservableObject {
    static let shared = Manager()

    @Published var destination = Destination.gs03 {
        didSet { if destination != oldValue { volume = remembered(destination); poll() } }
    }
    @Published var autoSwitch = true { didSet { save() } }
    @Published var phase = Phase.idle
    @Published var status = "未开启"
    @Published var problem = ""
    @Published var route: Route?
    @Published var outputName = ""
    @Published var outputIsBlackHole = false
    @Published var headphonesInJack = false
    @Published var elapsed = 0
    @Published var makeup = 0.0
    @Published var passwordless = Helper.Passwordless.missing
    @Published var muted = false { didSet { if let engine { bridge_mute(engine, muted ? 1 : 0) } } }
    /// 滑块表示「A 原声」的音量；B 另加响度补偿。
    @Published var volume = -20.0 { didSet { if volume != oldValue { volumeChanged() } } }
    @Published var mix = Mix(wet: true) {
        didSet {
            if let engine { mix.apply(engine, volume: loudnessVolume); matchLoudness() }
            save()
        }
    }
    /// 听测期间引擎绕过全部音效，播放测试音。
    @Published var tuning: Tuning? {
        didSet {
            guard let engine else { return }
            if let t = tuning { bridge_tone(engine, t.frequency, t.level, Int32(t.current.ear + 1)) } else { bridge_tone(engine, 0, 0, 0) }
            if (tuning == nil) != (oldValue == nil) { matchLoudness() }
        }
    }
    private var draft: Tuning?                  // 中途退出的听测，下次接着做
    /// 最近一次左右耳听测的结果。
    @Published private(set) var earCalibration: [[Double]]?
    let levels = Levels()
    @Published var presets: [SavedPreset] = [] {
        didSet {
            if let data = try? JSONEncoder().encode(presets) { store.set(data, forKey: "studioPresets") }
        }
    }

    var currentPreset: String {
        if !mix.wet { return "A 原声" }
        if let preset = presets.first(where: { $0.mix == mix }) { return preset.name }
        if let profile = Profile(rawValue: mix.title), profile.gains == mix.gains, profile.width == mix.width {
            return profile.rawValue
        }
        return "自定义"
    }

    private let store = UserDefaults.standard
    private let switcher = OutputSwitcher(store: .standard)
    private var preferences = Preferences()

    private var engine: OpaquePointer?
    private var folder: URL?
    private var helper: Process?
    private var helperError = ""
    private var token = 0
    private var makeupTurn = 0
    private var deviceVolume: Double?           // 耳机孔模式下写到设备上的音量（含补偿）
    private var playingOutput: UInt32?
    private var helperEnd = 0.0, began = 0.0, stopAt = 0.0, soundAt = 0.0, busySince = 0.0, restoreUntil = 0.0
    private var prior = Snapshot()
    private var stalled = 0
    private var timers = [Timer]()
    private var activity: NSObjectProtocol?
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    var usesJack: Bool { destination == .jack }
    var volumeRange: ClosedRange<Double> { usesJack ? -64...0 : -37...0 }
    /// 响度补偿以各输出的常用听音音量为准：GS03 约 -32 dB，耳机孔约 -41 dB。
    var loudnessVolume: Double { volume + (usesJack ? 21 : 12) }

    init() {
        if let data = store.data(forKey: "studioPresets"),
           let saved = try? JSONDecoder().decode([SavedPreset].self, from: data) {
            presets = saved.filter { $0.mix.valid }
        }
        guard let data = store.data(forKey: "settings"), let saved = try? JSONDecoder().decode(Preferences.self, from: data),
              saved.mix.valid else { return }
        preferences = saved
        earCalibration = saved.ears ?? saved.mix.ears
        mix = saved.mix
        destination = saved.destination
        autoSwitch = saved.autoSwitch
        volume = remembered(destination)
    }

    private func remembered(_ d: Destination) -> Double {
        max(d == .jack ? -64 : -37, min(0, preferences.volumes[d.rawValue] ?? -20))
    }

    private func save() {
        preferences.mix = mix
        preferences.destination = destination
        preferences.volumes[destination.rawValue] = volume
        preferences.autoSwitch = autoSwitch
        preferences.ears = earCalibration
        if let data = try? JSONEncoder().encode(preferences) { store.set(data, forKey: "settings") }
    }

    // MARK: - 生命周期

    func open() {
        guard timers.isEmpty else { return }
        passwordless = Helper.passwordless
        if switcher.pending { restoreUntil = now + 10 }             // 上次异常退出，没来得及切回
        // 上次在耳机孔播放时异常退出：去掉留在设备音量上的补偿。
        if let v = store.object(forKey: "jackVolume") as? Double, let jack = Destination.jack.device(in: HAL.scan()) {
            if let have = HAL.volumeDB(jack.id), have > v { HAL.setVolumeDB(jack.id, v) }
            store.removeObject(forKey: "jackVolume")
        }
        poll()
        schedule(0.1) { [weak self] in
            if let self, let engine = self.engine { self.levels.update(engine) }
        }
        schedule(0.5) { [weak self] in self?.poll() }
    }

    private func schedule(_ interval: Double, _ body: @escaping @MainActor () -> Void) {
        let timer = Timer(timeInterval: interval, repeats: true) { _ in Task { @MainActor in body() } }
        RunLoop.main.add(timer, forMode: .common)
        timers.append(timer)
    }

    /// 退出时只需置停止标志，发送端会自行静音、恢复音量并交还声卡。
    func terminate() {
        if let engine { Log.write("退出 " + summary(engine)); bridge_delete(engine); self.engine = nil }
        closeOutput()
        // 声卡交还需要片刻：最多等 3 秒，等到原设备或耳机所在设备出现。
        for _ in 0..<15 {
            if restoreOutput(HAL.scan(), last: false) || destination.device(in: HAL.scan()) != nil { break }
            usleep(200_000)
        }
        _ = restoreOutput(HAL.scan(), last: true)
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    // MARK: - 音量与响度

    private func volumeChanged() {
        sendVolume()
        if let engine { mix.apply(engine, volume: loudnessVolume); matchLoudness() }
        else if usesJack, let route, let v = HAL.volumeDB(route.output), abs(v - volume) > 0.05 { HAL.setVolumeDB(route.output, volume) }
        if deviceVolume != nil { store.set(volume, forKey: "jackVolume") }
        save()
    }

    private func sendVolume() {
        guard let engine else { return }
        let level = min(0, volume + makeup)
        // 耳机孔直接用设备自己的音量，与不经软件时是同一个音量；设备不支持时才用数字音量。
        if usesJack, let route, HAL.setVolumeDB(route.output, level) {
            bridge_volume(engine, 0)
            deviceVolume = level
        } else {
            bridge_volume(engine, level)
            deviceVolume = nil
        }
        bridge_boost(engine, max(0, volume + makeup))       // 音量补不回来的部分，改由数字增益加限幅器补回
    }

    private func matchLoudness(now immediate: Bool = false) {
        guard let engine else { return }
        makeupTurn += 1
        let turn = makeupTurn, next = tuning == nil ? bridge_stats(engine).makeup : 8
        // 音效改动约 0.12 秒后才从耳机里出来：调低立即执行，调高稍等，切换时只会短暂偏轻，不会突然变响。
        if immediate || next <= makeup { makeup = next; sendVolume(); return }
        Task {
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard turn == makeupTurn, self.engine != nil else { return }
            makeup = next
            sendVolume()
        }
    }

    /// BlackHole 自身的音量会再压低一次声音。开启时把它设为 100%，压低的量并入 GS03 滑块，响度不变。
    private func openInput(_ input: UInt32) {
        guard let db = HAL.volumeDB(input) else { return }
        HAL.unmute(input)
        guard db < -0.1, HAL.setVolumeDB(input, 0) else { return }
        if !usesJack { volume = max(-37, (volume + db).rounded()) }
        Log.write(String(format: "BlackHole 音量 %.1f dB → 100%%", db))
    }

    private func closeOutput() {
        guard deviceVolume != nil, let id = playingOutput else { return }
        HAL.setVolumeDB(id, volume)                         // 去掉 B 增强的补偿，直接播放时响度一致
        deviceVolume = nil
        store.removeObject(forKey: "jackVolume")
    }

    private func restoreOutput(_ scan: Scan, last: Bool) -> Bool {
        guard autoSwitch else { return true }
        let result = switcher.restore(scan, headphones: destination.device(in: scan)?.uid, last: last)
        if let message = result.message { Log.write(message) }
        return result.done
    }

    // MARK: - 听测校正

    func startTuning() {
        if phase == .playing { tuning = draft ?? Tuning() }
    }

    func restartTuning() {
        draft = nil
        tuning = Tuning()
    }

    func endTuning(apply: Bool) {
        guard let t = tuning else { return }
        suspendTuning()
        guard apply else { return }
        draft = nil
        earCalibration = t.result
        mix.ears = t.result
        mix.calOn = true
        mix.wet = true
        let text = t.result.map { $0.map { String(format: "%+.1f", $0) }.joined(separator: " ") }
        Log.write("听测校正 左 \(text[0])；右 \(text[1])；单次误差约 " + String(format: "%.1f dB", t.spread))
    }

    private func suspendTuning() {
        if let t = tuning { draft = t.index > 0 ? t : nil }
        tuning = nil
    }

    /// 在左右耳校正与旧版校正之间切换，两份数据都保留。
    var usesEarCalibration: Bool {
        get { mix.ears != nil }
        set { mix.ears = newValue ? mix.ears ?? earCalibration : nil }
    }

    /// 删除当前正在使用的那一份校正。
    func removeCalibration() {
        if mix.ears != nil {
            earCalibration = nil
            mix.ears = nil
        } else {
            mix.cal = nil
            if earCalibration != nil { mix.ears = earCalibration }
        }
    }

    // MARK: - 开启与关闭

    func start() {
        guard phase == .idle, route != nil else { return }
        if !usesJack {
            let others = Helper.rivals()
            guard others.isEmpty else { status = "请先退出正在使用 GS03 的程序：" + others; Log.write(status); return }
        }
        phase = .starting
        restoreUntil = 0
        status = "等待麦克风授权（只用来接收系统声音，不会录音）"
        token += 1
        let mine = token
        Task {
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            guard mine == token, phase == .starting else { return }
            guard granted else {
                finish("没有麦克风权限：系统设置 → 隐私与安全性 → 麦克风，允许 GM550 Audio Studio 后重试")
                return
            }
            launch(mine)
        }
    }

    private func launch(_ mine: Int) {
        guard let target = Route.detect(HAL.scan(), destination).0 else { finish("设备已变化，请重试"); return }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gm550-" + UUID().uuidString)
        let ring = dir.appendingPathComponent("ring").path
        guard (try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])) != nil,
              let created = bridge_new(ring) else { finish("无法创建共享缓冲"); return }
        openInput(target.input)
        if usesJack {
            playingOutput = target.output
            if let v = HAL.volumeDB(target.output) { volume = v; store.set(v, forKey: "jackVolume") }
        }
        route = target
        folder = dir
        engine = created
        mix.apply(created, volume: loudnessVolume)
        matchLoudness(now: true)
        bridge_mute(created, muted ? 1 : 0)
        let code = bridge_start(created, target.input)
        guard code == 0 else { finish("接收系统声音失败，代码 \(code)"); return }
        helperError = ""
        helperEnd = 0
        busySince = 0
        if usesJack {
            let result = bridge_start_output(created, target.output)
            guard result == 0 else { finish("耳机孔输出启动失败，代码 \(result)"); return }
        } else {
            guard let bundled = Helper.bundled else { finish("找不到发送程序"); return }
            passwordless = Helper.passwordless
            guard runHelper(bundled, ring, passwordless: passwordless == .ready, mine) else { return }
        }
        // 不让 App Nap 降低采集与心跳的优先级；仍允许系统正常睡眠。
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical], reason: "音频转发")
        Log.write("开启 \(destination.label) 音量 \(Int(volume)) dB " + (mix.wet ? "B 增强 " + mix.title : "A 原声"))
    }

    private func runHelper(_ bundled: String, _ ring: String, passwordless direct: Bool, _ mine: Int) -> Bool {
        let process = Helper.process(bundled: bundled, ring: ring, passwordless: direct)
        let errors = Pipe()
        process.standardError = errors
        helperError = ""
        helperEnd = 0
        busySince = 0
        process.terminationHandler = { [weak self] _ in
            let text = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            Task { @MainActor in
                guard let self, self.token == mine else { return }
                if direct, self.phase == .starting, let engine = self.engine, bridge_stats(engine).sender == 0 {
                    Log.write("免密码启动未成功，改为输入密码。" + text)
                    _ = self.runHelper(bundled, ring, passwordless: false, mine)
                    return
                }
                self.helperError = text
                self.helper = nil
                self.helperEnd = self.now
            }
        }
        do { try process.run() } catch { finish("无法启动发送程序：" + error.localizedDescription); return false }
        helper = process
        status = direct ? "正在启动" : "请在系统弹窗中输入密码"
        return true
    }

    func stop(_ reason: String = "正在关闭") {
        guard phase == .playing || phase == .starting else { return }
        suspendTuning()
        status = reason
        Log.write(reason)
        guard let engine else { finish("已取消"); return }
        bridge_quit(engine)
        phase = .stopping
        stopAt = now
    }

    private func finish(_ message: String) {
        token += 1
        suspendTuning()
        restoreUntil = now + 10
        if let engine {
            Log.write(message + " " + summary(engine))
            bridge_delete(engine)
        } else {
            Log.write(message)
        }
        closeOutput()
        engine = nil
        helper = nil
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        levels.clear()
        phase = .idle
        status = message
    }

    private func summary(_ engine: OpaquePointer) -> String {
        let v = bridge_stats(engine)
        return "（时长 \(elapsed) 秒，断音 \(v.breaks)，USB 异常 \(v.usbIssues)）"
    }

    private func senderMessage(_ engine: OpaquePointer) -> String {
        var buffer = [CChar](repeating: 0, count: 256)
        bridge_message(engine, &buffer, 256)
        return String(cString: buffer)
    }

    // MARK: - 每 0.5 秒一次的状态检查

    private func poll() {
        let scan = HAL.scan()
        let (next, why) = Route.detect(scan, destination)
        if route != next { route = next }
        if problem != why { problem = why }
        let current = scan.defaultOutput
        outputName = current?.name ?? "未识别"
        outputIsBlackHole = current?.isBlackHole == true
        switcher.remember(current)
        if phase == .idle, restoreUntil > 0 {
            let last = now >= restoreUntil
            if restoreOutput(scan, last: last) || last { restoreUntil = 0 }
        }
        headphonesInJack = phase == .idle && !usesJack && current.map(Destination.isHeadphoneJack) == true
        // 未开启时耳机孔的滑块跟随系统音量。
        if engine == nil, usesJack, let next, let v = HAL.volumeDB(next.output), abs(v - volume) > 0.05 { volume = v }
        guard let engine else { return }

        let v = bridge_stats(engine), t = now
        // 发送端已结束（自行停止、失败、取消密码或失联）
        if v.sender >= 3 || (helper == nil && v.sender != 1 && v.alive == 0 && (t - helperEnd > 5 || !helperError.isEmpty))
            || (v.sender == 2 && v.alive == 0) {
            let message = senderMessage(engine)
            if usesJack { finish(v.sender == 3 ? "已关闭" : "耳机孔输出中断，已关闭") }
            else if !message.isEmpty { finish(message) }
            else if v.sender == 3 { finish("已关闭") }
            else if helperError.contains("-128") { finish("已取消输入密码") }
            else if v.sender == 0, phase == .stopping { finish("已取消") }
            else { finish("发送端意外结束，若 GS03 没有声音请重新插拔。" + helperError) }
            return
        }
        // 接管或交还期间不更新心跳，单独限时
        if v.sender == 1 {
            if busySince == 0 { busySince = t }
            if t - busySince > 15 { finish("发送端没有响应，若 GS03 没有声音请重新插拔"); return }
        } else {
            busySince = 0
        }
        if phase == .stopping {
            // 仍停在密码弹窗：结束弹窗进程。发送端已启动时绝不强制结束，让它自己交还声卡。
            if v.sender == 0, t - stopAt > 0.5 { helper?.terminate() }
            if v.sender != 1, t - stopAt > 12 { finish("停止超时，若 GS03 没有声音请重新插拔") }
            return
        }
        if phase == .starting {
            if v.sender == 1 { status = "正在开启" }
            if v.sender == 2 {
                phase = .playing
                began = t
                soundAt = t
                elapsed = 0
                prior = v
                stalled = 0
                Log.write(String(format: "已开启，软件缓冲约 %.0f ms", v.bufferMs))
                if autoSwitch, let next {
                    restoreUntil = 0
                    if let message = switcher.take(scan, input: next.input) { Log.write(message) }
                }
            }
        }
        guard v.captureError == 0 else { stop("接收系统声音出错，代码 \(v.captureError)，正在关闭"); return }
        guard let next else { stop(why + "，正在关闭"); return }
        guard bridge_bound(engine, next.input) != 0 else { stop("内部声音通道变化，正在关闭"); return }
        guard !usesJack || bridge_output_bound(engine, next.output) != 0 else { stop("耳机孔设备变化，正在关闭"); return }
        stalled = v.captured == prior.captured ? stalled + 1 : 0
        if stalled >= 8 { stop("4 秒没有收到系统声音，正在关闭"); return }
        if v.signalFrames > prior.signalFrames { soundAt = t }
        prior = v
        guard phase == .playing else { return }
        if v.sender == 1 { status = "正在关闭"; return }
        elapsed = Int(t - began)
        if t - soundAt < 3 { status = "已开启" }
        else { status = outputIsBlackHole ? "已开启，等待播放音乐" : "已开启，但没有收到系统声音" }
    }
}
