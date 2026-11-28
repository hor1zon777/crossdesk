package cn.crossdesk.mobile;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;

/**
 * 账号登录状态机，仅在主线程访问；时间由调用方传入（elapsedRealtime 毫秒），便于单元测试。
 *
 * 账号凭据是服务器签发的会话令牌。连接同账号设备时，密码字段携带 "acct-v1:&lt;令牌&gt;"，
 * 由服务器校验令牌与目标设备的账号是否一致。本类不写日志，也不持久化令牌；
 * 凭据变化通过 {@link #credentials} 通知调用方保存到安全存储。
 */
final class AccountState {
    static final String JOIN_PREFIX = "acct-v1:";
    static final long TIMEOUT_MS = 15_000, REFRESH_INTERVAL_MS = 60_000;
    static final String ERROR_TIMEOUT = "TIMEOUT", ERROR_DISCONNECTED = "SIGNAL_DISCONNECTED",
            ERROR_MISMATCH = "PASSWORD_MISMATCH", NOTICE_PASSWORD_CHANGED = "PASSWORD_CHANGED",
            NOTICE_DEVICE_REMOVED = "DEVICE_REMOVED";

    static final class Device {
        final String id, name, platform;
        final boolean online, self;
        Device(String id, String name, String platform, boolean online, boolean self) {
            this.id = id; this.name = name; this.platform = platform; this.online = online; this.self = self;
        }
        @Override public boolean equals(Object other) {
            if (!(other instanceof Device)) return false;
            Device value = (Device) other;
            return id.equals(value.id) && name.equals(value.name) && platform.equals(value.platform)
                    && online == value.online && self == value.self;
        }
        @Override public int hashCode() { return id.hashCode() * 31 + (online ? 1 : 0); }
    }

    /** 返回 false 表示请求未能发出（信令未连接等）。 */
    interface Sender { boolean send(JSONObject request); }
    /** 凭据变化：令牌为空表示已清除。 */
    interface CredentialListener { void changed(String username, String token); }

    private enum Pending { NONE, LOGIN, CHANGE_PASSWORD, REMOVE_DEVICE }

    Sender sender = request -> false;
    CredentialListener credentials = (username, token) -> { };
    Runnable changed = () -> { };

    private boolean connected, loggedIn, loaded, busy, deviceBound;
    private String username = "", token = "", error = "", notice = "", requestId = "", refreshId = "";
    private String pendingType = "";
    private int retryAfter, sequence;
    private Pending pending = Pending.NONE;
    private long startedAt, refreshStartedAt, lastRefresh;
    private List<Device> devices = Collections.emptyList();

    boolean isLoggedIn() { return loggedIn; }
    boolean isConnected() { return connected; }
    boolean isLoaded() { return loaded; }
    boolean isBusy() { return busy; }
    boolean isDeviceBound() { return deviceBound; }
    String username() { return username; }
    String error() { return error; }
    String notice() { return notice; }
    int retryAfter() { return retryAfter; }
    List<Device> devices() { return devices; }
    /** 连接同账号设备使用的密码字段；未登录时为空。 */
    String joinPassword() { return token.isEmpty() ? "" : JOIN_PREFIX + token; }

    /** 启动或切换服务器后恢复已保存的令牌；随后由设备列表请求向服务器确认。 */
    void restore(String savedUsername, String savedToken) {
        clear();
        if (isToken(savedToken) && !savedUsername.isEmpty()) {
            username = savedUsername; token = savedToken; loggedIn = true;
        }
        changed.run();
    }

    /** 信令连接可用后才能发送账号消息；断开会放弃进行中的请求。 */
    void setConnected(boolean value, long now) {
        if (connected == value) return;
        connected = value;
        if (value) {
            if (loggedIn) requestDevices(now);
        } else {
            refreshId = "";
            if (busy) failBusy(ERROR_DISCONNECTED);
        }
        changed.run();
    }

    /** 手动或打开账号页时刷新设备列表。 */
    void refresh(long now) {
        if (!loggedIn) return;
        if (!connected || !requestDevices(now)) error = ERROR_DISCONNECTED;
        changed.run();
    }

    boolean login(String name, String password, String confirm, boolean registration, String deviceName, long now) {
        if (busy) return false;
        name = name.trim();
        String problem = validateCredentials(name, password, confirm, registration);
        if (problem != null) { fail(problem); return false; }
        if (!connected) { fail(ERROR_DISCONNECTED); return false; }
        // 移动端只是控制端，不作为可被控制的设备绑定到账号。
        JSONObject request = request(registration ? "account_register" : "account_login", nextId(),
                "username", name, "password", password, "bind_device", false,
                "client", "android", "device_name", deviceName);
        return begin(request, Pending.LOGIN, now);
    }

