import SwiftUI
import UniformTypeIdentifiers

/// Install button state for a catalog entry.
enum PluginInstallAction: Equatable {
    case install
    case update(String)
    case installed

    var title: String {
        switch self {
        case .install:
            return "安装"
        case .update:
            return "更新"
        case .installed:
            return "已安装"
        }
    }

    var isUpdate: Bool {
        if case .update = self { return true }
        return false
    }

    var isInstalled: Bool {
        if case .installed = self { return true }
        return false
    }
}

private enum PluginDateFormatter {
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()

    static func string(from date: Date) -> String {
        formatter.string(from: date)
    }
}

/// Observable state for the plugin store UI.
final class PluginStoreModel: ObservableObject {
    @Published var repositories: [PluginRepository] = []
    @Published var installedPlugins: [InstalledPlugin] = []
    @Published var busyKeys: Set<String> = []
    @Published var refreshingIDs: Set<UUID> = []
    @Published var pluginStatuses: [String: PluginStatus] = [:]
    @Published var noticeMessage: String?

    private let service = PluginService.shared

    init() {
        reload()
    }

    func reload() {
        repositories = service.loadRepositories()
        installedPlugins = service.loadInstalledPlugins()
    }

    func addRepository(url: String, name: String) async -> String? {
        do {
            var repository = try await service.fetchRepository(from: url)
            let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedName.isEmpty {
                repository.name = trimmedName
            }
            await MainActor.run {
                if let index = self.repositories.firstIndex(where: {
                    $0.url.lowercased() == repository.url.lowercased()
                }) {
                    repository.id = self.repositories[index].id
                    repository.addedAt = self.repositories[index].addedAt
                    self.repositories[index] = repository
                } else {
                    self.repositories.append(repository)
                }
                self.service.saveRepositories(self.repositories)
                self.noticeMessage = "已添加 \(repository.name)（\(repository.plugins.count) 个插件）"
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func refresh(_ repository: PluginRepository) async -> String? {
        await MainActor.run { _ = self.refreshingIDs.insert(repository.id) }
        do {
            let updated = try await service.refreshRepository(repository)
            await MainActor.run {
                if let index = self.repositories.firstIndex(where: { $0.id == repository.id }) {
                    self.repositories[index] = updated
                    self.service.saveRepositories(self.repositories)
                }
                self.refreshingIDs.remove(repository.id)
                self.noticeMessage = "\(updated.name) · 已更新 \(updated.plugins.count) 个插件"
            }
            return nil
        } catch {
            await MainActor.run { self.refreshingIDs.remove(repository.id) }
            return error.localizedDescription
        }
    }

    func deleteRepository(_ repository: PluginRepository) {
        repositories.removeAll { $0.id == repository.id }
        service.saveRepositories(repositories)
    }

    func busyKey(repositoryID: UUID, itemID: String) -> String {
        "\(repositoryID.uuidString)|\(itemID)"
    }

    func installAction(for item: PluginCatalogItem) -> PluginInstallAction {
        guard let installed = installedPlugins.first(where: { $0.id == item.id }) else {
            return .install
        }
        if installed.version != item.version {
            return .update(installed.version)
        }
        return .installed
    }

    func install(_ item: PluginCatalogItem, repository: PluginRepository) async -> String? {
        let key = busyKey(repositoryID: repository.id, itemID: item.id)
        let inserted = await MainActor.run { self.busyKeys.insert(key).inserted }
        guard inserted else { return nil }
        do {
            let installed = try await service.installPlugin(item, repositoryURL: repository.url)
            await MainActor.run {
                self.busyKeys.remove(key)
                self.reload()
                self.pluginStatuses[installed.id] = .notChecked
                self.noticeMessage = "已安装 \(installed.name.resolved) v\(installed.version)"
            }
            return nil
        } catch {
            await MainActor.run { self.busyKeys.remove(key) }
            return error.localizedDescription
        }
    }

    func importFile(_ url: URL) async -> String? {
        do {
            let plugin = try await service.importPlugin(from: url)
            await MainActor.run {
                self.reload()
                self.pluginStatuses[plugin.id] = .notChecked
                self.noticeMessage = "已导入 \(plugin.name.resolved) v\(plugin.version)"
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func setEnabled(_ plugin: InstalledPlugin, enabled: Bool) {
        _ = service.setEnabled(plugin, enabled: enabled)
        reload()
        if !enabled {
            pluginStatuses[plugin.id] = .notChecked
        }
    }

    func uninstall(_ plugin: InstalledPlugin) {
        service.uninstallPlugin(plugin)
        pluginStatuses.removeValue(forKey: plugin.id)
        reload()
    }

    func verify(_ plugin: InstalledPlugin) async {
        await MainActor.run { self.pluginStatuses[plugin.id] = .verifying }
        let result = await service.verifyPlugin(plugin)
        await MainActor.run {
            if result.succeeded {
                self.pluginStatuses[plugin.id] = .ready(
                    exportKeys: result.exportKeys,
                    sources: result.sources
                )
            } else {
                self.pluginStatuses[plugin.id] = .failed(result.errorMessage ?? "验证失败")
            }
        }
    }

    func status(for plugin: InstalledPlugin) -> PluginStatus {
        pluginStatuses[plugin.id] ?? .notChecked
    }

    func logs(for plugin: InstalledPlugin) -> [String] {
        service.pluginLogs(for: plugin.id)
    }
}

/// Settings section content for `index.json` plugin store subscriptions and
/// `.codaplugin` packages. Designed to live inside `SettingsView`'s `Form`.
struct PluginStoreView: View {
    @StateObject private var model = PluginStoreModel()

    @State private var showAddSheet = false
    @State private var showFileImporter = false
    @State private var browseRepository: PluginRepository?
    @State private var detailPlugin: InstalledPlugin?

    @State private var isImporting = false
    @State private var errorMessage = ""
    @State private var showError = false

    var body: some View {
        Group {
            subheader("已订阅插件源")
            if model.repositories.isEmpty {
                Text("还没有订阅插件源，点下方「添加插件源」。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(model.repositories) { repository in
                    repositoryRow(repository)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                model.deleteRepository(repository)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                            Button {
                                refresh(repository)
                            } label: {
                                Label("刷新", systemImage: "arrow.clockwise")
                            }
                            .tint(.blue)
                        }
                }
            }
            Button {
                showAddSheet = true
            } label: {
                Label("添加插件源", systemImage: "plus.circle.fill")
            }

            subheader("已安装插件")
            if model.installedPlugins.isEmpty {
                Text("还没有安装插件，订阅插件源后点开即可安装，或从下方选择本地插件包。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(model.installedPlugins) { plugin in
                    installedRow(plugin)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                model.uninstall(plugin)
                            } label: {
                                Label("卸载", systemImage: "trash")
                            }
                            Button {
                                detailPlugin = plugin
                            } label: {
                                Label("详情", systemImage: "info.circle")
                            }
                            .tint(.blue)
                        }
                }
            }
            Button {
                showFileImporter = true
            } label: {
                HStack(spacing: 8) {
                    if isImporting {
                        ProgressView()
                            .controlSize(.small)
                        Text("导入中…")
                    } else {
                        Label("从文件导入 .codaplugin / .zip", systemImage: "doc.badge.plus")
                    }
                }
            }
            .disabled(isImporting)

            if let notice = model.noticeMessage {
                Label(notice, systemImage: "checkmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(.green)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .sheet(isPresented: $showAddSheet) {
            AddPluginRepositorySheet(model: model)
        }
        .sheet(item: $browseRepository) { repository in
            PluginRepositoryDetailView(repositoryID: repository.id, model: model)
        }
        .sheet(item: $detailPlugin) { plugin in
            PluginDetailView(pluginID: plugin.id, model: model)
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: pluginFileTypes,
            allowsMultipleSelection: false
        ) { result in
            handleFileImport(result)
        }
        .alert("操作失败", isPresented: $showError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private var pluginFileTypes: [UTType] {
        var types: [UTType] = []
        if let codaType = UTType(filenameExtension: "codaplugin") {
            types.append(codaType)
        }
        types.append(.zip)
        types.append(.data)
        return types
    }

    // MARK: - Rows

    private func subheader(_ title: String) -> some View {
        Text(title)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
    }

    private func repositoryRow(_ repository: PluginRepository) -> some View {
        HStack(spacing: 12) {
            Button {
                browseRepository = repository
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "shippingbox.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .frame(width: 28, height: 28)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(repository.name)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(repositorySubtitle(repository))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if model.refreshingIDs.contains(repository.id) {
                ProgressView()
                    .controlSize(.small)
            } else {
                Button {
                    refresh(repository)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("刷新插件源")
            }
        }
    }

    private func installedRow(_ plugin: InstalledPlugin) -> some View {
        HStack(spacing: 12) {
            Button {
                detailPlugin = plugin
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "puzzlepiece.extension.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(plugin.isEnabled ? Color.white : Color.secondary)
                        .frame(width: 28, height: 28)
                        .background(
                            plugin.isEnabled ? Color.accentColor : Color(uiColor: .secondarySystemBackground),
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                        )
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(plugin.name.resolved)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text("v\(plugin.version)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Text("作者：\(plugin.author.isEmpty ? "未知作者" : plugin.author)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        HStack(spacing: 4) {
                            Text(statusTitle(for: plugin))
                                .font(.caption2)
                                .foregroundStyle(statusColor(model.status(for: plugin)))
                                .lineLimit(1)
                            Text(plugin.isEnabled ? "已启用" : "已停用")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Toggle("", isOn: Binding(
                get: { plugin.isEnabled },
                set: { newValue in
                    model.setEnabled(plugin, enabled: newValue)
                }
            ))
            .labelsHidden()
        }
    }

    private func repositorySubtitle(_ repository: PluginRepository) -> String {
        var parts = ["\(repository.plugins.count) 个插件"]
        if let host = URL(string: repository.url)?.host, !host.isEmpty {
            parts.append(host)
        }
        if let updated = repository.lastUpdated {
            parts.append("更新于 \(PluginDateFormatter.string(from: updated))")
        }
        return parts.joined(separator: " · ")
    }

    private func statusTitle(for plugin: InstalledPlugin) -> String {
        switch model.status(for: plugin) {
        case .notChecked:
            return "未验证"
        case .verifying:
            return "验证中…"
        case .ready(let keys, let sources):
            if !sources.isEmpty {
                return "就绪 · \(sources.joined(separator: " / "))"
            }
            return keys.isEmpty ? "就绪" : "就绪 · 导出 \(keys.count) 项"
        case .failed(let reason):
            return "加载失败 · \(reason)"
        }
    }

    private func statusColor(_ status: PluginStatus) -> Color {
        switch status {
        case .ready:
            return .green
        case .failed:
            return .red
        case .verifying:
            return .orange
        case .notChecked:
            return .secondary
        }
    }

    // MARK: - Actions

    private func refresh(_ repository: PluginRepository) {
        Task {
            let error = await model.refresh(repository)
            if let error {
                await MainActor.run {
                    errorMessage = error
                    showError = true
                }
            }
        }
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            isImporting = true
            Task {
                let error = await model.importFile(url)
                await MainActor.run {
                    isImporting = false
                    if let error {
                        errorMessage = error
                        showError = true
                    }
                }
            }
        case .failure(let error):
            errorMessage = "无法选择文件：\(error.localizedDescription)"
            showError = true
        }
    }
}

// MARK: - Add repository sheet

struct AddPluginRepositorySheet: View {
    @ObservedObject var model: PluginStoreModel
    @Environment(\.dismiss) private var dismiss

    @State private var urlText = ""
    @State private var nameText = ""
    @State private var isAdding = false
    @State private var errorText: String?

    private var trimmedURL: String {
        urlText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://.../index.json", text: $urlText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                } header: {
                    Text("index.json 地址")
                } footer: {
                    Text("支持 jsDelivr 或 GitHub raw 的插件索引地址，形如 https://.../index.json。")
                }

                Section {
                    TextField("可选，留空使用索引里的名称", text: $nameText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("插件源名称")
                }

                Section {
                    Button {
                        addRepository()
                    } label: {
                        HStack(spacing: 8) {
                            if isAdding {
                                ProgressView()
                                    .controlSize(.small)
                                Text("获取插件列表…")
                            } else {
                                Label("添加并获取插件列表", systemImage: "square.and.arrow.down")
                            }
                        }
                    }
                    .disabled(isAdding || trimmedURL.isEmpty)

                    if let errorText {
                        Label(errorText, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .navigationTitle("添加插件源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }

    private func addRepository() {
        let url = trimmedURL
        guard !url.isEmpty else { return }
        isAdding = true
        errorText = nil
        Task {
            let error = await model.addRepository(url: url, name: nameText)
            await MainActor.run {
                isAdding = false
                if let error {
                    errorText = error
                } else {
                    dismiss()
                }
            }
        }
    }
}

// MARK: - Repository browser

struct PluginRepositoryDetailView: View {
    let repositoryID: UUID
    @ObservedObject var model: PluginStoreModel
    @Environment(\.dismiss) private var dismiss

    @State private var errorMessage = ""
    @State private var showError = false

    private var repository: PluginRepository? {
        model.repositories.first(where: { $0.id == repositoryID })
    }

    var body: some View {
        NavigationStack {
            Group {
                if let repository {
                    List {
                        Section {
                            ForEach(repository.plugins) { item in
                                catalogRow(item, repository: repository)
                            }
                        } header: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(repository.name)
                                Text("\(repository.plugins.count) 个插件 · \(repository.url)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            .textCase(nil)
                        }
                    }
                    .listStyle(.insetGrouped)
                    .refreshable {
                        await refresh(repository)
                    }
                } else {
                    Text("插件源已删除")
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle(repository?.name ?? "插件源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        if let repository {
                            Task { await refresh(repository) }
                        }
                    } label: {
                        if let repository, model.refreshingIDs.contains(repository.id) {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .disabled(repository == nil)
                }
            }
            .alert("操作失败", isPresented: $showError) {
                Button("好", role: .cancel) {}
            } message: {
                Text(errorMessage)
            }
        }
    }

    private func catalogRow(_ item: PluginCatalogItem, repository: PluginRepository) -> some View {
        let action = model.installAction(for: item)
        let key = model.busyKey(repositoryID: repository.id, itemID: item.id)
        let isBusy = model.busyKeys.contains(key)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(item.name.resolved)
                            .font(.headline)
                            .lineLimit(1)
                        Text("v\(item.version)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        if let tag = item.tag?.trimmingCharacters(in: .whitespacesAndNewlines), !tag.isEmpty {
                            Text(tag)
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.15), in: Capsule())
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    Text("作者：\(item.author.isEmpty ? "未知作者" : item.author)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                installButton(item: item, repository: repository, action: action, isBusy: isBusy)
            }
            if !item.description.resolved.isEmpty {
                Text(item.description.resolved)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let channel = item.channel?.trimmingCharacters(in: .whitespacesAndNewlines), !channel.isEmpty {
                Text("通道：\(channel)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func installButton(
        item: PluginCatalogItem,
        repository: PluginRepository,
        action: PluginInstallAction,
        isBusy: Bool
    ) -> some View {
        Button {
            Task {
                let error = await model.install(item, repository: repository)
                if let error {
                    await MainActor.run {
                        errorMessage = error
                        showError = true
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                if isBusy {
                    ProgressView()
                        .controlSize(.small)
                    Text(action.isUpdate ? "更新中…" : "安装中…")
                        .font(.caption)
                } else {
                    Text(action.title)
                        .font(.caption.weight(.semibold))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                action.isInstalled ? Color(uiColor: .secondarySystemFill) : Color.accentColor.opacity(0.15),
                in: Capsule()
            )
            .foregroundStyle(action.isInstalled ? Color.secondary : Color.accentColor)
        }
        .buttonStyle(.plain)
        .disabled(isBusy || action.isInstalled)
    }

    private func refresh(_ repository: PluginRepository) async {
        let error = await model.refresh(repository)
        if let error {
            await MainActor.run {
                errorMessage = error
                showError = true
            }
        }
    }
}

// MARK: - Installed plugin detail

struct PluginDetailView: View {
    let pluginID: String
    @ObservedObject var model: PluginStoreModel
    @Environment(\.dismiss) private var dismiss

    @State private var logs: [String] = []
    @State private var showUninstallConfirm = false

    private var plugin: InstalledPlugin? {
        model.installedPlugins.first(where: { $0.id == pluginID })
    }

    var body: some View {
        NavigationStack {
            Form {
                if let plugin {
                    Section("插件信息") {
                        infoRow("名称", plugin.name.resolved)
                        infoRow("标识", plugin.id)
                        infoRow("版本", plugin.version)
                        infoRow("作者", plugin.author.isEmpty ? "未知作者" : plugin.author)
                        if !plugin.description.resolved.isEmpty {
                            infoRow("说明", plugin.description.resolved)
                        }
                        infoRow("主文件", plugin.mainFile)
                        infoRow(
                            "plugin.json 权限",
                            plugin.permissions.isEmpty ? "未声明" : plugin.permissions.joined(separator: ", ")
                        )
                        infoRow("宿主版本", plugin.hostRequirement ?? "未声明")
                        if let sourceURL = plugin.sourceURL, !sourceURL.isEmpty {
                            infoRow("来源", sourceURL)
                        }
                        if let repositoryURL = plugin.repositoryURL, !repositoryURL.isEmpty {
                            infoRow("插件源", repositoryURL)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("SHA256")
                            Text(plugin.sha256?.isEmpty == false ? (plugin.sha256 ?? "") : "未记录")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        infoRow(
                            "文件",
                            plugin.entryPaths.isEmpty ? "—" : plugin.entryPaths.joined(separator: "\n")
                        )
                        infoRow("安装时间", PluginDateFormatter.string(from: plugin.installedAt))
                    }

                    Section("状态与操作") {
                        Toggle(isOn: Binding(
                            get: { plugin.isEnabled },
                            set: { newValue in
                                model.setEnabled(plugin, enabled: newValue)
                            }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("启用插件")
                                Text("停用后会释放运行时并保留文件")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        HStack(alignment: .top) {
                            Text("验证状态")
                            Spacer(minLength: 12)
                            Text(statusText(for: plugin))
                                .foregroundStyle(statusColor(model.status(for: plugin)))
                                .multilineTextAlignment(.trailing)
                        }

                        Button {
                            runVerify(plugin)
                        } label: {
                            HStack(spacing: 8) {
                                if model.status(for: plugin) == .verifying {
                                    ProgressView()
                                        .controlSize(.small)
                                    Text("验证中…")
                                } else {
                                    Label("验证加载", systemImage: "checkmark.seal")
                                }
                            }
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

                    Section {
                        Button(role: .destructive) {
                            showUninstallConfirm = true
                        } label: {
                            Label("卸载插件", systemImage: "trash")
                        }
                    }
                } else {
                    Text("插件已卸载")
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("插件详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        if let plugin {
                            logs = model.logs(for: plugin)
                        }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .onAppear {
                if let plugin {
                    logs = model.logs(for: plugin)
                }
            }
            .confirmationDialog("卸载这个插件？", isPresented: $showUninstallConfirm, titleVisibility: .visible) {
                Button("卸载", role: .destructive) {
                    if let plugin {
                        model.uninstall(plugin)
                    }
                    dismiss()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("会删除该插件的本地文件与安装记录。")
            }
        }
    }

    private func statusText(for plugin: InstalledPlugin) -> String {
        switch model.status(for: plugin) {
        case .notChecked:
            return "未验证"
        case .verifying:
            return "验证中…"
        case .ready(let keys, let sources):
            if !sources.isEmpty {
                return "就绪 · 音源 \(sources.joined(separator: " / "))"
            }
            return keys.isEmpty ? "就绪" : "就绪 · 导出 \(keys.joined(separator: ", "))"
        case .failed(let reason):
            return "加载失败 · \(reason)"
        }
    }

    private func statusColor(_ status: PluginStatus) -> Color {
        switch status {
        case .ready:
            return .green
        case .failed:
            return .red
        case .verifying:
            return .orange
        case .notChecked:
            return .secondary
        }
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(title)
            Spacer(minLength: 8)
            Text(value)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func runVerify(_ plugin: InstalledPlugin) {
        Task {
            await model.verify(plugin)
            await MainActor.run {
                logs = model.logs(for: plugin)
            }
        }
    }
}
