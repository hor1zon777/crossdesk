package cn.crossdesk.mobile;

import android.graphics.drawable.GradientDrawable;
import android.view.Gravity;
import android.view.View;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.TextView;
import java.util.function.IntConsumer;

/** 首页底部悬浮的胶囊形 TabBar：半透明白底、细描边、阴影；选中项为浅蓝胶囊高亮。 */
@android.annotation.SuppressLint("ViewConstructor") // 仅由代码构建，不从 XML 加载。
final class HomeTabBar extends LinearLayout {
    static final int MAX_WIDTH_DP = 330, HEIGHT_DP = 64;
    private static final int TEXT = 0xFF4A5565;
    private final MobileUi ui;
    private final View[] dots;
    private final MobileUi.Icon[] icons;
    private final TextView[] labels;
    private final View[] items;

    HomeTabBar(MobileUi ui, String[] titles, String[] iconNames, int selected, IntConsumer changed) {
        super(ui.context);
        this.ui = ui;
        setOrientation(HORIZONTAL);
        setGravity(Gravity.CENTER_VERTICAL);
        setPadding(ui.dp(6), ui.dp(6), ui.dp(6), ui.dp(6));
        GradientDrawable shell = ui.background(0xEBFFFFFF, HEIGHT_DP / 2);
        shell.setStroke(Math.max(1, ui.dp(.75f)), 0xFFD7DEE8);
        setBackground(shell);
        setElevation(ui.dp(10));
        int count = titles.length;
        dots = new View[count];
        icons = new MobileUi.Icon[count];
        labels = new TextView[count];
        items = new View[count];
        for (int i = 0; i < count; i++) {
            final int index = i;
            FrameLayout item = new FrameLayout(ui.context);
            LinearLayout column = ui.column();
            column.setGravity(Gravity.CENTER);
            MobileUi.Icon icon = ui.icon(iconNames[i], TEXT);
            column.addView(icon, ui.size(24, 24));
            TextView label = ui.text(titles[i], 11, false);
            label.setSingleLine();
            label.setAutoSizeTextTypeUniformWithConfiguration(8, 11, 1, android.util.TypedValue.COMPLEX_UNIT_SP);
            label.setGravity(Gravity.CENTER);
            label.setPadding(ui.dp(2), ui.dp(3), ui.dp(2), 0);
            label.setTextColor(TEXT);
            column.addView(label, new LinearLayout.LayoutParams(-1, -2));
            item.addView(column, new FrameLayout.LayoutParams(-1, -1));
            View dot = new View(ui.context);
            dot.setBackground(ui.background(MobileUi.RED, 4));
            dot.setVisibility(GONE);
            dot.setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
            FrameLayout.LayoutParams dotParams = new FrameLayout.LayoutParams(ui.dp(8), ui.dp(8), Gravity.TOP | Gravity.CENTER_HORIZONTAL);
            dotParams.topMargin = ui.dp(5);
            dotParams.setMarginStart(ui.dp(22));
            item.addView(dot, dotParams);
            item.setContentDescription(titles[i]);
            item.setClickable(true);
            item.setFocusable(true);
            item.setOnClickListener(v -> changed.accept(index));
            dots[i] = dot;
            icons[i] = icon;
            labels[i] = label;
            items[i] = item;
            addView(item, new LayoutParams(0, -1, 1));
        }
        select(selected);
    }

    private void select(int selected) {
        for (int i = 0; i < items.length; i++) {
            boolean on = i == selected;
            int color = on ? MobileUi.BLUE : TEXT;
            items[i].setBackground(on ? ui.background(0x2A3A7BFC, 26) : null);
            items[i].setSelected(on);
            icons[i].setColor(color);
            labels[i].setTextColor(color);
            if (on) labels[i].setTypeface(null, android.graphics.Typeface.BOLD);
            else labels[i].setTypeface(null, android.graphics.Typeface.NORMAL);
        }
    }

    /** 在指定 tab 图标右上角显示或隐藏红点（未读公告、有新版本）。 */
    void setDot(int index, boolean visible) {
        if (index >= 0 && index < dots.length) dots[index].setVisibility(visible ? VISIBLE : GONE);
    }

    /** 宽度不超过 330 dp，窄屏时左右各留 20 dp。 */
    @Override protected void onMeasure(int widthSpec, int heightSpec) {
        int limit = Math.min(ui.dp(MAX_WIDTH_DP), Math.max(0, MeasureSpec.getSize(widthSpec) - ui.dp(40)));
        super.onMeasure(MeasureSpec.makeMeasureSpec(limit, MeasureSpec.EXACTLY), heightSpec);
    }
}
