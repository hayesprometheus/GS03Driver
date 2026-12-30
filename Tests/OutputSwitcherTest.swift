import CoreAudio
import Foundation

// 关闭时切回哪个输出设备：原设备优先，其次耳机所在设备，最后才是扬声器。
@main struct OutputSwitcherTest {
    static func main() {
        let all = [
            AudioDevice(id: 1, uid: "speaker", name: "speaker", transport: kAudioDeviceTransportTypeBuiltIn),
            AudioDevice(id: 2, uid: "gs", name: "gs", transport: kAudioDeviceTransportTypeUSB),
        ]
        func pick(_ usable: [AudioDevice], _ previous: String?, _ last: Bool) -> String? {
            OutputSwitcher.target(usable, previous: previous, headphones: "gs", last: last)?.uid
        }
        guard pick(all, "speaker", true) == "speaker", pick(all, "jack", true) == "gs", pick(all, "jack", false) == nil,
              pick(all, nil, false) == "gs", pick([all[0]], "jack", true) == "speaker" else {
            print("输出切换测试失败")
            exit(1)
        }
        print("输出切换测试通过")
    }
}
