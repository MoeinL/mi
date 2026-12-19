import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss

    @State private var showClearConfirm = false
    @State private var clearedNotice = false
    @State private var showSourceHelp = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(MusicSourceOption.allCases) { option in
                        sourceRow(option)
                    }
                } header: {
                    Text("音乐源")
                } footer: {
                    Text("默认完整曲源优先使用 Audius 完整曲库，不可用时自动回退 iTunes 试听。")
                }

                Section {
                    HStack(spacing: 8) {
                        TextField("https://example.com/api/search?q={query}", text: $library.customAPIURL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                        Button {
                            showSourceHelp = true
                        } label: {
                            Image(systemName: "info.circle")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("自定义接口字段说明")
                        .popover(isPresented: $showSourceHelp, arrowEdge: .top) {
                            sourceHelp
                        }
                    }
                    Text("留空使用默认曲源，支持自定义 JSON 接口。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if library.hasCustomSource {
                        Button("清除自定义音乐源") {
                            library.customAPIURL = ""
                            if library.sourceOption == .custom {
                                library.sourceOption = .automatic
                            }
                        }
                        .font(.footnote)
                    }
                } header: {
                    Text("自定义音乐源")
                } footer: {
                    Text("接口地址只保存在本机，不会上传到其他位置。")
                }

                Section("歌词") {
                    Toggle(isOn: $library.lyricsEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("自动获取同步歌词")
                            Text("使用公开 LRCLIB 歌词库")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("存储") {
                    Button(role: .destructive) {
                        showClearConfirm = true
                    } label: {
                        Label("清除播放缓存与最近播放", systemImage: "trash")
                    }
                    if clearedNotice {
                        Label("已清除", systemImage: "checkmark.circle.fill")
                            .font(.footnote)
                            .foregroundStyle(.green)
                    }
                }

                Section("关于") {
                    HStack {
                        Text("应用")
                        Spacer()
                        Text("YueTune").foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("版本")
                        Spacer()
                        Text("1.1.0 (2)").foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("最低系统")
                        Spacer()
                        Text("iOS 16.0+").foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("© 2026 YueTune")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Text("干净、纯粹的个人音乐播放器。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .confirmationDialog("清除播放缓存与最近播放？", isPresented: $showClearConfirm, titleVisibility: .visible) {
                Button("清除", role: .destructive) {
                    library.clearRecentsAndCache()
                    clearedNotice = true
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("会清空最近播放列表与网络/封面缓存，不影响喜欢的音乐、歌单和本地导入文件。")
            }
        }
    }

    private func sourceRow(_ option: MusicSourceOption) -> some View {
        let selected = library.sourceOption == option
        return Button {
            library.sourceOption = option
        } label: {
            HStack(spacing: 12) {
                Image(systemName: option.symbolName)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(selected ? Color.white : Color.secondary)
                    .frame(width: 28, height: 28)
                    .background(
                        selected ? Color.accentColor : Color(uiColor: .secondarySystemBackground),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                    )
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.title)
                        .foregroundStyle(.primary)
                    Text(option.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.accentColor)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var sourceHelp: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("自定义接口字段")
                .font(.headline)
            Text("地址可包含 {query} 占位符；未包含时会自动追加 term 与 limit 参数。")
            Text("支持 results / data / tracks 数组或顶层数组。")
            Text("常用字段：title、artist、album、artwork_url、stream_url、duration。")
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .padding(16)
        .frame(maxWidth: 300, alignment: .leading)
    }
}
