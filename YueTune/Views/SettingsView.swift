import SwiftUI
import UniformTypeIdentifiers

/// Every sheet that `SettingsView` can present. A single `.sheet(item:)` on
/// the outer `Form` container switches on this route, so no presentation
/// modifier ever lives inside a `Form` `Section` row (iOS silently drops
/// sheets and file importers attached inside `Section` content).
enum SettingsSheetRoute: Identifiable {
    case sourceEditor(CustomMusicSource?)
    case addPluginRepository
    case pluginRepository(PluginRepository)
    case pluginDetail(InstalledPlugin)
    case jsURLImport
    case jsPasteEditor
    case jsSourceDetail(JSSourceScript)

    var id: String {
        switch self {
        case .sourceEditor(let source):
            return "source-editor-\(source?.id.uuidString ?? "new")"
        case .addPluginRepository:
            return "add-plugin-repository"
        case .pluginRepository(let repository):
            return "plugin-repository-\(repository.id.uuidString)"
        case .pluginDetail(let plugin):
            return "plugin-detail-\(plugin.id)"
        case .jsURLImport:
            return "js-url-import"
        case .jsPasteEditor:
            return "js-paste-editor"
        case .jsSourceDetail(let script):
            return "js-source-detail-\(script.id.uuidString)"
        }
    }
}

/// Which file import flow the shared `.fileImporter` is currently running.
enum SettingsFileImportKind {
    case pluginPackage
    case jsScript
}

/// Alert payload surfaced at the outer `SettingsView` container.
struct SettingsAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

/// Shared presentation state owned by `SettingsView`. Section views embedded
/// in the settings `Form` (`PluginStoreView`, `JSSourcesView`) only mutate
/// this object; the single `.sheet(item:)` and `.fileImporter(...)` live at
/// the outer container in `SettingsView` so every button presents reliably.
final class SettingsPresentation: ObservableObject {
    @Published var sheet: SettingsSheetRoute?
    @Published var alert: SettingsAlert?

    @Published var fileImportKind: SettingsFileImportKind = .pluginPackage
    @Published var showFileImporter = false

    // Plugin store package import feedback.
    @Published var isImportingPlugin = false

    // JS source import feedback.
    @Published var jsImportErrorMessage = ""
    @Published var showJSImportError = false
    @Published var jsURLText = ""
    @Published var jsIsDownloading = false
    @Published var jsDownloadError: String?
    @Published var jsPasteCode = ""

    func presentPluginFileImporter() {
        fileImportKind = .pluginPackage
        showFileImporter = true
    }

    func presentJSFileImporter() {
        fileImportKind = .jsScript
        showFileImporter = true
    }
}

