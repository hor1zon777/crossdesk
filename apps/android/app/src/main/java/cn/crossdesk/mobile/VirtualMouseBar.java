package cn.crossdesk.mobile;

import android.annotation.SuppressLint;
import android.graphics.Color;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.RectF;
import android.graphics.drawable.GradientDrawable;
import android.view.MotionEvent;
import android.view.View;
import android.view.Gravity;
import android.widget.FrameLayout;
import android.widget.LinearLayout;

/** Touch ownership continues outside the original key bounds. */
@SuppressLint("ViewConstructor")
final class VirtualMouseBar extends LinearLayout {
    static final int WIDTH_DP = 176, HEIGHT_DP = 132;
    final FrameLayout dragHandle;
    private final RemoteMouseInput input;
    private final MobileUi ui;
    private final View[] keys = new View[3];
    private int generation;

    VirtualMouseBar(MobileUi ui, RemoteMouseInput input) {
        super(ui.context); this.ui = ui; this.input = input;
        setOrientation(VERTICAL);
        // 无底座：左右两个圆形深灰鼠标键（对应一侧高亮为品牌蓝）与右侧的竖条滚轮各自悬浮，顶部是拖动把手。
        setMotionEventSplittingEnabled(true);
        dragHandle = new FrameLayout(ui.context);
        dragHandle.setContentDescription(L10n.tr("拖动虚拟鼠标"));
        FrameLayout pill = new FrameLayout(ui.context);
        GradientDrawable pillShape = ui.background(0xCC1E2228, 9);
        pillShape.setStroke(ui.dp(.75f), 0x33FFFFFF);
        pill.setBackground(pillShape);
        View grip = new View(ui.context);
        grip.setBackground(ui.background(0x88FFFFFF, 2));
        pill.addView(grip, new FrameLayout.LayoutParams(ui.dp(24), ui.dp(3), Gravity.CENTER));
        dragHandle.addView(pill, new FrameLayout.LayoutParams(ui.dp(56), ui.dp(18), Gravity.CENTER));
        addView(dragHandle, new LayoutParams(LayoutParams.MATCH_PARENT, ui.dp(20)));
        LinearLayout row = ui.row();
        row.setPadding(ui.dp(8), 0, ui.dp(8), 0);
        row.setMotionEventSplittingEnabled(true);
        addView(row, new LayoutParams(LayoutParams.MATCH_PARENT, ui.dp(112)));
        keys[0] = key(L10n.tr("鼠标左键，按住并拖动，松开结束拖拽"), 0);
        keys[1] = key(L10n.tr("鼠标滚轮，上下滑动，可滑出按键范围"), 1);
        keys[2] = key(L10n.tr("鼠标右键，按住并拖动，松开结束拖拽"), 2);
        // 三个按键都保留不小于 44 × 44 dp 的触控范围：两个圆形键各 52 dp，竖条滚轮 44 × 112 dp。
        row.addView(keys[0], new LayoutParams(ui.dp(52), ui.dp(52)));
        LayoutParams rightKey = new LayoutParams(ui.dp(52), ui.dp(52));
        rightKey.setMarginStart(ui.dp(6));
        row.addView(keys[2], rightKey);
        LayoutParams wheel = new LayoutParams(0, LayoutParams.MATCH_PARENT, 1);
        wheel.setMarginStart(ui.dp(6));
        row.addView(keys[1], wheel);
        input.didCancel = this::resetTouches;
        setContentDescription(L10n.tr("虚拟鼠标"));
    }

