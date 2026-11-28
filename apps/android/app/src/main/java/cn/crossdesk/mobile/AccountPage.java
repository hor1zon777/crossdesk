package cn.crossdesk.mobile;

import android.text.InputType;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.TextView;
import java.util.function.Consumer;
import static cn.crossdesk.mobile.MobileUi.*;

/** “我的账号”页面：登录/注册、账号设备列表、修改密码、退出登录与移除设备。 */
final class AccountPage {
    private static final int PASSWORD_INPUT = InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD
            | InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS;
    private final MainActivity activity;
    private final MobileUi ui;
    private final AccountState state;
    private final Consumer<AccountState.Device> connect;
    private final Runnable back;
    // 输入框在重绘时保持同一个实例，避免设备列表刷新清掉用户正在输入的内容。
    private EditText username, password, confirm, oldPassword, newPassword, confirmNewPassword;
    private LinearLayout main;
    private boolean registering, changingPassword, wasBusy;
    private String confirmingRemoval = "";

    AccountPage(MainActivity activity, MobileUi ui, AccountState state, Consumer<AccountState.Device> connect, Runnable back) {
        this.activity = activity; this.ui = ui; this.state = state; this.connect = connect; this.back = back;
    }

    void show() {
        LinearLayout content = activity.formPage("account", L10n.tr("我的账号"), back);
        registering = false; changingPassword = false; confirmingRemoval = ""; wasBusy = state.isBusy();
        username = input(L10n.tr("用户名"), InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD
                | InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS);
        password = input(L10n.tr("密码"), PASSWORD_INPUT);
        confirm = input(L10n.tr("确认密码"), PASSWORD_INPUT);
        oldPassword = input(L10n.tr("当前密码"), PASSWORD_INPUT);
        newPassword = input(L10n.tr("新密码"), PASSWORD_INPUT);
        confirmNewPassword = input(L10n.tr("确认新密码"), PASSWORD_INPUT);
        main = ui.column();
        content.addView(main);
        state.clearMessages();
        state.refresh(android.os.SystemClock.elapsedRealtime());
        render();
    }

    /** 离开账号页：丢弃对视图的引用，并清空仍留在输入框里的密码。 */
    void detach() {
        if (main == null) return;
        for (EditText field : new EditText[]{password, confirm, oldPassword, newPassword, confirmNewPassword})
            if (field != null) field.setText("");
        main = null;
    }

    boolean isShowing() { return main != null; }

    /** 状态变化后重绘（仅重建内容区，保留输入框实例）。 */
    void render() {
        if (main == null) return;
        boolean busy = state.isBusy();
        if (wasBusy && !busy && AccountState.NOTICE_PASSWORD_CHANGED.equals(state.notice())) {
            changingPassword = false; clearPasswordFields();
        }
        if (wasBusy && !busy && !state.isLoggedIn()) clearPasswordFields();
        wasBusy = busy;
        if (!confirmingRemoval.isEmpty() && !hasDevice(confirmingRemoval)) confirmingRemoval = "";
        main.removeAllViews();
        if (state.isLoggedIn()) renderAccount(); else renderLogin();
    }

    private void renderLogin() {
        TextView intro = ui.text(L10n.tr("同一账号下的设备可以互相查看并直接控制，无需输入设备 ID 和密码。"), 13, false);
        intro.setTextColor(SECONDARY); intro.setLineSpacing(ui.dp(3), 1); intro.setPadding(ui.dp(16), ui.dp(4), ui.dp(16), ui.dp(4));
        main.addView(intro);
        LinearLayout card = activity.section(main, registering ? L10n.tr("注册账号") : L10n.tr("登录账号"));
        card.setPadding(ui.dp(12), ui.dp(12), ui.dp(12), ui.dp(12));
        password.setHint(registering ? L10n.tr("至少 8 位") : L10n.tr("密码"));
        add(card, username); ui.gap(card, 8);
        add(card, password);
        if (registering) { ui.gap(card, 8); add(card, confirm); }
        boolean busy = state.isBusy();
        if (registering) activity.footer(main, L10n.tr("3–32 位字母、数字或 _ . @ -"));
        message(main);
        ui.gap(main, 12);
        TextView submit = ui.primary(busy ? L10n.tr("请稍候…") : registering ? L10n.tr("注册") : L10n.tr("登录"), this::submit);
        enable(submit, !busy);
        main.addView(submit, ui.size(-1, 48));
        TextView toggle = ui.action(registering ? L10n.tr("已有账号？去登录") : L10n.tr("没有账号？立即注册"), BLUE, () -> {
            registering = !registering; state.clearMessages(); render();
        });
        enable(toggle, !busy);
        main.addView(toggle, ui.size(-1, 48));
    }

