package cn.crossdesk.mobile;

import org.json.JSONArray;
import org.json.JSONObject;
import org.junit.Test;
import java.util.ArrayList;
import java.util.List;
import static org.junit.Assert.*;

public class AccountStateTest {
    private static final String TOKEN = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";

    private static final class Harness {
        final AccountState state = new AccountState();
        final List<JSONObject> sent = new ArrayList<>();
        final List<String> credentials = new ArrayList<>();
        int changes;
        boolean sendResult = true;
        Harness() {
            state.sender = request -> { if (sendResult) sent.add(request); return sendResult; };
            state.credentials = (username, token) -> credentials.add(username + "|" + token);
            state.changed = () -> changes++;
        }
        JSONObject last() { return sent.get(sent.size() - 1); }
    }

    private static JSONObject device(String id, String name, boolean online, boolean self) throws Exception {
        return new JSONObject().put("id", id).put("name", name).put("platform", "windows")
                .put("version", "1.7.7").put("online", online).put("self", self);
    }
    private static JSONObject devices(String requestId, JSONObject... items) throws Exception {
        JSONArray list = new JSONArray();
        for (JSONObject item : items) list.put(item);
        return new JSONObject().put("type", "account_devices").put("request_id", requestId).put("status", "success")
                .put("logged_in", true).put("username", "alice").put("device_bound", false).put("devices", list);
    }
    private static JSONObject failure(String type, String requestId, String code) throws Exception {
        return new JSONObject().put("type", type).put("request_id", requestId).put("status", "failed").put("error_code", code);
    }
    private static JSONObject loginSuccess(JSONObject request) throws Exception {
        return new JSONObject().put("type", request.getString("type")).put("request_id", request.getString("request_id"))
                .put("status", "success").put("username", "alice").put("account_token", TOKEN)
                .put("token_expires_at", 1790000000L).put("device_bound", false);
    }
    private static Harness loggedIn() throws Exception {
        Harness h = new Harness();
        h.state.setConnected(true, 0);
        assertTrue(h.state.login("alice", "password123", "", false, "Pixel 8", 0));
        assertTrue(h.state.receive(loginSuccess(h.last()), 1));
        return h;
    }

    @Test public void loginSendsControllerOnlyRequestAndStoresTokenOnSuccess() throws Exception {
        Harness h = new Harness();
        h.state.setConnected(true, 0);
        assertTrue(h.state.login(" alice ", "password123", "", false, "Pixel 8", 10));
        JSONObject request = h.last();
        assertEquals("account_login", request.getString("type"));
        assertEquals("alice", request.getString("username"));
        assertFalse("移动端不能绑定为可被控设备", request.getBoolean("bind_device"));
        assertEquals("android", request.getString("client"));
        assertEquals("Pixel 8", request.getString("device_name"));
        assertTrue(h.state.isBusy());
        assertTrue(h.state.receive(loginSuccess(request), 20));
        assertFalse(h.state.isBusy());
        assertTrue(h.state.isLoggedIn());
        assertEquals("alice", h.state.username());
        assertEquals(AccountState.JOIN_PREFIX + TOKEN, h.state.joinPassword());
        assertEquals("alice|" + TOKEN, h.credentials.get(0));
        // 登录成功后立即拉取设备列表。
        assertEquals("account_devices", h.last().getString("type"));
        assertEquals(TOKEN, h.last().getString("account_token"));
    }

    @Test public void registerUsesRegisterTypeAndValidatesLocally() throws Exception {
        Harness h = new Harness();
        h.state.setConnected(true, 0);
        assertFalse(h.state.login("ab", "password123", "password123", true, "Pixel", 0));
        assertEquals("INVALID_USERNAME", h.state.error());
        assertFalse(h.state.login("alice", "short", "short", true, "Pixel", 0));
        assertEquals("INVALID_PASSWORD", h.state.error());
        assertFalse(h.state.login("alice", "password123", "password124", true, "Pixel", 0));
        assertEquals(AccountState.ERROR_MISMATCH, h.state.error());
        assertTrue(h.sent.isEmpty());
        assertFalse(h.state.isBusy());
        assertTrue(h.state.login("alice", "password123", "password123", true, "Pixel", 0));
        assertEquals("account_register", h.last().getString("type"));
    }

