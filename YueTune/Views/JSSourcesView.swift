import SwiftUI
import UniformTypeIdentifiers

/// Settings section content for importing and managing LX-style `.js` audio
/// source scripts. Designed to live directly inside `SettingsView`'s `Form`.
///
/// Every sheet and the file importer are presented by `SettingsView` through
/// the shared `SettingsPresentation`; this view only sets presentation state,
/// so taps always present on real iOS hardware.
struct JSSourcesView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var presentation: SettingsPresentation

    var body: some View {
        Group {
            if library.jsSources.isEmpty {
                Text("还没有导入 JS 音源脚本，点下方「导入脚本」。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(library.jsSources) { script in
                    jsSourceRow(script)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                library.deleteJSSource(script)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                            Button {
                                verify(script)
                            } label: {
                                Label("验证初始化", systemImage: "checkmark.seal")
                            }
                            .tint(.blue)
                        }
                }
            }

            Menu {
                Button {
                    presentation.presentJSFileImporter()
                } label: {
                    Label("从文件导入", systemImage: "doc.badge.plus")
                }
                Button {
                    presentation.jsDownloadError = nil
                    presentation.jsURLText = ""
                    presentation.sheet = .jsURLImport
                } label: {
                    Label("从 URL 下载导入", systemImage: "link")
                }
                Button {
                    presentation.jsPasteCode = ""
                    presentation.sheet = .jsPasteEditor
                } label: {
                    Label("粘贴脚本代码", systemImage: "square.and.pencil")
                }
            } label: {
                Label("导入脚本", systemImage: "plus.circle.fill")
            }
        }
    }

    static var scriptFileTypes: [UTType] {
        var types: [UTType] = []
        if let jsType = UTType(filenameExtension: "js") {
            types.append(jsType)
        }
        types.append(.plainText)
        types.append(.sourceCode)
        return types
    }

    // MARK: - Rows

    private func jsSourceRow(_ script: JSSourceScript) -> some View {
        let isActive = library.activeJSSourceID == script.id && script.isEnabled
        let status = library.jsSourceStatus(for: script.id)
        return HStack(spacing: 12) {
            Button {
                library.toggleJSSourceActive(script)
            } label: {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isActive ? Color.white : Color.secondary)
                    .frame(width: 28, height: 28)
                    .background(
                        isActive ? Color.accentColor : Color(uiColor: .secondarySystemBackground),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                    )
            }
            .buttonStyle(.plain)

            Button {
                presentation.sheet = .jsSourceDetail(script)
            } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(script.name)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text("v\(script.version)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Text("作者：\(script.author)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        HStack(spacing: 4) {
                            ForEach(script.platformTags, id: \.self) { tag in
                                Text(tag.uppercased())
                                    .font(.system(size: 10, weight: .semibold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color(uiColor: .secondarySystemFill), in: Capsule())
                                    .foregroundStyle(.secondary)
                            }
                            Text(status.title)
                                .font(.caption2)
                                .foregroundStyle(statusColor(status))
                            if let reason = status.failureReason {
                                Text(reason)
                                    .font(.caption2)
                                    .foregroundStyle(.red)
                                    .lineLimit(1)
                            }
                        }
                    }
                    Spacer(minLength: 8)
                    if isActive {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Color.accentColor)
                    }
                }
            }
            .buttonStyle(.plain)

            Menu {
                Button {
                    verify(script)
                } label: {
                    Label("验证初始化", systemImage: "checkmark.seal")
                }
                Button {
                    library.toggleJSSourceActive(script)
                } label: {
                    Label(isActive ? "停用" : "启用", systemImage: isActive ? "pause.circle" : "play.circle")
                }
                Button(role: .destructive) {
                    library.deleteJSSource(script)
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

    private func statusColor(_ status: JSSourceStatus) -> Color {
        switch status {
        case .ready:
            return .green
        case .failed:
            return .red
        case .initializing:
            return .orange
        case .notChecked:
            return .secondary
        }
    }

    private func verify(_ script: JSSourceScript) {
        Task {
            await library.verifyJSSource(script.id)
        }
    }

    // MARK: - Import methods

    /// Handles the shared `.fileImporter` result from `SettingsView`.
    static func handleFileImport(
        _ result: Result<[URL], Error>,
        library: LibraryStore,
        presentation: SettingsPresentation
    ) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            importScriptFile(url, library: library, presentation: presentation)
        case .failure(let error):
            presentation.jsImportErrorMessage = "无法选择文件：\(error.localizedDescription)"
            presentation.showJSImportError = true
        }
    }

    static func importScriptFile(
        _ url: URL,
        library: LibraryStore,
        presentation: SettingsPresentation
    ) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        do {
            let code = try String(contentsOf: url, encoding: .utf8)
            importCode(code, sourceURL: nil, library: library, presentation: presentation)
        } catch {
            presentation.jsImportErrorMessage = "无法读取文件：\(error.localizedDescription)"
            presentation.showJSImportError = true
        }
    }

    static func importCode(
        _ code: String,
        sourceURL: String?,
        library: LibraryStore,
        presentation: SettingsPresentation
    ) {
        guard library.importJSSource(code: code, sourceURL: sourceURL) != nil else {
            presentation.jsImportErrorMessage = "脚本内容为空"
            presentation.showJSImportError = true
            return
        }
    }
}

// MARK: - URL import sheet

