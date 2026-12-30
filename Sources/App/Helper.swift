import Foundation

/// 管理员发送进程 gm550-sender 的启动方式。
enum Helper {
    /// passwordless.sh 安装的 root 所有副本。
    static let installed = "/Library/PrivilegedHelperTools/local.gm550.studio.sender"
    static var bundled: String? {
        Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("gm550-sender").path
    }

    enum Passwordless: String { case missing = "未安装", ready = "已启用", outdated = "需要更新，暂时改为输入密码" }

    /// 只有安装的副本与应用内的发送程序内容完全一致才使用。
    static var passwordless: Passwordless {
        guard let bundled, FileManager.default.fileExists(atPath: installed) else { return .missing }
        return FileManager.default.contentsEqual(atPath: bundled, andPath: installed) ? .ready : .outdated
    }

    static func process(bundled: String, ring: String, passwordless: Bool) -> Process {
        let p = Process()
        if passwordless {
            p.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
            p.arguments = ["-n", installed, "--shm", ring]
        } else {
            // 参数经 argv 传入并由 quoted form 转义，不拼接进脚本。
            // 发送端转入后台，osascript 随即退出；之后只靠共享内存里的状态和心跳判断。
            let script = "do shell script quoted form of item 1 of argv & \" --shm \" & quoted form of item 2 of argv"
                + " & \" --uid \" & quoted form of item 3 of argv & \" >/dev/null 2>&1 &\""
                + " with prompt \"GM550 Audio Studio 需要管理员权限才能使用 GS03 声卡。\" with administrator privileges"
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", "on run argv", "-e", script, "-e", "end run", bundled, ring, String(getuid())]
        }
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        return p
    }

    /// 仍在运行的旧版程序会占住 GS03。
    static func rivals() -> String {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-l", "GM550Studio1|gm550-sender|local.gm550"]
        p.standardOutput = out
        guard (try? p.run()) != nil else { return "" }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let names = String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { $0.split(separator: " ").last.map(String.init) }
        return Set(names).sorted().joined(separator: "、")
    }
}