    @Test public void loginWhileSignalingDisconnectedFailsWithoutBusy() throws Exception {
        Harness h = new Harness();
        assertFalse(h.state.login("alice", "password123", "", false, "Pixel", 0));
        assertEquals(AccountState.ERROR_DISCONNECTED, h.state.error());
        assertFalse(h.state.isBusy());
        h.state.setConnected(true, 0);
        h.sendResult = false;
        assertFalse(h.state.login("alice", "password123", "", false, "Pixel", 0));
        assertEquals(AccountState.ERROR_DISCONNECTED, h.state.error());
        assertFalse(h.state.isBusy());
    }

    @Test public void failedLoginKeepsLoggedOutAndReportsCodeAndRetryAfter() throws Exception {
        Harness h = new Harness();
        h.state.setConnected(true, 0);
        h.state.login("alice", "password123", "", false, "Pixel", 0);
        String id = h.last().getString("request_id");
        h.state.receive(failure("account_login", id, "AUTHENTICATION_THROTTLED").put("retry_after", 30), 1);
        assertFalse(h.state.isLoggedIn());
        assertFalse(h.state.isBusy());
        assertEquals("AUTHENTICATION_THROTTLED", h.state.error());
        assertEquals(30, h.state.retryAfter());
        assertTrue(h.credentials.isEmpty());
        assertEquals("", h.state.joinPassword());
    }

    @Test public void malformedTokenInLoginResponseIsRejected() throws Exception {
        Harness h = new Harness();
        h.state.setConnected(true, 0);
        h.state.login("alice", "password123", "", false, "Pixel", 0);
        JSONObject response = loginSuccess(h.last()).put("account_token", "not-a-token");
        h.state.receive(response, 1);
        assertFalse(h.state.isLoggedIn());
        assertEquals("SERVER_ERROR", h.state.error());
        assertTrue(h.credentials.isEmpty());
    }

    @Test public void mismatchedOrStaleResponsesAreIgnored() throws Exception {
        Harness h = new Harness();
        h.state.setConnected(true, 0);
        h.state.login("alice", "password123", "", false, "Pixel", 0);
        JSONObject request = h.last();
        h.state.receive(loginSuccess(request).put("request_id", "other"), 1);
        assertTrue(h.state.isBusy());
        assertFalse(h.state.isLoggedIn());
        // 类型与进行中的请求不符也忽略。
        h.state.receive(loginSuccess(request).put("type", "account_register"), 1);
        assertTrue(h.state.isBusy());
        assertFalse(h.state.receive(new JSONObject().put("type", "presence"), 1));
    }

    @Test public void requestTimesOutAfterFifteenSeconds() throws Exception {
        Harness h = new Harness();
        h.state.setConnected(true, 0);
        h.state.login("alice", "password123", "", false, "Pixel", 1000);
        h.state.maintain(15_999);
        assertTrue(h.state.isBusy());
        h.state.maintain(16_000);
        assertFalse(h.state.isBusy());
        assertEquals(AccountState.ERROR_TIMEOUT, h.state.error());
        // 迟到的响应不应再让账号登录成功。
        h.state.receive(loginSuccess(h.last()), 20_000);
        assertFalse(h.state.isLoggedIn());
        assertTrue(h.credentials.isEmpty());
    }

    @Test public void signalingDropAbortsPendingRequest() throws Exception {
        Harness h = new Harness();
        h.state.setConnected(true, 0);
        h.state.login("alice", "password123", "", false, "Pixel", 0);
        h.state.setConnected(false, 1);
        assertFalse(h.state.isBusy());
        assertEquals(AccountState.ERROR_DISCONNECTED, h.state.error());
    }

    @Test public void asyncSendFailureClearsBusyRequest() throws Exception {
        Harness h = new Harness();
        h.state.setConnected(true, 0);
        h.state.login("alice", "password123", "", false, "Pixel", 0);
        h.state.sendFailed(h.last().getString("request_id"));
        assertFalse(h.state.isBusy());
        assertEquals(AccountState.ERROR_DISCONNECTED, h.state.error());
    }

    @Test public void restoredTokenRefreshesWhenSignalingConnectsAndEveryMinute() throws Exception {
        Harness h = new Harness();
        h.state.restore("alice", TOKEN);
        assertTrue(h.state.isLoggedIn());
        assertTrue(h.sent.isEmpty());
        h.state.setConnected(true, 100);
        assertEquals(1, h.sent.size());
        assertEquals("account_devices", h.last().getString("type"));
        assertEquals(TOKEN, h.last().getString("account_token"));
        h.state.receive(devices(h.last().getString("request_id"), device("123456789", "Office-PC", true, false)), 200);
        assertTrue(h.state.isLoaded());
        h.state.maintain(100 + 59_999);
        assertEquals(1, h.sent.size());
        h.state.maintain(100 + 60_000);
        assertEquals(2, h.sent.size());
        // 上一次请求未回复时不会重复发送。
        h.state.maintain(100 + 61_000);
        assertEquals(2, h.sent.size());
    }

