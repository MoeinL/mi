import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss

    @State private var showClearConfirm = false
    @State private var clearedNotice = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://example.com/api/search?q={query}", text: $library.customAPIURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    if library.hasCustomSource {
                        Button("恢复默认音乐源（iTunes）") {
                            library.customAPIURL = ""
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("可选：填入任意返回 JSON 的音乐 API 地址，留空则使用内置公开搜索源（iTunes Search）。")
                        Text("地址可包含 {query} 占位符；未包含时会自动追加 term 与 limit 参数。支持 { results: [{ title, artist, album, artwork_url, stream_url, duration }] } 或同名字段的数组结构。")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
                        Text("1.0.0 (1)").foregroundStyle(.secondary)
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
}
