import SwiftUI
import UIKit

/// 我的账号：登录/注册、账号设备列表（免密连接）、修改密码、退出登录、移除设备。
struct AccountView: View {
    @ObservedObject var session: RemoteSessionModel
    @ObservedObject var account: AccountState
    @EnvironmentObject private var appUpdates: AppUpdateChecker
    /// 当前是否为可见的 Tab；切换回来时刷新设备列表，切走时清理临时输入。
    var isActive = true
    /// 发起账号设备连接后回到“远程桌面”页（连接进度与密码弹窗都在那里）。
    var onConnect: () -> Void = {}

    @State private var registering = false
    @State private var usernameInput = ""
    @State private var passwordInput = ""
    @State private var confirmInput = ""
    @State private var changingPassword = false
    @State private var oldPassword = ""
    @State private var newPassword = ""
    @State private var confirmNewPassword = ""
    // 移除设备需要两步确认：先点“移除”，再点该行出现的“确认移除”。
    @State private var removalCandidate: String?

    var body: some View {
        Form {
            if account.loggedIn {
                signedInContent
            } else {
                signInContent
            }
            settingsEntry
        }
        .readableContentWidth()
        .scrollContentBackground(.hidden)
        .background(MobileTheme.pageBackground.ignoresSafeArea())
        .navigationTitle(NSLocalizedString("我的账号", comment: ""))
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .onAppear { if isActive { account.refresh() } }
        .onDisappear {
            account.dismissTransientMessages()
            resetPasswordChange()
            removalCandidate = nil
        }
        .onValueChange(of: isActive) { active in
            if active {
                account.refresh()
            } else {
                account.dismissTransientMessages()
                resetPasswordChange()
                removalCandidate = nil
            }
        }
        .onValueChange(of: account.loggedIn) { _ in
            // 登录成功、退出或登录过期后，不保留任何已输入的密码。
            usernameInput = ""
            passwordInput = ""
            confirmInput = ""
            resetPasswordChange()
            removalCandidate = nil
        }
        .onValueChange(of: account.notice) { notice in
            if notice == .passwordChanged { resetPasswordChange() }
        }
        .onValueChange(of: account.devices) { devices in
            if let candidate = removalCandidate, !devices.contains(where: { $0.id == candidate }) {
                removalCandidate = nil
            }
        }
    }

    // MARK: - 设置入口

    @ViewBuilder
    private var settingsEntry: some View {
        Section {
            NavigationLink(value: HomeDestination.settings) {
                HStack {
                    Label(NSLocalizedString("设置", comment: ""), systemImage: "gearshape")
                    Spacer()
                    if appUpdates.updateAvailable {
                        Text(NSLocalizedString("新版本", comment: "")).foregroundStyle(.secondary)
                        UpdateDot()
                    }
                }
            }
            .accessibilityLabel(appUpdates.updateAvailable
                                ? NSLocalizedString("设置，有新版本", comment: "")
                                : NSLocalizedString("设置", comment: ""))
        }
    }

    // MARK: - 未登录

    @ViewBuilder
    private var signInContent: some View {
        Section {
            TextField(NSLocalizedString("用户名", comment: ""), text: $usernameInput)
                .textContentType(.username)
                .keyboardType(.asciiCapable)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField(registering ? NSLocalizedString("至少 8 位", comment: "")
                                    : NSLocalizedString("密码", comment: ""),
                        text: $passwordInput)
                .textContentType(registering ? UITextContentType.newPassword : UITextContentType.password)
            if registering {
                SecureField(NSLocalizedString("确认密码", comment: ""), text: $confirmInput)
                    .textContentType(UITextContentType.newPassword)
            }
        } header: {
            Text(registering ? NSLocalizedString("注册账号", comment: "")
                             : NSLocalizedString("登录账号", comment: ""))
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text(NSLocalizedString("同一账号下的设备可以互相查看并直接控制，无需输入设备 ID 和密码。", comment: ""))
                if registering {
                    Text(NSLocalizedString("3–32 位字母、数字或 _ . @ -", comment: ""))
                }
            }
        }

        Section {
            Button(action: submit) {
                HStack(spacing: 8) {
                    Text(registering ? NSLocalizedString("注册", comment: "")
                                     : NSLocalizedString("登录", comment: ""))
                        .frame(maxWidth: .infinity)
                    if account.busy { ProgressView() }
                }
            }
            .disabled(!canSubmit)
            if account.busy {
                Text(NSLocalizedString("请稍候…", comment: ""))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            messageRows
            Button(registering ? NSLocalizedString("已有账号？去登录", comment: "")
                               : NSLocalizedString("没有账号？立即注册", comment: "")) {
                registering.toggle()
                confirmInput = ""
                account.dismissTransientMessages()
            }
            .disabled(account.busy)
        }
    }

    private var canSubmit: Bool {
        !account.busy
            && !usernameInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !passwordInput.isEmpty
            && (!registering || !confirmInput.isEmpty)
    }