    @Test public void invalidSavedTokenIsIgnored() {
        Harness h = new Harness();
        h.state.restore("alice", "short");
        assertFalse(h.state.isLoggedIn());
        assertEquals("", h.state.joinPassword());
    }

    @Test public void deviceListIsParsedAndIdenticalRefreshDoesNotRedraw() throws Exception {
        Harness h = loggedIn();
        String first = h.last().getString("request_id");
        h.state.receive(devices(first, device("123456789", "Office-PC", true, false), device("987654321", "Home", false, false),
                new JSONObject().put("name", "无效项")), 2);
        assertEquals(2, h.state.devices().size());
        AccountState.Device office = h.state.devices().get(0);
        assertEquals("123456789", office.id);
        assertEquals("Office-PC", office.name);
        assertTrue(office.online);
        assertFalse(h.state.devices().get(1).online);
        h.state.refresh(100);
        int before = h.changes;
        String second = h.last().getString("request_id");
        h.state.receive(devices(second, device("123456789", "Office-PC", true, false), device("987654321", "Home", false, false)), 101);
        assertEquals("列表无变化时不应触发界面重绘", before, h.changes);
        h.state.refresh(200);
        h.state.receive(devices(h.last().getString("request_id"), device("123456789", "Office-PC", false, false)), 201);
        assertTrue(h.changes > before);
        assertEquals(1, h.state.devices().size());
    }

    @Test public void deviceListTimeoutReportsErrorAndRecovers() throws Exception {
        Harness h = new Harness();
        h.state.restore("alice", TOKEN);
        h.state.setConnected(true, 0);
        h.state.maintain(15_000);
        assertEquals(AccountState.ERROR_TIMEOUT, h.state.error());
        assertTrue(h.state.isLoggedIn());
        h.state.refresh(20_000);
        h.state.receive(devices(h.last().getString("request_id")), 20_100);
        assertEquals("", h.state.error());
        assertTrue(h.state.isLoaded());
    }

    @Test public void sessionInvalidSignsOutAndClearsStoredCredential() throws Exception {
        Harness h = loggedIn();
        h.credentials.clear();
        h.state.refresh(10);
        h.state.receive(failure("account_devices", h.last().getString("request_id"), "ACCOUNT_SESSION_INVALID"), 11);
        assertFalse(h.state.isLoggedIn());
        assertEquals("ACCOUNT_SESSION_INVALID", h.state.error());
        assertEquals("", h.state.joinPassword());
        assertTrue(h.state.devices().isEmpty());
        assertEquals("|", h.credentials.get(0));
    }

    @Test public void logoutSendsTokenAndClearsLocalCredentialEvenWithoutResponse() throws Exception {
        Harness h = loggedIn();
        h.credentials.clear();
        h.state.logout();
        JSONObject request = h.sent.get(h.sent.size() - 1);
        assertEquals("account_logout", request.getString("type"));
        assertEquals(TOKEN, request.getString("account_token"));
        assertFalse(request.getBoolean("unbind_device"));
        assertFalse(h.state.isLoggedIn());
        assertEquals("", h.state.joinPassword());
        assertEquals("|", h.credentials.get(0));
        // 退出后到达的旧设备列表响应不会恢复登录状态。
        h.state.receive(devices("list-1"), 5);
        assertFalse(h.state.isLoggedIn());
    }

    @Test public void logoutWhileDisconnectedStillClearsToken() throws Exception {
        Harness h = new Harness();
        h.state.restore("alice", TOKEN);
        h.state.logout();
        assertFalse(h.state.isLoggedIn());
        assertTrue(h.sent.isEmpty());
        assertEquals("|", h.credentials.get(0));
    }