    boolean changePassword(String oldPassword, String newPassword, String confirm, long now) {
        if (busy || !loggedIn) return false;
        String problem = oldPassword.isEmpty() ? "INVALID_PASSWORD"
                : !validPassword(newPassword) ? "INVALID_PASSWORD"
                : !newPassword.equals(confirm) ? ERROR_MISMATCH : null;
        if (problem != null) { fail(problem); return false; }
        if (!connected) { fail(ERROR_DISCONNECTED); return false; }
        return begin(request("account_change_password", nextId(), "account_token", token,
                "old_password", oldPassword, "new_password", newPassword), Pending.CHANGE_PASSWORD, now);
    }

    boolean removeDevice(String deviceId, long now) {
        if (busy || !loggedIn || deviceId.isEmpty()) return false;
        if (!connected) { fail(ERROR_DISCONNECTED); return false; }
        return begin(request("account_remove_device", nextId(), "account_token", token, "device_id", deviceId),
                Pending.REMOVE_DEVICE, now);
    }

    /** 退出登录：无论服务器是否响应，本地令牌立即清除。 */
    void logout() {
        if (!loggedIn && token.isEmpty()) return;
        if (connected && !token.isEmpty()) {
            sender.send(request("account_logout", nextId(), "account_token", token, "unbind_device", false));
        }
        boolean hadCredential = !token.isEmpty() || !username.isEmpty();
        clear();
        if (hadCredential) credentials.changed("", "");
        changed.run();
    }

    void clearMessages() {
        if (error.isEmpty() && notice.isEmpty() && retryAfter == 0) return;
        error = ""; notice = ""; retryAfter = 0;
        changed.run();
    }

    /** 请求已交给信令层但最终未能发出。 */
    void sendFailed(String id) {
        if (id.isEmpty()) return;
        if (id.equals(refreshId)) { refreshId = ""; error = ERROR_DISCONNECTED; changed.run(); }
        else if (busy && id.equals(requestId)) { failBusy(ERROR_DISCONNECTED); changed.run(); }
    }

    /** 每秒调用：处理 15 秒超时，并每 60 秒刷新一次设备列表。 */
    void maintain(long now) {
        if (!connected) return;
        boolean dirty = false;
        // 旧服务器不认识账号消息、不会回复，超时后恢复可操作状态。
        if (busy && now - startedAt >= TIMEOUT_MS) { failBusy(ERROR_TIMEOUT); dirty = true; }
        if (!refreshId.isEmpty() && now - refreshStartedAt >= TIMEOUT_MS) {
            refreshId = ""; error = ERROR_TIMEOUT; dirty = true;
        } else if (loggedIn && refreshId.isEmpty() && !busy && now - lastRefresh >= REFRESH_INTERVAL_MS) {
            if (!requestDevices(now)) { error = ERROR_DISCONNECTED; dirty = true; }
        }
        if (dirty) changed.run();
    }

    /** 处理 account_ 开头的信令响应；返回 true 表示消息属于账号协议。 */
    boolean receive(JSONObject message, long now) {
        String type = message.optString("type");
        if (!type.startsWith("account_")) return false;
        String id = message.optString("request_id");
        boolean success = "success".equals(message.optString("status"));
        String code = message.optString("error_code");
        if ("account_devices".equals(type)) {
            if (refreshId.isEmpty() || !refreshId.equals(id)) return true;
            refreshId = "";
            if (receiveDevices(message, success, code)) changed.run();
            return true;
        }
        if (!busy || !id.equals(requestId) || !pendingType.equals(type)) return true;
        busy = false;
        Pending finished = pending;
        pending = Pending.NONE;
        boolean refreshNeeded = false;
        if (success) {
            error = ""; retryAfter = 0;
            switch (finished) {
                case LOGIN: {
                    String next = message.optString("account_token");
                    if (!isToken(next)) { error = "SERVER_ERROR"; break; }
                    loggedIn = true; token = next; loaded = false; devices = Collections.emptyList();
                    username = message.optString("username", username);
                    deviceBound = message.optBoolean("device_bound", false);
                    credentials.changed(username, token);
                    refreshNeeded = true;
                    break;
                }
                case CHANGE_PASSWORD: notice = NOTICE_PASSWORD_CHANGED; break;
                case REMOVE_DEVICE: notice = NOTICE_DEVICE_REMOVED; refreshNeeded = true; break;
                default: break;
            }
        } else {
            error = code.isEmpty() ? "SERVER_ERROR" : code;
            retryAfter = Math.max(0, message.optInt("retry_after", 0));
            if ("ACCOUNT_SESSION_INVALID".equals(code)) signOut();
            else if ("DEVICE_NOT_FOUND".equals(code)) refreshNeeded = true;
        }
        if (refreshNeeded && loggedIn && !requestDevices(now)) error = error.isEmpty() ? ERROR_DISCONNECTED : error;
        changed.run();
        return true;
    }