/// "从 URL 下载导入" sheet presented by `SettingsView`.
struct JSSourceURLImportSheet: View {
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject var presentation: SettingsPresentation
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://example.com/source.js", text: $presentation.jsURLText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                } header: {
                    Text("脚本链接")
                } footer: {
                    Text("填入 .js 脚本的原始下载地址，例如 raw.githubusercontent.com 链接。")
                }

                Section {
                    Button {
                        downloadAndImport()
                    } label: {
                        HStack(spacing: 8) {
                            if presentation.jsIsDownloading {
                                ProgressView()
                                    .controlSize(.small)
                                Text("下载中…")
                            } else {
                                Label("下载并导入", systemImage: "arrow.down.circle")
                            }
                        }
                    }
                    .disabled(presentation.jsIsDownloading || presentation.jsURLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if let message = presentation.jsDownloadError {
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .navigationTitle("从 URL 导入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }

    private func downloadAndImport() {
        let link = presentation.jsURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !link.isEmpty else { return }
        presentation.jsIsDownloading = true
        presentation.jsDownloadError = nil
        Task {
            do {
                let code = try await JSSourceEngine.downloadScript(from: link)
                await MainActor.run {
                    presentation.jsIsDownloading = false
                    presentation.jsURLText = ""
                    JSSourcesView.importCode(code, sourceURL: link, library: library, presentation: presentation)
                    dismiss()
                }
            } catch {
                await MainActor.run {
                    presentation.jsIsDownloading = false
                    presentation.jsDownloadError = error.localizedDescription
                }
            }
        }
    }
}

// MARK: - Paste sheet

/// "粘贴脚本代码" sheet presented by `SettingsView`.
struct JSSourcePasteSheet: View {
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject var presentation: SettingsPresentation
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .topLeading) {
                    if presentation.jsPasteCode.isEmpty {
                        Text("在这里粘贴完整的 .js 音源脚本代码")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 20)
                    }
                    TextEditor(text: $presentation.jsPasteCode)
                        .font(.system(size: 12, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(.horizontal, 10)
                        .padding(.vertical, 10)
                }
            }
            .navigationTitle("粘贴脚本代码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("导入") { pasteAndImport() }
                        .disabled(presentation.jsPasteCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func pasteAndImport() {
        let code = presentation.jsPasteCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { return }
        presentation.jsPasteCode = ""
        JSSourcesView.importCode(code, sourceURL: nil, library: library, presentation: presentation)
        dismiss()
    }
}

/// Detail sheet for one imported JS script: parsed metadata, live init status,
/// runtime logs and enable / verify / delete actions.
struct JSSourceDetailView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss

    let scriptID: UUID

    @State private var logs: [String] = []
    @State private var isVerifying = false
    @State private var showDeleteConfirm = false

    private var script: JSSourceScript? {
        library.jsSources.first(where: { $0.id == scriptID })
    }

    var body: some View {
        NavigationStack {
            Form {
                if let script {
                    Section("脚本信息") {
                        infoRow("名称", script.name)
                        infoRow("版本", script.version)
                        infoRow("作者", script.author)
                        if let sourceURL = script.sourceURL, !sourceURL.isEmpty {
                            infoRow("来源", sourceURL)
                        }
                        let meta = script.metadata
                        if !meta.description.isEmpty {
                            infoRow("说明", meta.description)
                        }
                        if !meta.homepage.isEmpty {
                            infoRow("主页", meta.homepage)
                        }
                        infoRow("平台", script.platformTags.isEmpty ? "未声明" : script.platformTags.joined(separator: " / "))
                        infoRow("状态", statusText)
                    }

                    Section("操作") {
                        Button {
                            runVerify()
                        } label: {
                            HStack(spacing: 8) {
                                if isVerifying || library.jsSourceStatus(for: scriptID) == .initializing {
                                    ProgressView()
                                        .controlSize(.small)
                                    Text("验证中…")
                                } else {
                                    Label("验证初始化", systemImage: "checkmark.seal")
                                }
                            }
                        }

                        Toggle(isOn: Binding(
                            get: { script.isEnabled && library.activeJSSourceID == scriptID },
                            set: { newValue in
                                if newValue {
                                    library.activateJSSource(script)
                                } else {
                                    library.deactivateJSSource()
                                }
                            }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("启用为当前 JS 音源")
                                Text("播放时优先用此脚本解析播放地址")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Button(role: .destructive) {
                            showDeleteConfirm = true
                        } label: {
                            Label("删除脚本", systemImage: "trash")
                        }
                    }

                    Section("运行日志") {
                        if logs.isEmpty {
                            Text("暂无日志")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        } else {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 4) {
                                    ForEach(Array(logs.indices), id: \.self) { index in
                                        Text(logs[index])
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                            }
                            .frame(maxHeight: 220)
                        }
                    }
                } else {
                    Text("脚本已删除")
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("JS 音源详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        logs = library.jsSourceLogs(for: scriptID)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .onAppear {
                logs = library.jsSourceLogs(for: scriptID)
            }
            .confirmationDialog("删除这个 JS 音源脚本？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    if let script {
                        library.deleteJSSource(script)
                    }
                    dismiss()
                }
                Button("取消", role: .cancel) {}
            }
        }
    }

    private var statusText: String {
        let status = library.jsSourceStatus(for: scriptID)
        switch status {
        case .notChecked:
            return "未验证"
        case .initializing:
            return "验证中…"
        case .ready(let sources):
            return sources.isEmpty ? "就绪" : "就绪 · \(sources.joined(separator: " / "))"
        case .failed(let reason):
            return "加载失败 · \(reason)"
        }
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(title)
            Spacer(minLength: 12)
            Text(value)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }

    private func runVerify() {
        isVerifying = true
        Task {
            await library.verifyJSSource(scriptID)
            await MainActor.run {
                isVerifying = false
                logs = library.jsSourceLogs(for: scriptID)
            }
        }
    }
}
