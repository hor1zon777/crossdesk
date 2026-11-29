package cn.crossdesk.mobile;

import android.app.Activity;
import android.content.pm.ActivityInfo;

/** Applies the selected orientation policy for the whole remote session. */
final class RemoteOrientation {
    private final Activity activity;
    private boolean autoLandscape;
    // 用户在操作面板里点“旋转屏幕”后的手动方向；未手动旋转时为 UNSPECIFIED。
    private int manual = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED;

    RemoteOrientation(Activity activity) {
        this.activity = activity;
    }

    void begin(boolean autoLandscape, boolean fullScreenPhone) {
        this.autoLandscape = autoLandscape;
        update(fullScreenPhone);
    }

    boolean autoLandscape() { return autoLandscape; }

    void end() { autoLandscape = false; manual = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED; }

    /** 在横屏与竖屏之间切换，并在后续的配置变化中保持该方向，直到会话结束。 */
    void rotate(boolean fullScreenPhone) {
        boolean landscape = activity.getResources().getConfiguration().orientation
                == android.content.res.Configuration.ORIENTATION_LANDSCAPE;
        manual = landscape ? ActivityInfo.SCREEN_ORIENTATION_SENSOR_PORTRAIT
                : ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE;
        update(fullScreenPhone);
    }

    void update(boolean fullScreenPhone) {
        int orientation = manual != ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED ? manual
            : autoLandscape && fullScreenPhone
            ? ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
            : ActivityInfo.SCREEN_ORIENTATION_FULL_SENSOR;
        if (activity.getRequestedOrientation() != orientation) activity.setRequestedOrientation(orientation);
    }
}
