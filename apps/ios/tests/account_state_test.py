"""Exercise the production account state machine (login, refresh, sessions) on macOS."""

from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


@unittest.skipUnless(sys.platform == "darwin", "requires the Apple Swift runtime")
class AccountStateTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory(prefix="crossdesk-account-state-")
        cls.addClassCleanup(cls.temp.cleanup)
        root = Path(cls.temp.name)
        harness = root / "AccountStateTests.swift"
        harness.write_text(r'''
import Foundation

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fatalError(message) }
}

final class MemoryStore: AccountCredentialStoring {
    var items: [String: AccountCredential] = [:]
    var saveSucceeds = true
    func load(scope: String) -> AccountCredential? { items[scope] }
    func save(_ credential: AccountCredential, scope: String) -> Bool {
        guard saveSucceeds else { return false }
        items[scope] = credential
        return true
    }
    func remove(scope: String) -> Bool {
        items[scope] = nil
        return true
    }
}

let token = String(repeating: "ab", count: 32)
let scopeA = "server-a:9099"

func seededStore() -> MemoryStore {
    let store = MemoryStore()
    store.items[scopeA] = AccountCredential(username: "alice", token: token)
    return store
}

final class Fixture {
    let store: MemoryStore
    let state: AccountState
    var sent: [[String: Any]] = []

    init(store: MemoryStore = MemoryStore(), connected: Bool = true) {
        self.store = store
        let state = AccountState(store: store)
        self.state = state
        state.send = { [unowned self] data, id in
            let object = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
            expect(object["request_id"] as? String == id, "request id matches the callback")
            self.sent.append(object)
        }
        state.configure(scope: scopeA)
        if connected { state.setConnected(true) }
    }

    var last: [String: Any] { sent.last! }

    func reply(_ object: [String: Any]) {
        state.receive(try! JSONSerialization.data(withJSONObject: object))
    }

    func answer(_ request: [String: Any], _ fields: [String: Any]) {
        var response = fields
        response["type"] = request["type"]
        response["request_id"] = request["request_id"]
        reply(response)
    }

    func attemptLogin(register: Bool = false) {
        state.login(username: "alice", password: "password1",
                    confirmPassword: register ? "password1" : nil,
                    register: register, deviceName: "iPhone")
    }

    func signIn() {
        attemptLogin()
        answer(last, ["status": "success", "username": "alice", "account_token": token,
                      "token_expires_at": 1790000000, "device_bound": false])
        answer(last, ["status": "success", "logged_in": true, "username": "alice",
                      "device_bound": false, "devices": []])
    }
}

@main
enum AccountStateTests {
    static func main() {
        switch CommandLine.arguments[1] {
        case "login": login()
        case "validation": validation()
        case "failures": failures()
        case "restore": restore()
        case "logout": logout()
        case "timeouts": timeouts()
        case "operations": operations()
        case "storage": storage()
        case "messages": messages()
        default: fatalError("Unknown test")
        }
    }

    static func login() {
        let f = Fixture()
        expect(f.sent.isEmpty, "Nothing to refresh without a token")
        f.state.login(username: "  alice ", password: "password1", register: false, deviceName: "iPhone")
        expect(f.state.busy, "Busy while waiting for the server")
        let request = f.last
        expect(request["type"] as? String == "account_login", "Login request type")
        expect(request["username"] as? String == "alice", "Username is trimmed")
        expect(request["password"] as? String == "password1", "Password is sent")
        expect(request["bind_device"] as? Bool == false, "Mobile clients never bind the device")
        expect(request["client"] as? String == "ios", "Client identifier")
        expect(request["device_name"] as? String == "iPhone", "Device name")
        f.attemptLogin()
        expect(f.sent.count == 1, "A second request is ignored while busy")

        f.answer(request, ["status": "success", "username": "alice", "account_token": token,
                           "token_expires_at": 1790000000, "device_bound": false])
        expect(f.state.loggedIn && !f.state.busy && f.state.username == "alice", "Signed in")
        expect(f.store.items[scopeA] == AccountCredential(username: "alice", token: token),
               "The token is stored for this server")
        let list = f.last
        expect(list["type"] as? String == "account_devices" && list["account_token"] as? String == token,
               "A device list is requested right after sign-in")

        f.answer(list, ["status": "success", "logged_in": true, "username": "alice", "device_bound": false,
                        "devices": [
                            ["id": "111111111", "name": "Home", "platform": "macos", "online": false, "self": false],
                            ["id": "222222222", "name": "Office", "platform": "windows", "online": true, "self": false],
                            ["id": "333333333", "name": "Me", "platform": "ios", "online": true, "self": true],
                            ["name": "no id"],
                        ]])
        expect(f.state.loaded, "Device list loaded")
        expect(f.state.devices.map(\.id) == ["222222222", "333333333", "111111111"],
               "Online devices first, malformed entries skipped")
        expect(f.state.joinPassword(for: "222222222") == "acct-v1:" + token, "Join password carries the token")
        expect(f.state.joinPassword(for: "111111111") == "acct-v1:" + token, "Offline devices are still account devices")
        expect(f.state.joinPassword(for: "333333333") == nil, "The local device is not connectable")
        expect(f.state.joinPassword(for: "999999999") == nil, "Unknown devices never receive the token")

        f.state.setConnected(false)
        expect(f.state.devices.count == 3, "The list stays visible while offline")
    }

    static func validation() {
        let f = Fixture()
        f.state.login(username: "ab", password: "password1", register: false, deviceName: "iPhone")
        expect(f.state.errorCode == "INVALID_USERNAME" && f.sent.isEmpty && !f.state.busy, "Short username")
        f.state.login(username: "bad name", password: "password1", register: false, deviceName: "iPhone")
        expect(f.state.errorCode == "INVALID_USERNAME" && f.sent.isEmpty, "Illegal username characters")
        f.state.login(username: "alice", password: "short", register: false, deviceName: "iPhone")
        expect(f.state.errorCode == "INVALID_PASSWORD" && f.sent.isEmpty, "Short password")
        f.state.login(username: "alice", password: "password1", confirmPassword: "password2",
                      register: true, deviceName: "iPhone")
        expect(f.state.errorCode == "PASSWORD_MISMATCH" && f.sent.isEmpty, "Registration confirms the password")
        f.state.login(username: "alice", password: "password1", confirmPassword: nil,
                      register: true, deviceName: "iPhone")
        expect(f.state.errorCode == "PASSWORD_MISMATCH" && f.sent.isEmpty, "A missing confirmation is a mismatch")

        let offline = Fixture(connected: false)
        offline.attemptLogin()
        expect(offline.state.errorCode == "SIGNAL_DISCONNECTED" && offline.sent.isEmpty && !offline.state.busy,
               "Nothing is sent without signaling")

        f.attemptLogin(register: true)
        expect(f.last["type"] as? String == "account_register" && f.last["bind_device"] as? Bool == false,
               "Registration request")
        expect(f.state.errorCode == nil, "A new attempt clears the previous error")

        expect(AccountState.validate(username: "a.b@c-d_e", password: String(repeating: "x", count: 128)) == nil,
               "Boundary values are accepted")
        expect(AccountState.validate(username: String(repeating: "a", count: 33), password: "password1") == "INVALID_USERNAME",
               "Username length limit")
        expect(AccountState.validate(username: "alice", password: String(repeating: "x", count: 129)) == "INVALID_PASSWORD",
               "Password length limit")
        expect(AccountState.validate(username: "alice", password: "密码") == "INVALID_PASSWORD" &&
               AccountState.validate(username: "alice", password: "密码密") == nil,
               "Password length is measured in bytes: each CJK character is three bytes")
    }

    static func failures() {
        let f = Fixture()
        f.attemptLogin()
        let request = f.last
        f.reply(["type": "account_login", "request_id": "other", "status": "failed", "error_code": "ACCOUNT_EXISTS"])
        expect(f.state.busy && f.state.errorCode == nil, "Foreign request ids are ignored")
        f.answer(request, ["status": "failed", "error_code": "AUTHENTICATION_THROTTLED", "retry_after": 30])
        expect(!f.state.busy && f.state.errorCode == "AUTHENTICATION_THROTTLED" && f.state.retryAfter == 30
               && !f.state.loggedIn, "Throttled login")

        f.attemptLogin()
        f.answer(f.last, ["status": "success", "username": "alice", "account_token": "not-a-token"])
        expect(f.state.errorCode == "SERVER_ERROR" && !f.state.loggedIn && f.store.items.isEmpty,
               "A malformed token is rejected and never stored")

        f.attemptLogin()
        f.answer(f.last, ["status": "failed"])
        expect(f.state.errorCode == "SERVER_ERROR", "A failure without a code is a server error")

        f.state.receive(Data(#"{"type":"presence","devices":[]}"#.utf8))
        f.state.receive(Data("not json".utf8))
        expect(f.state.errorCode == "SERVER_ERROR", "Unrelated or malformed messages are ignored")
    }

    static func restore() {
        let store = seededStore()
        let f = Fixture(store: store, connected: false)
        expect(f.state.loggedIn && f.state.username == "alice" && !f.state.loaded, "Restored from storage")
        f.state.refresh()
        expect(f.sent.isEmpty, "No request without signaling")
        f.state.setConnected(true)
        expect(f.sent.count == 1 && f.last["type"] as? String == "account_devices"
               && f.last["account_token"] as? String == token, "The list is requested when signaling connects")

        f.state.configure(scope: "server-b:9099")
        expect(!f.state.loggedIn && f.state.username.isEmpty && f.state.devices.isEmpty,
               "Tokens are bound to the signaling server")
        expect(store.items[scopeA] != nil, "Switching servers keeps the other server's token")
        f.state.configure(scope: scopeA)
        expect(f.state.loggedIn, "Switching back restores the token")

        f.state.setConnected(true)
        let list = f.last
        f.reply(["type": "account_devices", "request_id": "stale", "status": "failed",
                 "error_code": "ACCOUNT_SESSION_INVALID"])
        expect(f.state.loggedIn, "A stale list response is ignored")
        f.answer(list, ["status": "failed", "error_code": "ACCOUNT_SESSION_INVALID"])
        expect(!f.state.loggedIn && f.state.errorCode == "ACCOUNT_SESSION_INVALID" && store.items.isEmpty
               && f.state.joinPassword(for: "222222222") == nil, "An invalid session clears the saved token")
        f.state.dismissTransientMessages()
        expect(f.state.errorCode == "ACCOUNT_SESSION_INVALID", "The expiry notice survives leaving the page")
        let count = f.sent.count
        f.state.refresh()
        expect(f.sent.count == count, "No refresh after sign-out")

        let g = Fixture(store: seededStore())
        g.answer(g.last, ["status": "success", "logged_in": false])
        expect(!g.state.loggedIn && g.state.errorCode == "ACCOUNT_SESSION_INVALID",
               "logged_in=false for a stored token means the session is gone")

        let h = Fixture(store: seededStore())
        h.answer(h.last, ["status": "success", "logged_in": true, "username": "Alice", "devices": []])
        expect(h.state.username == "Alice" && h.store.items[scopeA]?.username == "Alice",
               "The canonical username from the server is persisted")
    }

    static func logout() {
        let f = Fixture()
        f.signIn()
        let before = f.sent.count
        f.state.logout()
        expect(!f.state.loggedIn && f.state.devices.isEmpty && f.store.items.isEmpty && f.state.errorCode == nil,
               "Sign-out clears the local state and token")
        let request = f.last
        expect(f.sent.count == before + 1 && request["type"] as? String == "account_logout"
               && request["account_token"] as? String == token && request["unbind_device"] as? Bool == false,
               "The server is told to revoke the token")
        f.answer(request, ["status": "success"])
        expect(!f.state.loggedIn, "A late response changes nothing")

        let g = Fixture()
        g.signIn()
        g.state.setConnected(false)
        let count = g.sent.count
        g.state.logout()
        expect(!g.state.loggedIn && g.store.items.isEmpty && g.sent.count == count,
               "Sign-out works without signaling")
    }

    static func timeouts() {
        let f = Fixture()
        f.attemptLogin()
        let id = f.last["request_id"] as! String
        f.state.operationTimedOut("stale")
        expect(f.state.busy, "A stale timer is ignored")
        f.state.operationTimedOut(id)
        expect(!f.state.busy && f.state.errorCode == "TIMEOUT", "Old servers never reply")
        f.answer(f.last, ["status": "success", "username": "alice", "account_token": token])
        expect(!f.state.loggedIn, "A late reply after the timeout is ignored")

        let g = Fixture()
        g.signIn()
        g.state.refresh()
        expect(g.state.refreshing, "Refresh in flight")
        g.state.refreshTimedOut(g.last["request_id"] as! String)
        expect(!g.state.refreshing && g.state.refreshErrorCode == "TIMEOUT" && g.state.loggedIn,
               "A refresh timeout keeps the session")
        g.state.refresh()
        g.answer(g.last, ["status": "success", "logged_in": true, "username": "alice", "devices": []])
        expect(g.state.refreshErrorCode == nil, "A successful refresh clears the timeout")

        let h = Fixture()
        h.attemptLogin()
        h.state.setConnected(false)
        expect(!h.state.busy && h.state.errorCode == "SIGNAL_DISCONNECTED", "Disconnect ends a pending request")

        let k = Fixture()
        k.attemptLogin()
        k.state.failed(requestID: k.last["request_id"] as! String)
        expect(!k.state.busy && k.state.errorCode == "SIGNAL_DISCONNECTED", "A send failure ends the request")
    }

    static func operations() {
        let f = Fixture()
        f.signIn()
        f.state.changePassword(old: "", new: "newpassword", confirm: "newpassword")
        expect(f.state.errorCode == "INVALID_PASSWORD", "The current password is required")
        f.state.changePassword(old: "password1", new: "short", confirm: "short")
        expect(f.state.errorCode == "INVALID_PASSWORD", "The new password length is checked")
        f.state.changePassword(old: "password1", new: "newpassword", confirm: "different")
        expect(f.state.errorCode == "PASSWORD_MISMATCH", "The confirmation must match")
        let before = f.sent.count
        expect(before == 2, "Local validation sends nothing")

        f.state.changePassword(old: "password1", new: "newpassword", confirm: "newpassword")
        var request = f.last
        expect(request["type"] as? String == "account_change_password" && request["account_token"] as? String == token
               && request["old_password"] as? String == "password1"
               && request["new_password"] as? String == "newpassword" && f.state.busy, "Change password request")
        f.answer(request, ["status": "failed", "error_code": "AUTHENTICATION_FAILED"])
        expect(f.state.errorCode == "AUTHENTICATION_FAILED" && f.state.loggedIn && !f.state.busy,
               "A wrong current password keeps the session")

        f.state.changePassword(old: "password1", new: "newpassword", confirm: "newpassword")
        f.answer(f.last, ["status": "success"])
        expect(f.state.notice == .passwordChanged && f.state.errorCode == nil && f.state.loggedIn,
               "The current token stays valid after changing the password")

        f.state.removeDevice("222222222")
        request = f.last
        expect(request["type"] as? String == "account_remove_device" && request["device_id"] as? String == "222222222"
               && request["account_token"] as? String == token && f.state.notice == nil, "Remove request")
        f.answer(request, ["status": "success"])
        expect(f.state.notice == .deviceRemoved && f.last["type"] as? String == "account_devices",
               "The list is fetched again after removing a device")

        f.state.removeDevice("999999999")
        f.answer(f.last, ["status": "failed", "error_code": "DEVICE_NOT_FOUND"])
        expect(f.state.errorCode == "DEVICE_NOT_FOUND" && f.state.notice == nil && f.state.loggedIn,
               "Removing an unknown device reports the error")

        f.state.removeDevice("111111111")
        f.answer(f.last, ["status": "failed", "error_code": "ACCOUNT_SESSION_INVALID"])
        expect(!f.state.loggedIn && f.store.items.isEmpty && f.state.errorCode == "ACCOUNT_SESSION_INVALID",
               "An expired session during an operation signs out")

        f.state.removeDevice("111111111")
        f.state.changePassword(old: "a", new: "newpassword", confirm: "newpassword")
        expect(!f.state.busy, "Signed-out clients cannot run account operations")
    }

    static func storage() {
        let f = Fixture()
        f.store.saveSucceeds = false
        f.attemptLogin()
        f.answer(f.last, ["status": "success", "username": "alice", "account_token": token])
        expect(!f.state.loggedIn && f.state.errorCode == "STORAGE_FAILED",
               "A token that cannot be stored does not keep the session")
        let revoke = f.last
        expect(revoke["type"] as? String == "account_logout" && revoke["account_token"] as? String == token,
               "The unusable token is revoked")
    }

    static func messages() {
        expect(AccountState.message(forError: "TIMEOUT") == "服务器无响应，可能尚不支持账号功能。", "Timeout text")
        expect(AccountState.message(forError: "AUTHENTICATION_THROTTLED")
               == AccountState.message(forError: "CREDENTIAL_RATE_LIMITED"), "Throttling texts are shared")
        expect(AccountState.message(forError: "ACCOUNT_SESSION_INVALID") == "登录已过期，请重新登录。", "Expired text")
        expect(AccountState.message(forError: "SOMETHING_ELSE") == "操作失败，请稍后重试。", "Unknown errors")
        expect(AccountState.message(for: .passwordChanged) == "密码已修改。", "Password notice")
        expect(AccountState.message(for: .deviceRemoved) == "设备已从账号移除。", "Removal notice")
    }
}
''', encoding="utf-8")
        source = Path(__file__).resolve().parents[1] / "CrossDeskMobile/AccountState.swift"
        cls.binary = root / "account-state-tests"
        subprocess.run(["xcrun", "swiftc", str(source), str(harness), "-o", str(cls.binary)],
                       check=True, capture_output=True, text=True)

    def run_case(self, name):
        result = subprocess.run([str(self.binary), name], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr or result.stdout)

    def test_login_and_device_list(self):
        self.run_case("login")

    def test_local_validation(self):
        self.run_case("validation")

    def test_failed_and_foreign_responses(self):
        self.run_case("failures")

    def test_restore_servers_and_expired_sessions(self):
        self.run_case("restore")

    def test_logout_always_clears_the_token(self):
        self.run_case("logout")

    def test_timeouts_and_disconnects(self):
        self.run_case("timeouts")

    def test_password_change_and_device_removal(self):
        self.run_case("operations")

    def test_unstorable_token_is_revoked(self):
        self.run_case("storage")

    def test_localized_messages(self):
        self.run_case("messages")


if __name__ == "__main__":
    unittest.main()
