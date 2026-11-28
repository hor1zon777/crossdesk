import Foundation
import Security

/// 账号凭据：用户名与服务器签发的会话令牌。令牌属于敏感信息，绝不写入日志。
struct AccountCredential: Equatable {
    let username: String
    let token: String
}

/// 账号令牌的持久化接口。生产环境使用 Keychain，测试使用内存实现。
/// `scope` 是信令服务器端点（host:port 归一化后的字符串），切换服务器后旧令牌不可用。
protocol AccountCredentialStoring {
    func load(scope: String) -> AccountCredential?
    @discardableResult func save(_ credential: AccountCredential, scope: String) -> Bool
    @discardableResult func remove(scope: String) -> Bool
}

/// 使用 Keychain 保存账号令牌：仅本机、首次解锁后可访问，不参与 iCloud 同步。
struct KeychainAccountCredentialStore: AccountCredentialStoring {
    private static let service = "cn.crossdesk.mobile.account-token"

    private func baseQuery(scope: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.service,
         kSecAttrAccount as String: scope]
    }

    func load(scope: String) -> AccountCredential? {
        var attributes = baseQuery(scope: scope)
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(attributes as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: String],
              let username = object["username"], let token = object["token"],
              !username.isEmpty, !token.isEmpty else { return nil }
        return AccountCredential(username: username, token: token)
    }

    @discardableResult
    func save(_ credential: AccountCredential, scope: String) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: [
            "username": credential.username,
            "token": credential.token,
        ]) else { return false }
        let base = baseQuery(scope: scope)
        let value = [kSecValueData as String: data]
        let status = SecItemUpdate(base as CFDictionary, value as CFDictionary)
        if status != errSecItemNotFound { return status == errSecSuccess }
        var attributes = base.merging(value) { _, new in new }
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    func remove(scope: String) -> Bool {
        let status = SecItemDelete(baseQuery(scope: scope) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

/// 账号登录状态：同一账号下的设备可互相查看并免密码控制。
///
/// 所有方法都必须在主线程调用（桥接层已把信令回调切到主队列），与 `AnnouncementInbox`
/// 的用法一致。请求通过 `send` 闭包交给桥接层发送，响应通过 `receive(_:)` 回灌。
/// 账号凭据是服务器签发的会话令牌：连接同账号设备时，密码字段携带 "acct-v1:<令牌>"。
final class AccountState: ObservableObject {
    static let joinPrefix = "acct-v1:"
    static let requestTimeout: TimeInterval = 15
    static let refreshInterval: TimeInterval = 60

    struct Device: Equatable, Identifiable {
        let id: String
        let name: String
        let platform: String
        let online: Bool
        let isSelf: Bool
    }

    enum Notice: Equatable {
        case passwordChanged
        case deviceRemoved
    }

    private enum Operation {
        case login
        case changePassword
        case removeDevice
    }

    /// 已持有令牌（本地视为已登录，是否仍然有效由服务器在刷新时确认）。
    @Published private(set) var loggedIn = false
    /// 已收到过服务器返回的设备列表。
    @Published private(set) var loaded = false
    /// 登录/注册/修改密码/移除设备请求进行中。
    @Published private(set) var busy = false
    @Published private(set) var refreshing = false
    @Published private(set) var username = ""
    @Published private(set) var devices: [Device] = []
    /// 服务器 error_code，或本地的 TIMEOUT / SIGNAL_DISCONNECTED / PASSWORD_MISMATCH / STORAGE_FAILED。
    @Published private(set) var errorCode: String?
    /// 设备列表刷新失败的原因（仅 TIMEOUT 或服务器错误码）。
    @Published private(set) var refreshErrorCode: String?
    @Published private(set) var retryAfter = 0
    @Published private(set) var notice: Notice?

    /// 由桥接层实现：参数为 JSON 请求体与 request_id。
    var send: ((Data, String) -> Void)?

    private let store: AccountCredentialStoring
    private var scope = ""
    private var token = ""
    private var connected = false
    private var sequence = 0
    private var operation: Operation?
    private var operationID: String?
    private var pendingUsername = ""
    private var refreshID: String?
    private var operationTimer: Timer?
    private var refreshTimeoutTimer: Timer?
    private var periodicTimer: Timer?

    init(store: AccountCredentialStoring = KeychainAccountCredentialStore()) {
        self.store = store
    }

    deinit {
        operationTimer?.invalidate()
        refreshTimeoutTimer?.invalidate()
        periodicTimer?.invalidate()
    }

    // MARK: - 生命周期

    /// 启动或切换信令服务器时恢复该服务器保存的令牌（随后在信令连上后向服务器确认）。
    func configure(scope newScope: String) {
        guard !newScope.isEmpty, newScope != scope else { return }
        reset()
        scope = newScope
        if let credential = store.load(scope: newScope) {
            username = credential.username
            token = credential.token
            loggedIn = true
        }
    }

    /// 清空内存状态（撤回隐私授权、切换服务器时使用），不删除已保存的令牌。
    func reset() {
        cancelOperation()
        cancelRefresh()
        periodicTimer?.invalidate()
        periodicTimer = nil
        scope = ""
        token = ""
        connected = false
        pendingUsername = ""
        loggedIn = false
        loaded = false
        username = ""
        devices = []
        errorCode = nil
        refreshErrorCode = nil
        retryAfter = 0
        notice = nil
    }

    /// 信令连接状态变化：连上后立即刷新并每 60 秒刷新一次；断开后停止。
    func setConnected(_ value: Bool) {
        connected = value
        if value {
            if periodicTimer == nil {
                periodicTimer = makeTimer(after: Self.refreshInterval, repeats: true) { [weak self] in
                    self?.refresh()
                }
            }
            refresh()
        } else {
            periodicTimer?.invalidate()
            periodicTimer = nil
            // 保留设备列表，离线时仍可展示；进行中的请求不会再有响应。
            cancelRefresh()
            if busy { finishOperation(error: "SIGNAL_DISCONNECTED") }
        }
    }

    /// 离开账号页时清除一次性提示；登录过期提示要保留到用户重新登录。
    func dismissTransientMessages() {
        notice = nil
        refreshErrorCode = nil
        if errorCode != "ACCOUNT_SESSION_INVALID" {
            errorCode = nil
            retryAfter = 0
        }
    }

    // MARK: - 请求

    func refresh() {
        guard connected, !token.isEmpty else { return }
        let id = nextID("list")
        refreshID = id
        refreshing = true
        refreshTimeoutTimer?.invalidate()
        refreshTimeoutTimer = makeTimer(after: Self.requestTimeout) { [weak self] in
            self?.refreshTimedOut(id)
        }
        transmit(["type": "account_devices", "request_id": id, "account_token": token], id: id)
    }

    /// 登录或注册。移动端只是控制端，必须发送 bind_device=false。
    func login(username rawUsername: String, password: String, confirmPassword: String? = nil,
               register: Bool, deviceName: String) {
        guard !busy else { return }
        let name = rawUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        clearMessages()
        if let failure = Self.validate(username: name, password: password) {
            errorCode = failure
            return
        }
        if register && confirmPassword != password {
            errorCode = "PASSWORD_MISMATCH"
            return
        }
        guard connected, !scope.isEmpty else {
            errorCode = "SIGNAL_DISCONNECTED"
            return
        }
        let id = begin(.login)
        pendingUsername = name
        transmit(["type": register ? "account_register" : "account_login",
                  "request_id": id, "username": name, "password": password,
                  "bind_device": false, "client": "ios", "device_name": deviceName], id: id)
    }

    /// 退出登录：无论服务器是否响应，都立即清除本地令牌。
    func logout() {
        let oldToken = token
        cancelOperation()
        notice = nil
        retryAfter = 0
        signOutLocally(error: nil)
        guard connected, !oldToken.isEmpty else { return }
        revoke(token: oldToken)
    }

    func changePassword(old oldPassword: String, new newPassword: String, confirm: String) {
        guard !busy, loggedIn else { return }
        clearMessages()
        guard !oldPassword.isEmpty, (8...128).contains(newPassword.utf8.count) else {
            errorCode = "INVALID_PASSWORD"
            return
        }
        guard newPassword == confirm else {
            errorCode = "PASSWORD_MISMATCH"
            return
        }
        guard connected else {
            errorCode = "SIGNAL_DISCONNECTED"
            return
        }
        let id = begin(.changePassword)
        transmit(["type": "account_change_password", "request_id": id, "account_token": token,
                  "old_password": oldPassword, "new_password": newPassword], id: id)
    }

    func removeDevice(_ deviceID: String) {
        guard !busy, loggedIn, !deviceID.isEmpty else { return }
        clearMessages()
        guard connected else {
            errorCode = "SIGNAL_DISCONNECTED"
            return
        }
        let id = begin(.removeDevice)
        transmit(["type": "account_remove_device", "request_id": id, "account_token": token,
                  "device_id": deviceID], id: id)
    }

    /// 桥接层未能把请求发出（信令断开等）。
    func failed(requestID id: String) {
        if id == refreshID {
            // 等待信令恢复后的下一次刷新，不打扰用户。
            cancelRefresh()
        } else if id == operationID {
            finishOperation(error: "SIGNAL_DISCONNECTED")
        }
    }

    /// 同账号设备的连接密码："acct-v1:<令牌>"；设备不在账号列表中时返回 nil。
    func joinPassword(for deviceID: String) -> String? {
        guard loggedIn, !token.isEmpty,
              devices.contains(where: { $0.id == deviceID && !$0.isSelf }) else { return nil }
        return Self.joinPrefix + token
    }

    // MARK: - 响应

    func receive(_ data: Data) {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = object["type"] as? String, type.hasPrefix("account_") else { return }
        let id = object["request_id"] as? String ?? ""
        let success = object["status"] as? String == "success"
        let code = object["error_code"] as? String ?? ""

        if type == "account_devices" {
            receiveDevices(object, id: id, success: success, code: code)
            return
        }
        guard let finished = operation, id == operationID else { return }
        cancelOperation()
        guard success else {
            errorCode = code.isEmpty ? "SERVER_ERROR" : code
            retryAfter = (object["retry_after"] as? Int) ?? 0
            if code == "ACCOUNT_SESSION_INVALID" { signOutLocally(error: code) }
            return
        }
        errorCode = nil
        retryAfter = 0
        switch finished {
        case .login:
            guard let newToken = object["account_token"] as? String, Self.isValidToken(newToken) else {
                errorCode = "SERVER_ERROR"
                return
            }
            let reported = (object["username"] as? String) ?? ""
            let name = reported.isEmpty ? pendingUsername : reported
            guard store.save(AccountCredential(username: name, token: newToken), scope: scope) else {
                // 令牌无法安全保存时不保持登录，并尽力撤销刚签发的会话。
                revoke(token: newToken)
                errorCode = "STORAGE_FAILED"
                return
            }
            token = newToken
            username = name
            loggedIn = true
            loaded = false
            devices = []
            refreshErrorCode = nil
        case .changePassword:
            notice = .passwordChanged
        case .removeDevice:
            notice = .deviceRemoved
        }
        refresh()
    }

    private func receiveDevices(_ object: [String: Any], id: String, success: Bool, code: String) {
        guard let expected = refreshID, id == expected else { return }
        cancelRefresh()
        guard success else {
            if code == "ACCOUNT_SESSION_INVALID" {
                // 令牌被撤销、过期或账号已删除：本地退出登录。
                signOutLocally(error: code)
            } else {
                refreshErrorCode = code.isEmpty ? "SERVER_ERROR" : code
            }
            return
        }
        if object["logged_in"] as? Bool == false {
            signOutLocally(error: "ACCOUNT_SESSION_INVALID")
            return
        }
        if let reported = object["username"] as? String, !reported.isEmpty, reported != username {
            username = reported
            _ = store.save(AccountCredential(username: reported, token: token), scope: scope)
        }
        var parsed: [Device] = []
        if let list = object["devices"] as? [Any] {
            for case let item as [String: Any] in list {
                guard let deviceID = item["id"] as? String, !deviceID.isEmpty else { continue }
                parsed.append(Device(id: deviceID,
                                     name: item["name"] as? String ?? "",
                                     platform: item["platform"] as? String ?? "",
                                     online: item["online"] as? Bool ?? false,
                                     isSelf: item["self"] as? Bool ?? false))
            }
        }
        // 在线设备排在前面，其余保持服务器顺序（stable）。
        devices = parsed.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.online != rhs.element.online { return lhs.element.online }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
        loaded = true
        refreshErrorCode = nil
    }

    // MARK: - 超时（旧服务器不认识账号消息，不会回复）

    func operationTimedOut(_ id: String) {
        guard operationID == id else { return }
        finishOperation(error: "TIMEOUT")
    }

    func refreshTimedOut(_ id: String) {
        guard refreshID == id else { return }
        cancelRefresh()
        refreshErrorCode = "TIMEOUT"
    }

    // MARK: - 内部实现

    private func clearMessages() {
        errorCode = nil
        retryAfter = 0
        notice = nil
    }

    private func begin(_ newOperation: Operation) -> String {
        let id = nextID("account")
        operation = newOperation
        operationID = id
        busy = true
        operationTimer?.invalidate()
        operationTimer = makeTimer(after: Self.requestTimeout) { [weak self] in
            self?.operationTimedOut(id)
        }
        return id
    }

    private func finishOperation(error code: String) {
        cancelOperation()
        errorCode = code
    }

    private func cancelOperation() {
        operationTimer?.invalidate()
        operationTimer = nil
        operation = nil
        operationID = nil
        busy = false
    }

    private func cancelRefresh() {
        refreshTimeoutTimer?.invalidate()
        refreshTimeoutTimer = nil
        refreshID = nil
        refreshing = false
    }

    private func signOutLocally(error: String?) {
        token = ""
        username = ""
        loggedIn = false
        loaded = false
        devices = []
        refreshErrorCode = nil
        cancelRefresh()
        if !scope.isEmpty { _ = store.remove(scope: scope) }
        errorCode = error
    }

    /// 通知服务器撤销令牌（尽力而为，不等待响应）。
    private func revoke(token revoked: String) {
        let id = nextID("logout")
        transmit(["type": "account_logout", "request_id": id, "account_token": revoked,
                  "unbind_device": false], id: id)
    }

    private func nextID(_ prefix: String) -> String {
        sequence += 1
        return "\(prefix)-\(sequence)"
    }

    private func transmit(_ request: [String: Any], id: String) {
        guard let data = try? JSONSerialization.data(withJSONObject: request) else {
            failed(requestID: id)
            return
        }
        send?(data, id)
    }

    private func makeTimer(after interval: TimeInterval, repeats: Bool = false,
                           _ action: @escaping () -> Void) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: repeats) { _ in action() }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    static func validate(username: String, password: String) -> String? {
        guard username.range(of: "^[A-Za-z0-9_.@-]{3,32}$", options: .regularExpression) != nil else {
            return "INVALID_USERNAME"
        }
        guard (8...128).contains(password.utf8.count) else { return "INVALID_PASSWORD" }
        return nil
    }

    /// 令牌为 64 位小写十六进制。
    static func isValidToken(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

// MARK: - 界面文案（以中文原文为键，译文见 Localizable.strings）

extension AccountState {
    static func message(forError code: String) -> String {
        switch code {
        case "INVALID_USERNAME": return NSLocalizedString("用户名须为 3–32 位字母、数字或 _ . @ -。", comment: "")
        case "INVALID_PASSWORD": return NSLocalizedString("密码长度须为 8–128 位。", comment: "")
        case "PASSWORD_MISMATCH": return NSLocalizedString("两次输入的密码不一致。", comment: "")
        case "ACCOUNT_EXISTS": return NSLocalizedString("该用户名已被注册。", comment: "")
        case "AUTHENTICATION_FAILED": return NSLocalizedString("用户名或密码错误。", comment: "")
        case "AUTHENTICATION_THROTTLED", "CREDENTIAL_RATE_LIMITED":
            return NSLocalizedString("验证尝试过于频繁，请稍后重试。", comment: "")
        case "CREDENTIAL_SERVICE_BUSY": return NSLocalizedString("服务器繁忙，请稍后重试。", comment: "")
        case "REGISTRATION_DISABLED": return NSLocalizedString("服务器已关闭账号注册。", comment: "")
        case "DEVICE_LIMIT": return NSLocalizedString("该账号的设备数量已达上限。", comment: "")
        case "ACCOUNT_SESSION_INVALID": return NSLocalizedString("登录已过期，请重新登录。", comment: "")
        case "DEVICE_NOT_FOUND": return NSLocalizedString("该设备已不在此账号下。", comment: "")
        case "NOT_AUTHENTICATED": return NSLocalizedString("当前服务器或设备身份不支持账号功能。", comment: "")
        case "TIMEOUT": return NSLocalizedString("服务器无响应，可能尚不支持账号功能。", comment: "")
        case "SIGNAL_DISCONNECTED": return NSLocalizedString("未连接到信令服务器。", comment: "")
        case "STORAGE_FAILED": return NSLocalizedString("安全存储不可用，请解锁设备后重试", comment: "")
        default: return NSLocalizedString("操作失败，请稍后重试。", comment: "")
        }
    }

    static func message(for notice: Notice) -> String {
        switch notice {
        case .passwordChanged: return NSLocalizedString("密码已修改。", comment: "")
        case .deviceRemoved: return NSLocalizedString("设备已从账号移除。", comment: "")
        }
    }
}
