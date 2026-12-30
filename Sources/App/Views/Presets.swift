import SwiftUI

struct SavedPreset: Codable, Identifiable {
    let id: UUID
    var name: String
    var mix: Mix
}

struct ProfileMenu: View {
    @ObservedObject var model: Manager

    var body: some View {
        StudioMenu(title: model.currentPreset, icon: "music.note.list", width: 140) {
            Button("A 原声") { model.mix.wet = false }
            Button("B 增强") { model.mix.wet = true }
            Divider()
            Section("专业场景") {
                ForEach(Profile.scenes, id: \.self) { profile in
                    Button(profile.rawValue) { model.mix.select(profile) }
                }
            }
            Section("经典预设") {
                ForEach(Profile.original, id: \.self) { profile in
                    Button(profile.rawValue) { model.mix.select(profile) }
                }
            }
            if !model.presets.isEmpty {
                Divider()
                ForEach(model.presets) { preset in
                    Button(preset.name) { model.mix = preset.mix }
                }
            }
        }
        .help(model.currentPreset)
        .disabled(model.tuning != nil)
    }
}

struct PresetEditor: View {
    @ObservedObject var model: Manager
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var editing: UUID?
    @State private var removing: SavedPreset?

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var duplicate: Bool {
        let reserved = Profile.allCases.map(\.rawValue) + ["自定义", "A 原声", "B 增强"]
        return reserved.contains(trimmed) || model.presets.contains {
            $0.id != editing && $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("我的预设").font(.title2.bold())
            Text("保存 B 增强的均衡器、立体声、空间音效、参数均衡和个人校正。").foregroundStyle(.secondary)
            HStack {
                TextField("预设名称", text: $name)
                if editing != nil {
                    Button("取消改名") { reset() }
                }
                Button(editing == nil ? "保存当前设置" : "确认改名") {
                    if let id = editing {
                        if let index = model.presets.firstIndex(where: { $0.id == id }) {
                            model.presets[index].name = trimmed
                        }
                    } else {
                        var saved = model.mix
                        saved.wet = true
                        model.presets.append(SavedPreset(id: UUID(), name: trimmed, mix: saved))
                    }
                    reset()
                }.disabled(trimmed.isEmpty || duplicate || trimmed.count > 24)
            }
            if duplicate || trimmed.count > 24 {
                Text(duplicate ? "名称已使用" : "名称最多 24 个字符").foregroundStyle(.orange)
            }
            List(model.presets) { preset in
                HStack {
                    Text(preset.name).lineLimit(1)
                    Spacer()
                    Button("应用") {
                        model.mix = preset.mix
                        dismiss()
                    }
                    Button("重命名") {
                        editing = preset.id
                        name = preset.name
                    }
                    Button("删除", role: .destructive) { removing = preset }
                }.buttonStyle(.bordered)
            }.frame(height: 190)
            HStack {
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22).frame(width: 496)
        .alert("删除「\(removing?.name ?? "")」？", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { preset in
            Button("删除", role: .destructive) {
                if editing == preset.id { reset() }
                model.presets.removeAll { $0.id == preset.id }
            }
            Button("取消", role: .cancel) {}
        }
    }

    private func reset() {
        name = ""
        editing = nil
    }
}