    private func submit() {
        account.login(username: usernameInput, password: passwordInput,
                      confirmPassword: registering ? confirmInput : nil,
                      register: registering, deviceName: Self.deviceName)
    }

    // 移动端只是控制端；这里只提供平台名称，不读取用户可能设置的设备昵称。
    private static var deviceName: String {
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
    }

    // MARK: - 已登录

    @ViewBuilder
    private var signedInContent: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: "person.crop.circle.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: account.username)
                        .font(.headline)
                        .lineLimit(1)
                    Text(NSLocalizedString("已登录", comment: ""))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            if account.busy {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(NSLocalizedString("请稍候…", comment: ""))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            messageRows
        }

        Section {
            if account.devices.isEmpty {
                if account.loaded {
                    Text(NSLocalizedString("在其他设备上登录同一账号后，它们会显示在这里。", comment: ""))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else if account.refreshing {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(NSLocalizedString("请稍候…", comment: ""))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            ForEach(account.devices) { device in
                deviceRow(device)
            }
            if !session.signalConnected {
                Text(AccountState.message(forError: "SIGNAL_DISCONNECTED"))
                    .font(.footnote)
                    .foregroundStyle(.orange)
            } else if let code = account.refreshErrorCode {
                Text(AccountState.message(forError: code))
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            Button(NSLocalizedString("刷新", comment: "")) { account.refresh() }
                .disabled(account.refreshing || !session.signalConnected)
        } header: {
            Text(NSLocalizedString("账号下的设备", comment: ""))
        }

        Section {
            if changingPassword {
                SecureField(NSLocalizedString("当前密码", comment: ""), text: $oldPassword)
                    .textContentType(UITextContentType.password)
                SecureField(NSLocalizedString("新密码", comment: ""), text: $newPassword)
                    .textContentType(UITextContentType.newPassword)
                SecureField(NSLocalizedString("确认新密码", comment: ""), text: $confirmNewPassword)
                    .textContentType(UITextContentType.newPassword)
                HStack {
                    Button(NSLocalizedString("取消", comment: "")) { resetPasswordChange() }
                        .buttonStyle(.borderless)
                    Spacer()
                    Button(NSLocalizedString("保存", comment: "")) {
                        account.changePassword(old: oldPassword, new: newPassword, confirm: confirmNewPassword)
                    }
                    .buttonStyle(.borderless)
                    .disabled(account.busy || oldPassword.isEmpty || newPassword.isEmpty
                              || confirmNewPassword.isEmpty)
                }
            } else {
                Button(NSLocalizedString("修改密码", comment: "")) {
                    account.dismissTransientMessages()
                    changingPassword = true
                }
            }
        } footer: {
            if changingPassword {
                Text(NSLocalizedString("至少 8 位", comment: ""))
            }
        }

        Section {
            Button(role: .destructive) {
                account.logout()
            } label: {
                Text(NSLocalizedString("退出登录", comment: ""))
            }
        }
    }

    @ViewBuilder
    private func deviceRow(_ device: AccountState.Device) -> some View {
        let confirming = removalCandidate == device.id
        let statusText = device.isSelf ? NSLocalizedString("本机", comment: "")
            : device.online ? NSLocalizedString("在线", comment: "") : NSLocalizedString("离线", comment: "")
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: device.name.isEmpty ? device.id : device.name)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(verbatim: "ID \(device.id)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(statusText)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(device.online || device.isSelf ? Color.green : Color.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if confirming {
                Button(role: .destructive) {
                    removalCandidate = nil
                    account.removeDevice(device.id)
                } label: {
                    Text(NSLocalizedString("确认移除", comment: ""))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(account.busy)
                Button(NSLocalizedString("取消", comment: "")) { removalCandidate = nil }
                    .buttonStyle(.borderless)
            } else {
                if !device.isSelf {
                    Button(NSLocalizedString("连接", comment: "")) { connect(device) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(!device.online || !session.canStartConnection || account.busy)
                }
                Button(NSLocalizedString("移除", comment: ""), role: .destructive) {
                    removalCandidate = device.id
                }
                .buttonStyle(.borderless)
                .disabled(account.busy)
            }
        }
    }

    // 回到主页后再发起连接：连接进度、失败提示与“需要密码”弹窗都在主页上。
    private func connect(_ device: AccountState.Device) {
        guard session.canStartConnection else { return }
        onConnect()
        session.connectViaAccount(deviceID: device.id)
    }

    @ViewBuilder
    private var messageRows: some View {
        if let code = account.errorCode {
            Text(AccountState.message(forError: code))
                .font(.footnote)
                .foregroundStyle(.red)
        }
        if let notice = account.notice {
            Text(AccountState.message(for: notice))
                .font(.footnote)
                .foregroundStyle(.green)
        }
    }

    private func resetPasswordChange() {
        changingPassword = false
        oldPassword = ""
        newPassword = ""
        confirmNewPassword = ""
    }
}