    @SuppressLint("ClickableViewAccessibility") // Touch sends real down/up; performClick serves accessibility only.
    private View key(String description, int index) {
        View key = index == 1 ? new WheelKey(ui) : new MouseButton(ui, index == 0);
        key.setContentDescription(description);
        key.setClickable(true); key.setFocusable(true);
        highlight(key, index, false);
        key.setOnClickListener(v -> {
            if (index == 1) { ((WheelKey)key).advance(ui.dp(10)); input.scroll(-1); }
            else { input.virtualButton(index == 0, true); input.virtualButton(index == 0, false); }
        });
        if (index == 1) {
            key.setAccessibilityDelegate(new View.AccessibilityDelegate() {
                @Override public void onInitializeAccessibilityNodeInfo(View host, android.view.accessibility.AccessibilityNodeInfo info) {
                    super.onInitializeAccessibilityNodeInfo(host, info);
                    info.setScrollable(true);
                    info.addAction(android.view.accessibility.AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_FORWARD);
                    info.addAction(android.view.accessibility.AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_BACKWARD);
                }
                @Override public boolean performAccessibilityAction(View host, int action, android.os.Bundle args) {
                    if (action == android.view.accessibility.AccessibilityNodeInfo.ACTION_SCROLL_FORWARD || action == android.view.accessibility.AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD) {
                        int direction = action == android.view.accessibility.AccessibilityNodeInfo.ACTION_SCROLL_FORWARD ? -1 : 1;
                        ((WheelKey)key).advance(-direction * ui.dp(10));
                        input.scroll(direction); return true;
                    }
                    return super.performAccessibilityAction(host, action, args);
                }
            });
        }
        key.setOnTouchListener(new View.OnTouchListener() {
            int pointer = -1, startedGeneration;
            float lastX, lastY, remainder;
            @Override public boolean onTouch(View v, MotionEvent event) {
                int action = event.getActionMasked();
                if (action == MotionEvent.ACTION_DOWN) {
                    pointer = event.getPointerId(0); startedGeneration = generation;
                    lastX = event.getRawX(); lastY = event.getRawY(); remainder = 0;
                    highlight(key, index, true);
                    if (index != 1) input.virtualButton(index == 0, true);
                    return true;
                }
                if (startedGeneration != generation || pointer == -1) return true;
                if (action == MotionEvent.ACTION_MOVE) {
                    int p = event.findPointerIndex(pointer);
                    if (p < 0) return true;
                    // Use screen coordinates even if another finger moves the bar.
                    float x = event.getRawX() + (event.getX(p) - event.getX());
                    float y = event.getRawY() + (event.getY(p) - event.getY());
                    float dx = x - lastX, dy = y - lastY;
                    lastX = x; lastY = y;
                    if (index != 1) { input.drag(dx, dy); return true; }
                    ((WheelKey)key).advance(dy);
                    remainder += dy;
                    float step = ui.dp(10);
                    int ticks = (int)(remainder / step);
                    // Positive protocol wheel values scroll up; finger-down scrolls down.
                    for (int i = 0; i < Math.min(Math.abs(ticks), 32); i++) input.scroll(ticks > 0 ? -1 : 1);
                    remainder -= ticks * step;
                }
                if (action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_CANCEL ||
                    (action == MotionEvent.ACTION_POINTER_UP && event.getPointerId(event.getActionIndex()) == pointer)) {
                    if (index != 1) input.virtualButton(index == 0, false);
                    pointer = -1; remainder = 0; highlight(key, index, false);
                }
                return true;
            }
        });
        return key;
    }
    private void highlight(View key, int index, boolean pressed) {
        key.setPressed(pressed);
        key.invalidate();
    }
    void cancelInput() {
        input.releaseAll();
    }
    private void resetTouches() {
        generation++;
        for (int i=0;i<keys.length;i++) if (keys[i] != null) highlight(keys[i], i, false);
    }
    /** 圆形鼠标键：灰色鼠标轮廓，对应一侧的按键区为蓝色；按下时底色提亮。 */
    private static final class MouseButton extends View {
        private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Path body = new Path();
        private final boolean left;
        private final float density;
        MouseButton(MobileUi ui, boolean left) {
            super(ui.context); this.left = left; density = getResources().getDisplayMetrics().density;
            body.addRoundRect(new RectF(-7, -11, 7, 11), 7, 7, Path.Direction.CW);
        }
        @Override protected void onDraw(Canvas canvas) {
            float cx = getWidth() / 2f, cy = getHeight() / 2f, radius = Math.min(getWidth(), getHeight()) / 2f - 2 * density;
            paint.setStyle(Paint.Style.FILL);
            paint.setColor(isPressed() ? 0xFF4C525B : 0xFF2B2F36);
            canvas.drawCircle(cx, cy, radius, paint);
            canvas.save();
            canvas.translate(cx, cy); canvas.scale(density, density);
            paint.setColor(0xFFBFC4CC); canvas.drawPath(body, paint);
            canvas.save(); canvas.clipPath(body);
            paint.setColor(isPressed() ? 0xFF8AB0FF : MobileUi.BLUE);
            canvas.drawRect(left ? -7 : 0, -11, left ? 0 : 7, -2, paint);
            canvas.restore();
            paint.setColor(0xFF2B2F36); paint.setStyle(Paint.Style.STROKE); paint.setStrokeWidth(1f);
            canvas.drawLine(-7, -2, 7, -2, paint); canvas.drawLine(0, -11, 0, -2, paint);
            canvas.restore();
        }
    }
    /** 滚轮：竖条深色轨道里的浅色滑块，等距横纹随手指循环移动（每 5 dp 一圈），蓝色箭头标示上下滚动。 */
    private static final class WheelKey extends View {
        private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Path clip = new Path(), arrows = new Path();
        private final float density;
        private float phase = 2;
        WheelKey(MobileUi ui) {
            super(ui.context); density = getResources().getDisplayMetrics().density;
            clip.addRoundRect(new RectF(0,0,22,38),7,7,Path.Direction.CW);
        }
        void advance(float distance) {
            phase = (phase + distance / density * .65f) % 5;
            invalidate();
        }
        @Override protected void onDraw(Canvas canvas) {
            float w = Math.min(getWidth(), 30 * density), h = getHeight();
            float left = (getWidth() - w) / 2f, top = 0;
            paint.setStyle(Paint.Style.FILL);
            paint.setColor(isPressed() ? 0xFF4C525B : 0xFF2B2F36);
            canvas.drawRoundRect(left, top, left + w, top + h, w / 2f, w / 2f, paint);
            canvas.save();
            canvas.translate((getWidth() - 22 * density) / 2f, (getHeight() - 38 * density) / 2f);
            canvas.scale(density, density);
            canvas.clipPath(clip);
            paint.setColor(isPressed() ? 0xFFE3E6EA : 0xFFCDD1D7);
            canvas.drawRect(0, 0, 22, 38, paint);
            paint.setColor(0xFFB3B8C0);
            for (int i=-1;i<=8;i++) {
                float y=i*5+phase;
                canvas.drawRect(0,y,22,y+1.2f,paint);
            }
            paint.setColor(MobileUi.BLUE); paint.setStyle(Paint.Style.STROKE); paint.setStrokeWidth(2.4f);
            paint.setStrokeCap(Paint.Cap.ROUND); paint.setStrokeJoin(Paint.Join.ROUND);
            arrows.rewind();
            arrows.moveTo(7.5f, 10f); arrows.lineTo(11f, 6.5f); arrows.lineTo(14.5f, 10f);
            arrows.moveTo(7.5f, 28f); arrows.lineTo(11f, 31.5f); arrows.lineTo(14.5f, 28f);
            canvas.drawPath(arrows, paint);
            paint.setStyle(Paint.Style.FILL); canvas.drawCircle(11, 19, 2.4f, paint);
            canvas.restore();
        }
    }
    @Override protected void onDetachedFromWindow() { cancelInput(); super.onDetachedFromWindow(); }
    @Override public void onWindowFocusChanged(boolean focused) { super.onWindowFocusChanged(focused); if (!focused) cancelInput(); }
}