struct SettingsView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss

    @StateObject private var presentation = SettingsPresentation()
    @StateObject private var pluginModel = PluginStoreModel()

    @State private var showClearConfirm = false
    @State private var clearedNotice = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(MusicSourceOption.builtInOptions) { option in
                        sourceRow(option)
                    }
                } header: {
                    Text("音乐源")
                } footer: {
                    Text("默认完整曲源优先使用 Audius 完整曲库，不可用时自动回退 iTunes 试听。")
                }

                Section {
                    if library.customSources.isEmpty {
                        Text("还没有自定义音乐源，点下方添加。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(library.customSources) { source in
                            customSourceRow(source)
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(role: .destructive) {
                                        library.deleteCustomSource(source)
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                    Button {
                                        edit(source)
                                    } label: {
                                        Label("编辑", systemImage: "pencil")
                                    }
                                    .tint(.blue)
                                }
                        }
                    }
                    Button {
                        addSource()
                    } label: {
                        Label("添加音乐源", systemImage: "plus.circle.fill")
                    }
                } header: {
                    Text("自定义音乐源")
                } footer: {
                    Text("点选即切换为当前音乐源；接口地址只保存在本机，不会上传到其他位置。")
                }

                Section {
                    JSSourcesView()
                } header: {
                    Text("JS 音源脚本")
                } footer: {
                    Text("兼容标准 LX 风格的 .js 音源脚本。启用后播放歌曲时会优先尝试用当前 JS 音源解析播放地址，失败时自动回退原有直链。")
                }

                Section {
                    PluginStoreView()
                } header: {
                    Text("插件源与插件")
                } footer: {
                    Text("订阅 index.json 插件源，安装、校验 SHA256 并启用 .codaplugin 插件包；安装后可直接在搜索页选择插件搜索、在插件详情里扫码 / 短信 / 网页登录账号，并在发现页查看推荐与榜单。插件文件、账号凭据与运行日志只保存在本机。")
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
                        Text("1.4.0 (8)").foregroundStyle(.secondary)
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
            .environmentObject(presentation)
            .environmentObject(pluginModel)
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(item: $presentation.sheet) { route in
                sheetContent(for: route)
            }
            .fileImporter(
                isPresented: $presentation.showFileImporter,
                allowedContentTypes: activeImportTypes,
                allowsMultipleSelection: false
            ) { result in
                handleFileImport(result)
            }
            .alert(
                presentation.alert?.title ?? "",
                isPresented: Binding(
                    get: { presentation.alert != nil },
                    set: { newValue in
                        if !newValue { presentation.alert = nil }
                    }
                )
            ) {
                Button("好", role: .cancel) { presentation.alert = nil }
            } message: {
                Text(presentation.alert?.message ?? "")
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

    private var activeImportTypes: [UTType] {
        switch presentation.fileImportKind {
        case .pluginPackage:
            return PluginStoreView.pluginFileTypes
        case .jsScript:
            return JSSourcesView.scriptFileTypes
        }
    }

    @ViewBuilder
    private func sheetContent(for route: SettingsSheetRoute) -> some View {
        switch route {
        case .sourceEditor(let editingSource):
            CustomSourceEditorView(existing: editingSource)
                .environmentObject(library)
        case .addPluginRepository:
            AddPluginRepositorySheet(model: pluginModel)
        case .pluginRepository(let repository):
            PluginRepositoryDetailView(repositoryID: repository.id, model: pluginModel)
        case .pluginDetail(let plugin):
            PluginDetailView(pluginID: plugin.id, model: pluginModel)
        case .jsURLImport:
            JSSourceURLImportSheet(presentation: presentation)
                .environmentObject(library)
        case .jsPasteEditor:
            JSSourcePasteSheet(presentation: presentation)
                .environmentObject(library)
        case .jsSourceDetail(let script):
            JSSourceDetailView(scriptID: script.id)
                .environmentObject(library)
        }
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        switch presentation.fileImportKind {
        case .pluginPackage:
            PluginStoreView.handleFileImport(result, model: pluginModel, presentation: presentation)
        case .jsScript:
            JSSourcesView.handleFileImport(result, library: library, presentation: presentation)
        }
    }

    private func addSource() {
        presentation.sheet = .sourceEditor(nil)
    }

    private func edit(_ source: CustomMusicSource) {
        presentation.sheet = .sourceEditor(source)
    }

    private func sourceRow(_ option: MusicSourceOption) -> some View {
        let selected = library.sourceOption == option
        return Button {
            library.selectBuiltInSource(option)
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

    private func customSourceRow(_ source: CustomMusicSource) -> some View {
        let selected = library.sourceOption == .custom && library.activeCustomSourceID == source.id
        return HStack(spacing: 12) {
            Button {
                library.selectCustomSource(source)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "curlybraces")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(selected ? Color.white : Color.secondary)
                        .frame(width: 28, height: 28)
                        .background(
                            selected ? Color.accentColor : Color(uiColor: .secondarySystemBackground),
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                        )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(source.displayName)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(source.trimmedURL)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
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

            Menu {
                Button {
                    edit(source)
                } label: {
                    Label("编辑", systemImage: "pencil")
                }
                Button(role: .destructive) {
                    library.deleteCustomSource(source)
                } label: {
                    Label("删除", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

/// Add or edit one custom JSON music source, with a live endpoint test button.
struct CustomSourceEditorView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss

    let existing: CustomMusicSource?

    @State private var name: String
    @State private var urlTemplate: String
    @State private var showFieldHelp = false
    @State private var isTesting = false
    @State private var testState: TestState = .idle

    private enum TestState: Equatable {
        case idle
        case success(Int)
        case failure(String)
    }

    init(existing: CustomMusicSource?) {
        self.existing = existing
        _name = State(initialValue: existing?.name ?? "")
        _urlTemplate = State(initialValue: existing?.urlTemplate ?? "")
    }

    private var trimmedURL: String {
        urlTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSave: Bool {
        !trimmedURL.isEmpty
    }

    private var testMessage: String? {
        switch testState {
        case .idle:
            return nil
        case .success(let count):
            return "连接成功 · 返回 \(count) 首"
        case .failure(let message):
            return message
        }
    }

    private var testSucceeded: Bool {
        if case .success = testState { return true }
        return false
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名称，例如：我的音乐接口", text: $name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("名称")
                }

                Section {
                    HStack(spacing: 8) {
                        TextField("https://example.com/api/search?q={query}", text: $urlTemplate)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                        Button {
                            showFieldHelp = true
                        } label: {
                            Image(systemName: "info.circle")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("自定义接口字段说明")
                        .popover(isPresented: $showFieldHelp, arrowEdge: .top) {
                            fieldHelp
                        }
                    }
                } header: {
                    Text("接口地址")
                } footer: {
                    Text("地址可包含 {query} 占位符；未包含时会自动追加 term 与 limit 参数。")
                }

                Section {
                    Button {
                        runTest()
                    } label: {
                        HStack(spacing: 8) {
                            if isTesting {
                                ProgressView()
                                    .controlSize(.small)
                                Text("测试中…")
                            } else {
                                Label("测试接口", systemImage: "antenna.radiowaves.left.and.right")
                            }
                        }
                    }
                    .disabled(isTesting || trimmedURL.isEmpty)

                    if let message = testMessage {
                        Label(message, systemImage: testSucceeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(testSucceeded ? Color.green : Color.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } header: {
                    Text("接口测试")
                } footer: {
                    Text("会用测试关键词 hello 真实请求一次接口。")
                }
            }
            .navigationTitle(existing == nil ? "添加音乐源" : "编辑音乐源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(!canSave)
                }
            }
        }
    }

    private func save() {
        let url = trimmedURL
        guard !url.isEmpty else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let original = existing {
            var updated = original
            updated.name = trimmedName
            updated.urlTemplate = url
            library.updateCustomSource(updated)
        } else {
            library.addCustomSource(name: trimmedName, urlTemplate: url)
        }
        dismiss()
    }

    private func runTest() {
        let url = trimmedURL
        guard !url.isEmpty else {
            testState = .failure("请先填写接口地址")
            return
        }
        isTesting = true
        testState = .idle
        Task {
            do {
                let count = try await CustomSourceService.shared.testConnection(apiURL: url, term: "hello")
                await MainActor.run {
                    testState = .success(count)
                    isTesting = false
                }
            } catch {
                await MainActor.run {
                    testState = .failure(error.localizedDescription)
                    isTesting = false
                }
            }
        }
    }

    private var fieldHelp: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("自定义接口字段")
                .font(.headline)
            Text("地址可包含 {query} 占位符；未包含时会自动追加 term 与 limit 参数。")
            Text("数组支持顶层数组，或 results / data / songs / list / items / tracks，以及 data.songs、data.list、result.songs。")
            Text("常用字段：title / name / songName、artist / singer / author / artists、album / albumName、artwork_url / artworkUrl / cover / pic / picUrl、stream_url / streamUrl / url / audio / playUrl / preview_url、duration / dt / length。")
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .padding(16)
        .frame(maxWidth: 320, alignment: .leading)
    }
}