    @Test public void changePasswordValidatesThenReportsNotice() throws Exception {
        Harness h = loggedIn();
        int sentBefore = h.sent.size();
        assertFalse(h.state.changePassword("", "newpassword1", "newpassword1", 5));
        assertFalse(h.state.changePassword("password123", "short", "short", 5));
        assertEquals("INVALID_PASSWORD", h.state.error());
        assertFalse(h.state.changePassword("password123", "newpassword1", "newpassword2", 5));
        assertEquals(AccountState.ERROR_MISMATCH, h.state.error());
        assertEquals(sentBefore, h.sent.size());
        assertTrue(h.state.changePassword("password123", "newpassword1", "newpassword1", 5));
        JSONObject request = h.last();
        assertEquals("account_change_password", request.getString("type"));
        assertEquals("password123", request.getString("old_password"));
        assertEquals(TOKEN, request.getString("account_token"));
        h.state.receive(new JSONObject().put("type", "account_change_password")
                .put("request_id", request.getString("request_id")).put("status", "success"), 6);
        assertEquals(AccountState.NOTICE_PASSWORD_CHANGED, h.state.notice());
        assertTrue("当前令牌在改密后仍然有效", h.state.isLoggedIn());
        assertEquals(AccountState.JOIN_PREFIX + TOKEN, h.state.joinPassword());
    }

    @Test public void changePasswordWrongCurrentPasswordKeepsSession() throws Exception {
        Harness h = loggedIn();
        h.state.changePassword("wrongpassword", "newpassword1", "newpassword1", 5);
        h.state.receive(failure("account_change_password", h.last().getString("request_id"), "AUTHENTICATION_FAILED"), 6);
        assertEquals("AUTHENTICATION_FAILED", h.state.error());
        assertTrue(h.state.isLoggedIn());
    }

    @Test public void removeDeviceRefreshesListAndNotifies() throws Exception {
        Harness h = loggedIn();
        h.state.receive(devices(h.last().getString("request_id"), device("123456789", "Office-PC", true, false)), 2);
        assertTrue(h.state.removeDevice("123456789", 10));
        JSONObject request = h.last();
        assertEquals("account_remove_device", request.getString("type"));
        assertEquals("123456789", request.getString("device_id"));
        assertFalse("请求进行中不能再发起其他操作", h.state.removeDevice("123456789", 11));
        h.state.receive(new JSONObject().put("type", "account_remove_device")
                .put("request_id", request.getString("request_id")).put("status", "success"), 12);
        assertEquals(AccountState.NOTICE_DEVICE_REMOVED, h.state.notice());
        assertEquals("account_devices", h.last().getString("type"));
        h.state.receive(devices(h.last().getString("request_id")), 13);
        assertTrue(h.state.devices().isEmpty());
    }

    @Test public void removeMissingDeviceReportsErrorAndRefreshes() throws Exception {
        Harness h = loggedIn();
        h.state.removeDevice("123456789", 10);
        h.state.receive(failure("account_remove_device", h.last().getString("request_id"), "DEVICE_NOT_FOUND"), 11);
        assertEquals("DEVICE_NOT_FOUND", h.state.error());
        assertEquals("account_devices", h.last().getString("type"));
        assertTrue(h.state.isLoggedIn());
    }

    @Test public void sessionInvalidDuringOperationSignsOut() throws Exception {
        Harness h = loggedIn();
        h.state.removeDevice("123456789", 10);
        h.state.receive(failure("account_remove_device", h.last().getString("request_id"), "ACCOUNT_SESSION_INVALID"), 11);
        assertFalse(h.state.isLoggedIn());
        assertEquals("ACCOUNT_SESSION_INVALID", h.state.error());
        assertEquals("|", h.credentials.get(h.credentials.size() - 1));
    }

    @Test public void restoreResetsPreviousServerState() throws Exception {
        Harness h = loggedIn();
        h.state.restore("", "");
        assertFalse(h.state.isLoggedIn());
        assertEquals("", h.state.joinPassword());
        assertTrue(h.state.devices().isEmpty());
        assertFalse(h.state.isLoaded());
    }

    @Test public void credentialValidationRules() {
        assertTrue(AccountState.validUsername("a.b_c@d-1"));
        assertFalse(AccountState.validUsername("ab"));
        assertFalse(AccountState.validUsername("has space"));
        assertFalse(AccountState.validUsername("a".repeat(33)));
        assertTrue(AccountState.validPassword("12345678"));
        assertFalse(AccountState.validPassword("1234567"));
        assertTrue(AccountState.validPassword("a".repeat(128)));
        assertFalse(AccountState.validPassword("a".repeat(129)));
        // 按 UTF-8 字节计数：3 个汉字为 9 字节。
        assertTrue(AccountState.validPassword("密码密码密"));
        assertFalse(AccountState.validPassword("密码"));
    }
}