    static boolean validUsername(String value) { return value.matches("[A-Za-z0-9_.@-]{3,32}"); }
    static boolean validPassword(String value) {
        int bytes = value.getBytes(StandardCharsets.UTF_8).length;
        return bytes >= 8 && bytes <= 128;
    }
    static boolean isToken(String value) { return value.matches("[0-9a-f]{64}"); }

    private String validateCredentials(String name, String password, String confirm, boolean registration) {
        if (!validUsername(name)) return "INVALID_USERNAME";
        if (password.isEmpty() || registration && !validPassword(password)) return "INVALID_PASSWORD";
        if (registration && !password.equals(confirm)) return ERROR_MISMATCH;
        return null;
    }

    /** 返回 true 表示可见状态发生了变化（周期刷新内容不变时不触发界面重绘）。 */
    private boolean receiveDevices(JSONObject message, boolean success, String code) {
        boolean wasLoaded = loaded, wasLoggedIn = loggedIn, wasBound = deviceBound;
        String wasError = error, wasName = username;
        List<Device> wasDevices = devices;
        if (success) {
            loaded = true;
            if (ERROR_TIMEOUT.equals(error) || ERROR_DISCONNECTED.equals(error)) error = "";
            if (!message.optBoolean("logged_in", false)) {
                // 服务器不认可当前令牌（但未明确报失效）：按失效处理。
                signOut(); error = "ACCOUNT_SESSION_INVALID";
                return true;
            }
            deviceBound = message.optBoolean("device_bound", false);
            username = message.optString("username", username);
            List<Device> next = new ArrayList<>();
            JSONArray list = message.optJSONArray("devices");
            for (int i = 0; list != null && i < list.length(); i++) {
                JSONObject item = list.optJSONObject(i);
                if (item == null || !(item.opt("id") instanceof String) || item.optString("id").isEmpty()) continue;
                next.add(new Device(item.optString("id"), item.optString("name"), item.optString("platform"),
                        item.optBoolean("online", false), item.optBoolean("self", false)));
            }
            devices = Collections.unmodifiableList(next);
        } else if ("ACCOUNT_SESSION_INVALID".equals(code)) {
            // 令牌被撤销、过期、账号被删或密码被改：回到未登录状态。
            signOut(); loaded = true; error = code;
            return true;
        } else {
            error = code.isEmpty() ? "SERVER_ERROR" : code;
        }
        return wasLoaded != loaded || wasLoggedIn != loggedIn || wasBound != deviceBound
                || !wasError.equals(error) || !wasName.equals(username) || !wasDevices.equals(devices);
    }

    private boolean begin(JSONObject request, Pending kind, long now) {
        busy = true; pending = kind; startedAt = now;
        requestId = request.optString("request_id"); pendingType = request.optString("type");
        error = ""; notice = ""; retryAfter = 0;
        if (!sender.send(request)) { failBusy(ERROR_DISCONNECTED); changed.run(); return false; }
        changed.run();
        return true;
    }

    private boolean requestDevices(long now) {
        refreshId = "list-" + (++sequence);
        refreshStartedAt = now; lastRefresh = now;
        if (sender.send(request("account_devices", refreshId, "account_token", token))) return true;
        refreshId = "";
        return false;
    }

    private void failBusy(String code) {
        busy = false; pending = Pending.NONE; error = code; retryAfter = 0;
    }

    private void fail(String code) {
        error = code; notice = ""; retryAfter = 0;
        changed.run();
    }

    /** 令牌失效或主动退出：清除本地登录信息并通知持久化层删除。 */
    private void signOut() {
        boolean hadCredential = !token.isEmpty() || !username.isEmpty();
        loggedIn = false; token = ""; username = ""; deviceBound = false; devices = Collections.emptyList();
        if (hadCredential) credentials.changed("", "");
    }

    private void clear() {
        loggedIn = false; loaded = false; busy = false; deviceBound = false;
        username = ""; token = ""; error = ""; notice = ""; requestId = ""; refreshId = ""; pendingType = "";
        retryAfter = 0; pending = Pending.NONE; devices = Collections.emptyList();
    }

    private String nextId() { return "account-" + (++sequence); }

    private static JSONObject request(String type, String id, Object... values) {
        try {
            JSONObject request = new JSONObject().put("type", type).put("request_id", id);
            for (int i = 0; i + 1 < values.length; i += 2) request.put((String) values[i], values[i + 1]);
            return request;
        } catch (JSONException error) {
            throw new IllegalStateException(error);
        }
    }
}