    private void submit() {
        if (state.isBusy()) return;
        boolean sent = state.login(username.getText().toString(), password.getText().toString(),
                registering ? confirm.getText().toString() : "", registering, deviceName(),
                android.os.SystemClock.elapsedRealtime());
        // 请求发出后不再保留明文密码；本地校验失败时保留输入以便修改。
        if (sent) { password.setText(""); confirm.setText(""); }
    }

    private void renderAccount() {
        LinearLayout card = activity.section(main, L10n.tr("账号"));
        LinearLayout header = ui.row(); header.setPadding(ui.dp(16), ui.dp(8), ui.dp(8), ui.dp(8));
        LinearLayout names = ui.column();
        TextView name = ui.text(state.username(), 17, true); name.setSingleLine(); name.setEllipsize(android.text.TextUtils.TruncateAt.END);
        names.addView(name); ui.gap(names, 3);
        TextView signedIn = ui.text(L10n.tr("已登录"), 13, false); signedIn.setTextColor(GREEN); names.addView(signedIn);
        header.addView(names, new LinearLayout.LayoutParams(0, -2, 1));
        header.addView(ui.iconButton("refresh", L10n.tr("刷新"), () -> {
            confirmingRemoval = ""; state.refresh(android.os.SystemClock.elapsedRealtime());
        }), ui.size(44, 44));
        card.addView(header);
        ui.divider(card);
        TextView logout = ui.action(L10n.tr("退出登录"), RED, state::logout);
        logout.setGravity(Gravity.START | Gravity.CENTER_VERTICAL); logout.setPadding(ui.dp(16), 0, ui.dp(16), 0);
        card.addView(logout, ui.size(-1, 48));
        if (!changingPassword) message(main);

        LinearLayout list = activity.section(main, L10n.tr("账号下的设备"));
        renderDevices(list);

        ui.gap(main, 20);
        LinearLayout security = activity.section(main, "");
        if (!changingPassword) {
            activity.link(security, L10n.tr("修改密码"), "", () -> { changingPassword = true; state.clearMessages(); render(); });
        } else renderPasswordForm(security);
    }

    private void renderDevices(LinearLayout list) {
        java.util.List<AccountState.Device> devices = state.devices();
        if (devices.isEmpty()) {
            String text = !state.isLoaded() && state.error().isEmpty() ? L10n.tr("请稍候…")
                    : L10n.tr("在其他设备上登录同一账号后，它们会显示在这里。");
            TextView empty = ui.text(text, 14, false);
            empty.setTextColor(SECONDARY); empty.setGravity(Gravity.CENTER); empty.setPadding(ui.dp(16), ui.dp(20), ui.dp(16), ui.dp(20));
            list.addView(empty);
            return;
        }
        boolean first = true;
        for (AccountState.Device device : devices) {
            if (!first) ui.divider(list);
            first = false;
            list.addView(deviceRow(device));
        }
    }

