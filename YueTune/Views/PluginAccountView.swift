import SwiftUI
import CoreImage
import UIKit

/// Drives the 「账号登录」 section of an installed plugin's detail sheet:
/// QR code, SMS phone + code, web sign-in and logout, backed by the plugin's
/// `auth@1` capability.
final class PluginAccountModel: ObservableObject {
    let pluginID: String

    @Published var hasAuth = false
    @Published var authMethods: [String] = []
    @Published var state: PluginAccountState?
    @Published var busy = false
    @Published var statusMessage: String?
    @Published var errorMessage: String?

    @Published var qrImage: UIImage?
    @Published var qrPrompt: String?
    @Published var qrStatusText = ""
    private var qrKey: String?
    private var qrTask: Task<Void, Never>?

    @Published var phone = ""
    @Published var countryCode = "86"
    @Published var smsCode = ""
    @Published var resendSeconds = 0
    @Published var smsCodeSent = false
    private var resendTask: Task<Void, Never>?

    init(pluginID: String) {
        self.pluginID = pluginID
    }

    var supportsQr: Bool {
        authMethods.contains("createQr") && authMethods.contains("checkLogin")
    }

    var supportsSms: Bool {
        authMethods.contains("sendSmsCode") && authMethods.contains("smsLogin")
    }

    var supportsWeb: Bool {
        authMethods.contains("webLogin")
    }

    var isLoggedIn: Bool {
        state?.loggedIn == true
    }

    func reload() {
        Task { [weak self] in
            guard let self else { return }
            let methods = await PluginService.shared.authMethods(for: self.pluginID)
            let current = PluginService.shared.accountState(for: self.pluginID)
            await MainActor.run {
                self.authMethods = methods
                self.hasAuth = !methods.isEmpty
                self.state = current
            }
        }
    }

    // MARK: QR sign-in