    private View deviceRow(AccountState.Device device) {
        LinearLayout row = ui.column(); row.setPadding(ui.dp(16), ui.dp(12), ui.dp(12), ui.dp(12));
        String title = device.name.isEmpty() ? device.id : device.name;
        LinearLayout top = ui.row();
        TextView name = ui.text(title, 16, true); name.setSingleLine(); name.setEllipsize(android.text.TextUtils.TruncateAt.END);
        top.addView(name, new LinearLayout.LayoutParams(0, -2, 1));
        TextView presence = ui.text(device.online ? L10n.tr("在线") : L10n.tr("离线"), 13, true);
        presence.setTextColor(device.online ? GREEN : SECONDARY); presence.setPadding(ui.dp(8), 0, ui.dp(4), 0);
        top.addView(presence);
        row.addView(top);
        ui.gap(row, 4);
        TextView id = ui.text("ID " + MainActivity.formatId(device.id), 12, false); id.setTextColor(SECONDARY); id.setSingleLine();
        row.addView(id);
        ui.gap(row, 8);
        LinearLayout actions = ui.row(); actions.setGravity(Gravity.CENTER_VERTICAL | Gravity.END);
        if (device.self) {
            TextView self = ui.text(L10n.tr("本机"), 13, false); self.setTextColor(SECONDARY);
            actions.addView(self);
        } else {
            boolean confirming = device.id.equals(confirmingRemoval);
            TextView remove = ui.action(confirming ? L10n.tr("确认移除") : L10n.tr("移除"), RED, () -> removeDevice(device));
            remove.setPadding(ui.dp(12), 0, ui.dp(12), 0);
            enable(remove, !state.isBusy());
            TextView open = ui.primary(L10n.tr("连接"), () -> { confirmingRemoval = ""; connect.accept(device); });
            open.setContentDescription(L10n.tr("连接") + " " + title);
            enable(open, device.online && !state.isBusy());
            actions.addView(remove, ui.size(-2, 44));
            LinearLayout.LayoutParams openSize = ui.size(88, 44); openSize.setMarginStart(ui.dp(8));
            actions.addView(open, openSize);
        }
        row.addView(actions, new LinearLayout.LayoutParams(-1, -2));
        return row;
    }

    /** 两步确认：第一次点击显示“确认移除”，第二次才真正发送请求。 */
    private void removeDevice(AccountState.Device device) {
        if (state.isBusy()) return;
        if (!device.id.equals(confirmingRemoval)) { confirmingRemoval = device.id; render(); return; }
        confirmingRemoval = "";
        state.removeDevice(device.id, android.os.SystemClock.elapsedRealtime());
    }

    private void renderPasswordForm(LinearLayout card) {
        TextView title = ui.text(L10n.tr("修改密码"), 16, true); title.setPadding(ui.dp(16), ui.dp(14), ui.dp(16), ui.dp(8));
        card.addView(title);
        LinearLayout fields = ui.column(); fields.setPadding(ui.dp(12), 0, ui.dp(12), ui.dp(4));
        add(fields, oldPassword); ui.gap(fields, 8);
        newPassword.setHint(L10n.tr("新密码")); add(fields, newPassword); ui.gap(fields, 8);
        add(fields, confirmNewPassword);
        card.addView(fields);
        message(card);
        boolean busy = state.isBusy();
        LinearLayout buttons = ui.row(); buttons.setPadding(ui.dp(12), ui.dp(8), ui.dp(12), ui.dp(12));
        TextView cancel = ui.action(L10n.tr("取消"), BLUE, () -> {
            changingPassword = false; clearPasswordFields(); state.clearMessages(); render();
        });
        enable(cancel, !busy);
        TextView save = ui.primary(busy ? L10n.tr("请稍候…") : L10n.tr("保存"), this::savePassword);
        enable(save, !busy);
        buttons.addView(cancel, new LinearLayout.LayoutParams(0, ui.dp(48), 1));
        LinearLayout.LayoutParams saveSize = new LinearLayout.LayoutParams(0, ui.dp(48), 1); saveSize.setMarginStart(ui.dp(8));
        buttons.addView(save, saveSize);
        card.addView(buttons);
    }

    private void savePassword() {
        if (state.isBusy()) return;
        boolean sent = state.changePassword(oldPassword.getText().toString(), newPassword.getText().toString(),
                confirmNewPassword.getText().toString(), android.os.SystemClock.elapsedRealtime());
        if (sent) clearPasswordFields();
    }

    /** 错误（红）或提示（深色）的单行消息。 */
    private void message(LinearLayout parent) {
        String text = "", notice = state.notice();
        boolean error = false;
        if (!state.error().isEmpty()) { text = errorText(state.error()); error = true; }
        else if (AccountState.NOTICE_PASSWORD_CHANGED.equals(notice)) text = L10n.tr("密码已修改。");
        else if (AccountState.NOTICE_DEVICE_REMOVED.equals(notice)) text = L10n.tr("设备已从账号移除。");
        if (text.isEmpty()) return;
        TextView line = ui.text(text, 13, false);
        line.setTextColor(error ? RED : GREEN); line.setLineSpacing(ui.dp(2), 1); line.setPadding(ui.dp(16), ui.dp(10), ui.dp(16), ui.dp(4));
        line.setContentDescription(text);
        parent.addView(line);
    }

    /** 服务器 error_code 或本地错误码对应的界面文案。 */
    static String errorText(String code) {
        switch (code) {
            case "INVALID_USERNAME": return L10n.tr("用户名须为 3–32 位字母、数字或 _ . @ -。");
            case "INVALID_PASSWORD": return L10n.tr("密码长度须为 8–128 位。");
            case AccountState.ERROR_MISMATCH: return L10n.tr("两次输入的密码不一致。");
            case "ACCOUNT_EXISTS": return L10n.tr("该用户名已被注册。");
            case "AUTHENTICATION_FAILED": return L10n.tr("用户名或密码错误。");
            case "AUTHENTICATION_THROTTLED":
            case "CREDENTIAL_RATE_LIMITED": return L10n.tr("验证尝试过于频繁，请稍后重试。");
            case "CREDENTIAL_SERVICE_BUSY": return L10n.tr("服务器繁忙，请稍后重试。");
            case "REGISTRATION_DISABLED": return L10n.tr("服务器已关闭账号注册。");
            case "DEVICE_LIMIT": return L10n.tr("该账号的设备数量已达上限。");
            case "DEVICE_KEY_REQUIRED": return L10n.tr("当前服务器或设备身份不支持账号功能。");
            case "ACCOUNT_SESSION_INVALID": return L10n.tr("登录已过期，请重新登录。");
            case "DEVICE_NOT_FOUND": return L10n.tr("该设备已不在此账号下。");
            case AccountState.ERROR_TIMEOUT: return L10n.tr("服务器无响应，可能尚不支持账号功能。");
            case AccountState.ERROR_DISCONNECTED: return L10n.tr("未连接到信令服务器。");
            default: return L10n.tr("操作失败，请稍后重试。");
        }
    }

    private boolean hasDevice(String id) {
        for (AccountState.Device device : state.devices()) if (device.id.equals(id)) return true;
        return false;
    }

    private void clearPasswordFields() {
        for (EditText field : new EditText[]{password, confirm, oldPassword, newPassword, confirmNewPassword}) field.setText("");
    }

    private EditText input(String hint, int type) {
        EditText field = activity.field(hint, type);
        field.setImeOptions(field.getImeOptions() | android.view.inputmethod.EditorInfo.IME_FLAG_FORCE_ASCII);
        return field;
    }

    /** 输入框跨重绘复用：先从旧父容器摘下再加入新容器。 */
    private void add(LinearLayout parent, EditText field) {
        if (field.getParent() instanceof ViewGroup) ((ViewGroup) field.getParent()).removeView(field);
        parent.addView(field, ui.size(-1, 48));
    }

    private static void enable(View view, boolean enabled) {
        view.setEnabled(enabled); view.setAlpha(enabled ? 1f : .45f);
    }

    /** 上报给服务器的设备名称：只取设备型号，不含任何账号或密码信息。 */
    private static String deviceName() {
        String model = android.os.Build.MODEL == null ? "" : android.os.Build.MODEL.trim();
        if (model.isEmpty()) model = "Android";
        return model.length() > 64 ? model.substring(0, 64) : model;
    }
}