    func startQrLogin() {
        cancelQrTask()
        errorMessage = nil
        statusMessage = nil
        qrImage = nil
        qrPrompt = nil
        qrStatusText = "正在获取二维码…"
        Task { [weak self] in
            guard let self else { return }
            do {
                let challenge = try await PluginService.shared.createQr(pluginID: self.pluginID)
                let image = PluginAccountModel.qrCodeImage(from: challenge.url)
                await MainActor.run {
                    self.qrKey = challenge.key
                    self.qrImage = image
                    self.qrPrompt = challenge.prompt ?? "请使用对应 App 扫码登录"
                    self.qrStatusText = "等待扫码…"
                }
                self.startQrPolling(key: challenge.key)
            } catch {
                await MainActor.run {
                    self.qrImage = nil
                    self.qrPrompt = nil
                    self.qrStatusText = ""
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func cancelQr() {
        let key = qrKey
        cancelQrTask()
        qrImage = nil
        qrPrompt = nil
        qrStatusText = ""
        qrKey = nil
        if let key {
            Task { await PluginService.shared.cancelQr(pluginID: pluginID, key: key) }
        }
    }

    private func cancelQrTask() {
        qrTask?.cancel()
        qrTask = nil
    }

    private func startQrPolling(key: String) {
        qrTask?.cancel()
        qrTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if Task.isCancelled { return }
                do {
                    let check = try await PluginService.shared.checkLogin(pluginID: self.pluginID, key: key)
                    await MainActor.run {
                        switch check.status {
                        case "waiting":
                            self.qrStatusText = "等待扫码…"
                        case "scanned":
                            self.qrStatusText = "已扫码，请在手机上确认"
                        case "confirmed":
                            self.qrStatusText = "登录成功"
                            self.qrImage = nil
                            self.qrPrompt = nil
                            self.qrKey = nil
                            self.state = PluginService.shared.accountState(for: self.pluginID)
                            self.statusMessage = "已登录：\(check.nickname?.isEmpty == false ? (check.nickname ?? "") : "账号")"
                            self.errorMessage = nil
                        case "expired":
                            self.qrStatusText = "二维码已过期，请刷新"
                        default:
                            self.qrStatusText = check.message ?? "登录未完成"
                        }
                    }
                    if check.status != "waiting" && check.status != "scanned" {
                        return
                    }
                } catch {
                    await MainActor.run {
                        self.qrStatusText = "登录状态检查失败：\(error.localizedDescription)"
                    }
                    return
                }
            }
        }
    }

    // MARK: SMS sign-in

    func sendSmsCode() {
        let phoneText = phone.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !phoneText.isEmpty else {
            errorMessage = "请输入手机号"
            return
        }
        let code = countryCode.trimmingCharacters(in: .whitespacesAndNewlines)
        busy = true
        errorMessage = nil
        statusMessage = "正在发送验证码…"
        Task { [weak self] in
            guard let self else { return }
            do {
                let seconds = try await PluginService.shared.sendSmsCode(
                    pluginID: self.pluginID,
                    phone: phoneText,
                    countryCode: code.isEmpty ? "86" : code
                )
                await MainActor.run {
                    self.busy = false
                    self.smsCodeSent = true
                    self.resendSeconds = max(1, seconds)
                    self.statusMessage = "验证码已发送"
                    self.errorMessage = nil
                    self.startResendCountdown()
                }
            } catch {
                await MainActor.run {
                    self.busy = false
                    self.statusMessage = nil
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func startResendCountdown() {
        resendTask?.cancel()
        resendTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                var finished = false
                await MainActor.run {
                    if self.resendSeconds <= 1 {
                        self.resendSeconds = 0
                        finished = true
                    } else {
                        self.resendSeconds -= 1
                    }
                }
                if finished { return }
            }
        }
    }

    func submitSmsLogin() {
        let phoneText = phone.trimmingCharacters(in: .whitespacesAndNewlines)
        let codeText = smsCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !phoneText.isEmpty, !codeText.isEmpty else {
            errorMessage = "请输入手机号和验证码"
            return
        }
        let code = countryCode.trimmingCharacters(in: .whitespacesAndNewlines)
        busy = true
        errorMessage = nil
        statusMessage = "正在登录…"
        Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await PluginService.shared.smsLogin(
                    pluginID: self.pluginID,
                    phone: phoneText,
                    countryCode: code.isEmpty ? "86" : code,
                    code: codeText
                )
                await MainActor.run {
                    self.busy = false
                    self.smsCode = ""
                    self.smsCodeSent = false
                    self.resendSeconds = 0
                    self.state = PluginService.shared.accountState(for: self.pluginID)
                    self.statusMessage = "已登录：\(result.nickname?.isEmpty == false ? (result.nickname ?? "") : "账号")"
                    self.errorMessage = nil
                }
            } catch {
                await MainActor.run {
                    self.busy = false
                    self.statusMessage = nil
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    // MARK: Web sign-in

    func startWebLogin() {
        busy = true
        errorMessage = nil
        statusMessage = nil
        Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await PluginService.shared.webLogin(pluginID: self.pluginID)
                await MainActor.run {
                    self.busy = false
                    self.state = PluginService.shared.accountState(for: self.pluginID)
                    self.statusMessage = "已登录：\(result.nickname?.isEmpty == false ? (result.nickname ?? "") : "账号")"
                    self.errorMessage = nil
                }
            } catch let hostError as PluginHostError where hostError.isCancelled {
                await MainActor.run {
                    self.busy = false
                    self.statusMessage = nil
                }
            } catch {
                await MainActor.run {
                    self.busy = false
                    self.statusMessage = nil
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    // MARK: Logout

    func logout() {
        busy = true
        errorMessage = nil
        Task { [weak self] in
            guard let self else { return }
            await PluginService.shared.logout(pluginID: self.pluginID)
            await MainActor.run {
                self.busy = false
                self.state = PluginService.shared.accountState(for: self.pluginID)
                self.statusMessage = "已退出登录"
                self.errorMessage = nil
                self.qrImage = nil
                self.qrPrompt = nil
                self.qrStatusText = ""
                self.smsCodeSent = false
                self.resendSeconds = 0
            }
        }
    }

    // MARK: QR image

    static func qrCodeImage(from text: String) -> UIImage? {
        let data = Data(text.utf8)
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

/// Section content embedded in `PluginDetailView`'s Form. Hidden for plugins
/// that do not export an `auth@1` capability.
struct PluginAccountSection: View {
    let pluginID: String
    @StateObject private var model: PluginAccountModel

    init(pluginID: String) {
        self.pluginID = pluginID
        _model = StateObject(wrappedValue: PluginAccountModel(pluginID: pluginID))
    }

    var body: some View {
        if model.hasAuth {
            Section("账号登录") {
                headerRow
                if let message = model.statusMessage, !message.isEmpty {
                    Label(message, systemImage: "checkmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(.green)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let error = model.errorMessage, !error.isEmpty {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if model.isLoggedIn {
                    Button(role: .destructive) {
                        model.logout()
                    } label: {
                        HStack(spacing: 8) {
                            if model.busy {
                                ProgressView().controlSize(.small)
                            }
                            Label("退出登录", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    }
                    .disabled(model.busy)
                } else {
                    if model.supportsQr {
                        qrLoginView
                    }
                    if model.supportsSms {
                        smsLoginView
                    }
                    if model.supportsWeb {
                        Button {
                            model.startWebLogin()
                        } label: {
                            HStack(spacing: 8) {
                                if model.busy {
                                    ProgressView().controlSize(.small)
                                }
                                Label("打开网页登录", systemImage: "safari")
                            }
                        }
                        .disabled(model.busy)
                    }
                }
            }
        }
    }

    private var headerRow: some View {
        HStack(spacing: 12) {
            Image(systemName: model.isLoggedIn ? "person.crop.circle.fill" : "person.crop.circle.badge.questionmark")
                .font(.title3)
                .foregroundStyle(model.isLoggedIn ? Color.green : Color.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.isLoggedIn ? "已登录" : "未登录")
                    .foregroundStyle(.primary)
                if let nickname = model.state?.nickname, !nickname.isEmpty {
                    Text(nickname)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let membership = model.state?.membership, !membership.isEmpty {
                    Text(membership)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
        }
        .onAppear { model.reload() }
    }

    @ViewBuilder
    private var qrLoginView: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let image = model.qrImage {
                HStack {
                    Spacer()
                    Image(uiImage: image)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 180, height: 180)
                        .padding(8)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    Spacer()
                }
                if let prompt = model.qrPrompt, !prompt.isEmpty {
                    Text(prompt)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !model.qrStatusText.isEmpty {
                    Label(model.qrStatusText, systemImage: "qrcode.viewfinder")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 12) {
                    Button {
                        model.startQrLogin()
                    } label: {
                        Label("刷新二维码", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    Button(role: .cancel) {
                        model.cancelQr()
                    } label: {
                        Label("取消", systemImage: "xmark.circle")
                    }
                    .buttonStyle(.bordered)
                }
            } else {
                Button {
                    model.startQrLogin()
                } label: {
                    HStack(spacing: 8) {
                        if !model.qrStatusText.isEmpty {
                            ProgressView().controlSize(.small)
                            Text(model.qrStatusText)
                        } else {
                            Label("扫码登录", systemImage: "qrcode")
                        }
                    }
                }
                .disabled(model.busy)
            }
        }
    }

    @ViewBuilder
    private var smsLoginView: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("短信登录")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                TextField("区号", text: $model.countryCode)
                    .keyboardType(.numberPad)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 64)
                TextField("手机号", text: $model.phone)
                    .keyboardType(.numberPad)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            HStack(spacing: 8) {
                TextField("验证码", text: $model.smsCode)
                    .keyboardType(.numberPad)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button {
                    model.sendSmsCode()
                } label: {
                    Text(resendTitle)
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .disabled(model.busy || model.resendSeconds > 0 || model.phone.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Button {
                model.submitSmsLogin()
            } label: {
                HStack(spacing: 8) {
                    if model.busy {
                        ProgressView().controlSize(.small)
                    }
                    Label("短信登录", systemImage: "message")
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.busy || model.phone.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.smsCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private var resendTitle: String {
        if resendSeconds > 0 { return "\(resendSeconds)s" }
        return smsCodeSent ? "重新获取" : "获取验证码"
    }
}
