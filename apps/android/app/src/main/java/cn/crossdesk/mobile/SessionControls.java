package cn.crossdesk.mobile;

import android.content.Context;
import android.content.res.ColorStateList;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.graphics.drawable.RippleDrawable;
import android.view.*;
import android.widget.*;
import java.util.function.IntConsumer;
import static cn.crossdesk.mobile.MobileUi.*;

/**
 * 远程会话的覆盖层：左上角统计信息、底部黑色工具栏（键盘、虚拟鼠标、画面设置、更多操作）、
 * 深色半透明的“更多操作”底部面板、顶部提示条，以及停靠在底部的远程键盘。
 * 触摸默认穿透到下方的远程画面，只有控件本身消费事件。
 */
@android.annotation.SuppressLint("ViewConstructor")
final class SessionControls extends FrameLayout {
    interface Actions {
        void disconnect(); void display(); void clipboard(); void key(int code);
        void chord(int code,int[] modifiers); void shortcut(int code); void text(String value); void mute(); void mouse();
        default boolean textEdit(int deletions,String value){return false;}
        void videoSettings(int field,int value);
        default void displayResolution(RemoteDisplayResolutions.Mode mode) { }
        void sendFile(); void saveFile(); void secureAttention();
        default void togglePrivacy() { }
    }
    // 底部面板使用的深色调色板（面板、功能块、卡片、文字、警告色）。
    private static final int PANEL_TOP=0xF2383D46, PANEL_BOTTOM=0xF2262A31, TILE=0xFF4A4E55, CARD=0xFF42464E,
            P_INK=0xFFF2F4F7, P_SECONDARY=0xFF9AA1AD, P_DIVIDER=0x26FFFFFF, WARNING=0xFFFF8A00,
            P_GREEN=0xFF4CD27A, P_BLUE=0xFF7BA6FF, TOOL_INK=0xFFD9DEE5;
    private static final int SHEET_MAX_WIDTH_DP=560;
    private final MobileUi ui;
    private final Actions actions;
    private final LinearLayout waiting;
    private final TextView stats;
    private View shield;
    private LinearLayout menu;
    private final RemoteKeyboard keyboard;
    private final IntConsumer keyboardInsetChanged, toolbarInsetChanged;
    private VirtualMouseBar mouseBar;
    private float mouseX = Float.NaN, mouseY = Float.NaN;
    private boolean mouseVisible = true, pictureInPicture;
    private BoundedScrollView menuScroll;
    private final LinearLayout toolbar;
    private final ToolButton keyboardTool, mouseTool, videoTool, menuTool;
    private boolean landscape;
    private Boolean appliedLandscape;
    private int toolbarInset;
    private View notice;
    private Runnable noticeDismiss;
    private final ViewTreeObserver.OnGlobalLayoutListener legacyKeyboardLayout=this::legacyKeyboardLayout;
    private void legacyKeyboardLayout(){
        if(android.os.Build.VERSION.SDK_INT>=30)return;
        android.graphics.Rect visible=new android.graphics.Rect();getWindowVisibleDisplayFrame(visible);
        int height=Math.max(0,getRootView().getHeight()-visible.bottom);
        keyboardInsets(height,height>ui.dp(80),0);
    }
    private TextView videoFeedback,resolutionButton,resolutionFeedback;
    private RemoteDisplayResolutions resolutions=new RemoteDisplayResolutions();
    private int resolutionDisplay;
    private android.app.AlertDialog resolutionDialog;
    private RemotePrivacyScreen privacy=new RemotePrivacyScreen();
    private SwitchRow privacyRow, mouseRow;
    private View privacyWarning;
    private TextView privacyFeedback;
    private TextView transferLabel,saveFileButton;
    private String transferStatus="";
    private boolean hasReceivedFile;
    private String menuPage="controls";
    private RemoteNetworkStatistics.Snapshot network=new RemoteNetworkStatistics().snapshot(0);
    private RemoteVideoSettings settings=new RemoteVideoSettings(1);
    private final java.util.List<SettingRow> settingRows=new java.util.ArrayList<>();
    private TextView[][] trafficCells;
    private LinearLayout[] trafficRows;
    private static final int CONNECTION_MODE = 4, LOCAL_ENDPOINT = 5, REMOTE_ENDPOINT = 6, ENCRYPTION = 7;
    private TextView[] networkDetails;
    private TextView infoValue, soundCaption;
    private MobileUi.Icon soundIcon;
    private View soundTile;
    private SegmentedControl mouseSegment;
    private boolean endpointsExpanded;
    private View encryptionLock,encryptionOpen;
    private boolean muted,relative=true,secureAttentionVisible;

    SessionControls(Context context,MobileUi ui,IntConsumer keyboardInsetChanged,IntConsumer toolbarInsetChanged,Actions actions){
        super(context);this.ui=ui;this.actions=actions;
        this.keyboardInsetChanged = keyboardInsetChanged;
        this.toolbarInsetChanged = toolbarInsetChanged;
        keyboard=new RemoteKeyboard(context,ui,actions,()->{requestLayout();positionMouse();});
        addView(keyboard,new LayoutParams(-1,ui.dp(44),Gravity.BOTTOM));
        // 左上角的等宽统计信息，不接收触摸。
        stats=new TextView(context);stats.setTypeface(Typeface.MONOSPACE);stats.setTextSize(11);stats.setTextColor(0xD9FFFFFF);
        stats.setShadowLayer(ui.dp(2),0,ui.dp(1),0xFF000000);stats.setLineSpacing(0,1.08f);stats.setPadding(ui.dp(16),ui.dp(12),ui.dp(16),0);
        stats.setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
        addView(stats,new LayoutParams(-2,-2,Gravity.TOP|Gravity.START));
        // This container must remain transparent to remote touch outside its controls.
        waiting=ui.column();waiting.setMinimumWidth(ui.dp(200));waiting.setGravity(Gravity.CENTER);waiting.setPadding(ui.dp(20),ui.dp(20),ui.dp(20),ui.dp(20));waiting.setBackground(ui.background(0xB0202024,14));
        ProgressBar progress=new ProgressBar(context);progress.setIndeterminateTintList(ColorStateList.valueOf(Color.WHITE));waiting.addView(progress,ui.size(28,28));ui.gap(waiting,12);TextView message=ui.text(L10n.tr("等待远端画面…"),14,false);message.setTextColor(Color.WHITE);message.setGravity(Gravity.CENTER);waiting.addView(message);addView(waiting,new LayoutParams(-2,-2,Gravity.CENTER));
        // 底部黑色工具栏：4 个“图标 + 文字”项。
        toolbar=ui.row();toolbar.setBackgroundColor(Color.BLACK);toolbar.setClickable(true);
        keyboardTool=new ToolButton("keyboard",L10n.tr("键盘"),()->{closeMenu();toggleKeyboard();});
        mouseTool=new ToolButton("mouse",L10n.tr("收起鼠标"),this::toggleMouse);
        videoTool=new ToolButton("sliders",L10n.tr("画面设置"),()->toggleMenu("video"));
        menuTool=new ToolButton("toggles",L10n.tr("更多操作"),()->toggleMenu("controls"));
        for(ToolButton tool:new ToolButton[]{keyboardTool,mouseTool,videoTool,menuTool})toolbar.addView(tool,new LinearLayout.LayoutParams(0,-1,1));
        addView(toolbar,new LayoutParams(-1,ui.dp(64),Gravity.BOTTOM));
        closeMenu();
        landscape=context.getResources().getConfiguration().orientation==android.content.res.Configuration.ORIENTATION_LANDSCAPE;
        applyToolbar();renderStats();
    }
    void setRelative(boolean value){relative=value;renderMouseMode();}
    void setHostPlatform(String platform){
        keyboard.setPlatform(platform);
        boolean visible="windows".equals(platform);
        if(secureAttentionVisible==visible)return;
        secureAttentionVisible=visible;
        if(menu!=null&&menuPage.equals("controls"))openMenu("controls");
    }
    void attachMouseBar(FrameLayout safeArea, int controlsIndex, VirtualMouseBar bar) {
        mouseBar=bar;
        // Keep the bar above the video for split touch, and below the toolbar and menu.
        safeArea.addView(bar,controlsIndex,new FrameLayout.LayoutParams(ui.dp(VirtualMouseBar.WIDTH_DP),ui.dp(VirtualMouseBar.HEIGHT_DP),Gravity.TOP|Gravity.LEFT));
        drag(bar.dragHandle,bar);
        bar.setVisibility(GONE);
    }
    void cancelMouseInput(){if(mouseBar!=null)mouseBar.cancelInput();}
    void setPictureInPicture(boolean value){
        pictureInPicture=value;
        if(value){cancelMouseInput();closeMenu();closeKeyboard();dismissNotice();}
        setVisibility(value?GONE:VISIBLE);applyToolbar();positionMouse();
    }
    private void toggleMouse(){cancelMouseInput();mouseVisible=!mouseVisible;positionMouse();renderMouseToggle();}
    private void renderMouseToggle(){
        mouseTool.set("mouse",mouseVisible?L10n.tr("收起鼠标"):L10n.tr("虚拟鼠标"));
        if(mouseRow!=null)mouseRow.render(mouseVisible);
    }
    private void renderMouseMode(){
        if(mouseSegment!=null)mouseSegment.setSelection(relative?0:1);
    }
    private void positionMouse(){
        if(mouseBar==null)return;
        boolean visible=!pictureInPicture&&mouseVisible&&waiting.getVisibility()==GONE;
        if(!visible){if(mouseBar.getVisibility()==VISIBLE)cancelMouseInput();mouseBar.setVisibility(GONE);return;}
        float width=ui.dp(VirtualMouseBar.WIDTH_DP),height=ui.dp(VirtualMouseBar.HEIGHT_DP),gap=ui.dp(6),margin=ui.dp(8);
        float bottom=getHeight()-toolbarInset;
        float x = Float.isNaN(mouseX) ? getWidth() - width - ui.dp(16) : mouseX;
        float y = Float.isNaN(mouseY) ? bottom - height - ui.dp(24) : mouseY;
        float maxY = bottom - height - margin;
        if (keyboard.isOpen() && keyboard.getHeight() > 0)
            maxY = Math.min(maxY, keyboard.getY() - height - gap);
        mouseBar.setTranslationX(bound(x,margin,getWidth()-width-margin));
        mouseBar.setTranslationY(bound(y,margin,maxY));
        mouseBar.setVisibility(VISIBLE);
    }
    void setMuted(boolean value){muted=value;renderSound();}
    private void renderSound(){
        if(soundTile==null)return;
        soundIcon.setName(muted?"audio_off":"audio");soundCaption.setText(muted?L10n.tr("静音"):L10n.tr("声音"));
        soundTile.setBackground(ui.background(muted?TILE:BLUE,16));soundTile.setContentDescription(soundCaption.getText());
    }
    void videoSize(int width,int height){waiting.setVisibility(GONE);positionMouse();}
    void resetVideoStatistics(){statistics(new RemoteNetworkStatistics.Snapshot(network.report,0,0,0,Double.NaN,network.rtt,network.remoteEncoder,network.localDecoder));}
    void statistics(RemoteNetworkStatistics.Snapshot value){network=value;renderStats();renderInfo();renderNetwork();}
    void videoSettings(RemoteVideoSettings value){settings=value;renderVideoSettings();}
    void displayResolutions(RemoteDisplayResolutions value,int display){resolutions=value;resolutionDisplay=display;renderResolutions();}
    void privacyScreen(RemotePrivacyScreen value){privacy=value;renderPrivacy();}
    void fileStatus(String status,boolean received){transferStatus=status;hasReceivedFile=received;renderFileStatus();}
    private void renderFileStatus(){
        if(transferLabel!=null){transferLabel.setText(transferStatus);transferLabel.setVisibility(transferStatus.isEmpty()?GONE:VISIBLE);}
        if(saveFileButton!=null)saveFileButton.setVisibility(hasReceivedFile?VISIBLE:GONE);
    }

    // ---- 统计信息与提示条 ----
    private void renderStats(){
        RemoteNetworkStatistics.Traffic total=network.report==null?null:network.report.traffic[3];
        String mode=network.mode(),fps=network.fps+" fps",rate=RemoteNetworkStatistics.bitrate(total==null?-1:total.inbound),
                rtt=RemoteNetworkStatistics.latency(network.rtt),frame=L10n.tr("画面延时")+" "+RemoteNetworkStatistics.latency(network.latency),
                loss=L10n.tr("丢包率")+" "+RemoteNetworkStatistics.loss(total==null?Double.NaN:total.loss);
        stats.setText(landscape?mode+" · "+fps+" · "+rate+"\n"+rtt+" · "+frame+" · "+loss
                :mode+"\n"+fps+"\n"+rate+"\n"+rtt+"\n"+frame+"\n"+loss+"\n"+network.resolution());
    }
    /** 顶部深色半透明胶囊提示，带细描边和关闭按钮，几秒后自动消失。 */
    void notice(String text){
        dismissNotice();
        LinearLayout capsule=ui.row();capsule.setPadding(ui.dp(18),ui.dp(6),ui.dp(6),ui.dp(6));
        GradientDrawable shape=ui.background(0xE6202328,24);shape.setStroke(Math.max(1,ui.dp(1)),0x44FFFFFF);capsule.setBackground(shape);
        TextView message=ui.text(text,14,false);message.setTextColor(Color.WHITE);message.setMaxLines(3);message.setLineSpacing(0,1.1f);message.setMaxWidth(ui.dp(420));
        capsule.addView(message,new LinearLayout.LayoutParams(-2,-2));
        FrameLayout close=new FrameLayout(getContext());close.setContentDescription(L10n.tr("关闭"));close.setClickable(true);close.setFocusable(true);
        close.addView(ui.icon("close",0xCCFFFFFF),new FrameLayout.LayoutParams(ui.dp(16),ui.dp(16),Gravity.CENTER));
        close.setOnClickListener(v->dismissNotice());
        LinearLayout.LayoutParams closeSize=ui.size(40,40);closeSize.setMarginStart(ui.dp(6));capsule.addView(close,closeSize);
        capsule.setAccessibilityLiveRegion(ACCESSIBILITY_LIVE_REGION_POLITE);
        LayoutParams position=new LayoutParams(-2,-2,Gravity.TOP|Gravity.CENTER_HORIZONTAL);
        position.topMargin=ui.dp(landscape?56:150);position.setMarginStart(ui.dp(16));position.setMarginEnd(ui.dp(16));
        addView(capsule,position);notice=capsule;
        Runnable dismiss=this::dismissNotice;noticeDismiss=dismiss;postDelayed(dismiss,3500);
    }
    private void dismissNotice(){
        if(noticeDismiss!=null){removeCallbacks(noticeDismiss);noticeDismiss=null;}
        if(notice!=null){removeView(notice);notice=null;}
    }

    // ---- 底部工具栏 ----
    private final class ToolButton extends LinearLayout {
        private final MobileUi.Icon icon;
        private final TextView label;
        private String title;
        ToolButton(String iconName,String title,Runnable click){
            super(SessionControls.this.getContext());this.title=title;
            setGravity(Gravity.CENTER);
            icon=ui.icon(iconName,TOOL_INK);addView(icon);
            label=ui.text(title,11,false);label.setTextColor(TOOL_INK);label.setSingleLine();label.setGravity(Gravity.CENTER);
            label.setAutoSizeTextTypeUniformWithConfiguration(8,12,1,android.util.TypedValue.COMPLEX_UNIT_SP);
            addView(label);
            setClickable(true);setFocusable(true);setContentDescription(title);setOnClickListener(v->click.run());
            setBackground(new RippleDrawable(ColorStateList.valueOf(0x33FFFFFF),null,ui.background(Color.WHITE,12)));
            compact(false);
        }
        /** 竖屏：图标在上、文字在下；横屏：图标与文字并排，工具栏更矮。 */
        void compact(boolean horizontal){
            setOrientation(horizontal?HORIZONTAL:VERTICAL);
            LinearLayout.LayoutParams iconSize=ui.size(horizontal?22:24,horizontal?22:24);icon.setLayoutParams(iconSize);
            LinearLayout.LayoutParams labelSize=new LinearLayout.LayoutParams(horizontal?ui.dp(72):-1,-2);
            if(horizontal)labelSize.setMarginStart(ui.dp(6));else labelSize.topMargin=ui.dp(4);
            label.setLayoutParams(labelSize);
        }
        void set(String iconName,String text){icon.setName(iconName);if(!title.equals(text)){title=text;label.setText(text);setContentDescription(text);}}
        void setActive(boolean active){icon.setColor(active?P_BLUE:TOOL_INK);label.setTextColor(active?P_BLUE:TOOL_INK);}
    }
    private int toolbarHeight(){return pictureInPicture?0:ui.dp(landscape?48:64);}
    private void applyToolbar(){
        if(getWidth()>0&&getHeight()>0)landscape=getWidth()>getHeight();
        if(appliedLandscape==null||appliedLandscape!=landscape){
            appliedLandscape=landscape;
            for(int i=0;i<toolbar.getChildCount();i++)((ToolButton)toolbar.getChildAt(i)).compact(landscape);
        }
        int height=toolbarHeight();
        LayoutParams params=(LayoutParams)toolbar.getLayoutParams();
        if(params.height!=height){params.height=height;toolbar.setLayoutParams(params);}
        toolbar.setVisibility(height==0?GONE:VISIBLE);
        renderStats();
        if(height!=toolbarInset){toolbarInset=height;toolbarInsetChanged.accept(height);requestLayout();}
    }
    private void renderTools(){
        menuTool.setActive(menu!=null&&menuPage.equals("controls"));videoTool.setActive(menu!=null&&menuPage.equals("video"));
        menuTool.setContentDescription(menu==null?L10n.tr("展开远程控制菜单"):L10n.tr("收起远程控制菜单"));
    }

    // ---- “更多操作”底部面板 ----
    private void toggleMenu(String page){
        if(menu!=null&&menuPage.equals(page))closeMenu();else openMenu(page);
    }
    private void closeMenu(){
        if(resolutionDialog!=null){resolutionDialog.dismiss();resolutionDialog=null;}
        resolutionButton=resolutionFeedback=null;
        if(menu!=null){removeView(menu);menu=null;menuScroll=null;}
        if(shield!=null){removeView(shield);shield=null;}
        videoFeedback=transferLabel=saveFileButton=null;
        privacyFeedback=null;privacyWarning=null;privacyRow=null;mouseRow=null;mouseSegment=null;
        soundTile=null;soundIcon=null;soundCaption=null;infoValue=null;
        trafficCells=null;trafficRows=null;networkDetails=null;encryptionLock=encryptionOpen=null;settingRows.clear();
        renderTools();
    }
    private TextView label(String value,int size,int color){TextView v=ui.text(value,size,false);v.setTextColor(color);return v;}
    private void sectionTitle(LinearLayout body,String value){
        TextView title=label(value,13,P_SECONDARY);title.setPadding(ui.dp(4),ui.dp(16),0,ui.dp(8));body.addView(title);
    }
    private LinearLayout card(LinearLayout body){
        LinearLayout card=ui.column();card.setBackground(ui.background(CARD,14));body.addView(card,new LinearLayout.LayoutParams(-1,-2));return card;
    }
    private void divider(LinearLayout parent,int startDp){
        View line=new View(getContext());line.setBackgroundColor(P_DIVIDER);
        LinearLayout.LayoutParams p=new LinearLayout.LayoutParams(-1,Math.max(1,ui.dp(.5f)));p.setMarginStart(ui.dp(startDp));parent.addView(line,p);
    }
    private void openMenu(String page){
        cancelMouseInput();
        closeMenu();menuPage=page;closeKeyboard();
        shield=new View(getContext()) {
            @Override public boolean dispatchTouchEvent(MotionEvent event) {
                // Let touches starting on the exposed bar reach its own buttons.
                if (event.getActionMasked() == MotionEvent.ACTION_DOWN && mouseBar != null && mouseBar.isShown()) {
                    float x = event.getX() - mouseBar.getTranslationX();
                    float y = event.getY() - mouseBar.getTranslationY();
                    if (x >= 0 && y >= 0 && x < mouseBar.getWidth() && y < mouseBar.getHeight()) return false;
                }
                return super.dispatchTouchEvent(event);
            }
        };
        shield.setOnClickListener(v->closeMenu());
        LayoutParams shieldParams=new LayoutParams(-1,-1);shieldParams.bottomMargin=toolbarInset;addView(shield,shieldParams);
        menu=ui.column();
        float corner=ui.dp(22);
        GradientDrawable sheet=new GradientDrawable(GradientDrawable.Orientation.TOP_BOTTOM,new int[]{PANEL_TOP,PANEL_BOTTOM});
        sheet.setCornerRadii(new float[]{corner,corner,corner,corner,0,0,0,0});menu.setBackground(sheet);
        menu.setClickable(true);
        menu.setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
        if(page.equals("controls")){
            FrameLayout grabber=new FrameLayout(getContext());grabber.setContentDescription(L10n.tr("关闭控制栏"));grabber.setClickable(true);grabber.setFocusable(true);
            View handle=new View(getContext());handle.setBackground(ui.background(0x55FFFFFF,2));grabber.addView(handle,new FrameLayout.LayoutParams(ui.dp(36),ui.dp(4),Gravity.CENTER));
            grabber.setOnClickListener(v->closeMenu());
            menu.addView(grabber,new LinearLayout.LayoutParams(-1,ui.dp(24)));
        }else{
            LinearLayout header=ui.row();header.setPadding(ui.dp(8),ui.dp(4),ui.dp(16),0);
            FrameLayout back=new FrameLayout(getContext());back.setContentDescription(L10n.tr("返回控制栏"));back.setClickable(true);back.setFocusable(true);
            back.addView(ui.icon("back",P_INK),new FrameLayout.LayoutParams(ui.dp(22),ui.dp(22),Gravity.CENTER));back.setOnClickListener(v->openMenu("controls"));
            header.addView(back,ui.size(44,44));
            TextView title=ui.text(page.equals("video")?L10n.tr("画面设置"):L10n.tr("网络状态"),17,true);title.setTextColor(P_INK);
            header.addView(title,new LinearLayout.LayoutParams(0,-2,1));menu.addView(header);
        }
        BoundedScrollView scroll=new BoundedScrollView(getContext());menuScroll=scroll;
        menu.addView(scroll,new LinearLayout.LayoutParams(-1,-2));
        LinearLayout body=ui.column();body.setClipToPadding(false);body.setPadding(ui.dp(16),page.equals("controls")?0:ui.dp(8),ui.dp(16),ui.dp(18));scroll.addView(body);
        if(page.equals("network")){
            // Reserve the scrollbar's width plus a gap before right-aligned statistics.
            scroll.setScrollBarStyle(View.SCROLLBARS_OUTSIDE_INSET);body.setPadding(ui.dp(16),ui.dp(8),ui.dp(22),ui.dp(18));
        }
        if(page.equals("controls")){
            controlsPage(body);
        }else if(page.equals("network")){
            networkPage(body);
        }else{
            videoFeedback=label("",12,P_SECONDARY);videoFeedback.setPadding(0,0,0,ui.dp(9));body.addView(videoFeedback);
            TextView resolutionTitle=label(L10n.tr("被控端分辨率"),13,P_SECONDARY);body.addView(resolutionTitle);ui.gap(body,6);
            resolutionButton=ui.action("",P_INK,this::chooseResolution);resolutionButton.setTextSize(14);resolutionButton.setBackground(ui.background(TILE,12));body.addView(resolutionButton,ui.size(-1,44));
            resolutionFeedback=label("",12,P_SECONDARY);resolutionFeedback.setAccessibilityLiveRegion(ACCESSIBILITY_LIVE_REGION_POLITE);body.addView(resolutionFeedback);ui.gap(body,14);renderResolutions();
            settingRows.add(new SettingRow(body,0,L10n.tr("画面质量"),new String[]{L10n.tr("低"),L10n.tr("中"),L10n.tr("高")},new int[]{0,1,2}));ui.gap(body,14);
            settingRows.add(new SettingRow(body,1,L10n.tr("画面采集帧率"),new String[]{"30 fps","60 fps"},new int[]{30,60}));ui.gap(body,14);
            settingRows.add(new SettingRow(body,2,L10n.tr("画面偏好"),RemoteVideoSettings.preferences(),new int[]{0,1,2}));renderVideoSettings();
        }
        addView(menu,new LayoutParams(-1,-2,Gravity.BOTTOM|Gravity.CENTER_HORIZONTAL));
        // 横竖屏切换或内容变化后重新量取，并把提示条保持在面板之上。
        if(notice!=null)notice.bringToFront();
        renderTools();
    }
    private void controlsPage(LinearLayout body){
        // 1. 顶部信息行：左侧图标 + 文字，右侧数值（连接方式与延时），点按进入网络状态。
        LinearLayout info=ui.row();info.setMinimumHeight(ui.dp(44));info.setClickable(true);info.setFocusable(true);
        info.setContentDescription(L10n.tr("网络状态"));info.setOnClickListener(v->openMenu("network"));
        info.addView(ui.icon("traffic",P_SECONDARY),ui.size(22,22));
        TextView infoLabel=label(L10n.tr("网络状态"),15,P_SECONDARY);LinearLayout.LayoutParams infoLabelSize=new LinearLayout.LayoutParams(0,-2,1);infoLabelSize.setMarginStart(ui.dp(10));info.addView(infoLabel,infoLabelSize);
        infoValue=label("",15,P_SECONDARY);infoValue.setSingleLine();infoValue.setEllipsize(android.text.TextUtils.TruncateAt.END);infoValue.setFontFeatureSettings("tnum");info.addView(infoValue);
        body.addView(info);renderInfo();
        // 2. 隐私屏需要关注时显示橙色警告行。
        LinearLayout warning=ui.row();warning.setMinimumHeight(ui.dp(40));privacyWarning=warning;warning.setVisibility(GONE);
        warning.addView(ui.icon("shield",WARNING),ui.size(22,22));
        privacyFeedback=label("",15,WARNING);privacyFeedback.setAccessibilityLiveRegion(ACCESSIBILITY_LIVE_REGION_POLITE);
        LinearLayout.LayoutParams warningSize=new LinearLayout.LayoutParams(0,-2,1);warningSize.setMarginStart(ui.dp(10));warning.addView(privacyFeedback,warningSize);
        body.addView(warning);
        // 3. 横向可滚动的方形功能块。
        HorizontalScrollView scroller=new HorizontalScrollView(getContext());scroller.setHorizontalScrollBarEnabled(false);scroller.setOverScrollMode(OVER_SCROLL_NEVER);
        scroller.setClipToPadding(false);scroller.setPadding(ui.dp(16),0,ui.dp(16),0);
        LinearLayout tiles=ui.row();scroller.addView(tiles);
        addTile(tiles,"exit",L10n.tr("断开连接"),false,0xFFFF7A70,()->{closeMenu();closeKeyboard();actions.disconnect();});
        soundTile=addTile(tiles,"audio",L10n.tr("声音"),!muted,P_INK,actions::mute);
        soundIcon=(MobileUi.Icon)((LinearLayout)soundTile).getChildAt(0);soundCaption=(TextView)((LinearLayout)soundTile).getChildAt(2);renderSound();
        addTile(tiles,"folder",L10n.tr("发送文件"),false,P_INK,actions::sendFile);
        addTile(tiles,"clipboard",L10n.tr("剪贴板"),false,P_INK,actions::clipboard);
        if(secureAttentionVisible)addTile(tiles,"lock","Ctrl+Alt+Del",false,P_INK,actions::secureAttention);
        LinearLayout.LayoutParams scrollerSize=new LinearLayout.LayoutParams(-1,-2);scrollerSize.setMargins(-ui.dp(16),ui.dp(6),-ui.dp(16),0);body.addView(scroller,scrollerSize);
        // 4. 鼠标控制：分段控件 + 虚拟鼠标开关，放在同一张圆角卡片里。
        sectionTitle(body,L10n.tr("鼠标控制"));
        LinearLayout mouse=card(body);mouse.setPadding(ui.dp(8),ui.dp(8),ui.dp(8),ui.dp(2));
        mouseSegment=new SegmentedControl(ui,new String[]{L10n.tr("相对位置"),L10n.tr("绝对位置")},relative?0:1,true,true,index->{if((index==0)!=relative)actions.mouse();});
        mouse.addView(mouseSegment,new LinearLayout.LayoutParams(-1,-2));
        mouseRow=new SwitchRow("mouse",L10n.tr("虚拟鼠标"),this::toggleMouse);mouseRow.render(mouseVisible);mouse.addView(mouseRow.view,new LinearLayout.LayoutParams(-1,-2));
        // 5. 隐私屏开关卡片（仅当远端桌面可用时显示）。
        if(privacy.desktopAvailable){
            ui.gap(body,12);
            LinearLayout privacyCard=card(body);
            privacyRow=new SwitchRow("eye",L10n.tr("隐私屏"),actions::togglePrivacy);privacyCard.addView(privacyRow.view,new LinearLayout.LayoutParams(-1,-2));
        }
        // 6. 菜单列表：行 = 图标 + 文字 + 箭头，行间分隔线。
        ui.gap(body,12);
        LinearLayout list=card(body);
        navRow(list,"sliders",L10n.tr("画面设置"),()->openMenu("video"));divider(list,52);
        navRow(list,"display",L10n.tr("显示器"),actions::display);divider(list,52);
        navRow(list,"chart",L10n.tr("网络状态"),()->openMenu("network"));
        // 7. 文件传输状态与保存入口。
        ui.gap(body,10);transferLabel=label(transferStatus,12,P_SECONDARY);transferLabel.setAccessibilityLiveRegion(ACCESSIBILITY_LIVE_REGION_POLITE);body.addView(transferLabel);
        saveFileButton=ui.action(L10n.tr("保存收到的文件"),P_BLUE,actions::saveFile);body.addView(saveFileButton);renderFileStatus();
        renderPrivacy();renderMouseToggle();
    }
    private View addTile(LinearLayout row,String iconName,String text,boolean active,int iconColor,Runnable click){
        LinearLayout tile=ui.column();tile.setGravity(Gravity.CENTER);tile.setPadding(ui.dp(4),0,ui.dp(4),0);
        tile.setBackground(ui.background(active?BLUE:TILE,16));
        tile.addView(ui.icon(iconName,iconColor),ui.size(26,26));
        tile.addView(new View(getContext()),new LinearLayout.LayoutParams(1,ui.dp(6)));
        TextView caption=label(text,12,P_INK);caption.setGravity(Gravity.CENTER);caption.setMaxLines(2);
        caption.setAutoSizeTextTypeUniformWithConfiguration(9,12,1,android.util.TypedValue.COMPLEX_UNIT_SP);
        tile.addView(caption,new LinearLayout.LayoutParams(-1,-2));
        tile.setContentDescription(text);tile.setClickable(true);tile.setFocusable(true);tile.setOnClickListener(v->click.run());
        LinearLayout.LayoutParams size=ui.size(76,76);size.setMarginEnd(ui.dp(8));row.addView(tile,size);
        return tile;
    }
    private void navRow(LinearLayout list,String iconName,String text,Runnable click){
        LinearLayout row=ui.row();row.setPadding(ui.dp(14),0,ui.dp(12),0);row.setMinimumHeight(ui.dp(52));
        row.addView(ui.icon(iconName,P_INK),ui.size(24,24));
        TextView title=label(text,16,P_INK);LinearLayout.LayoutParams titleSize=new LinearLayout.LayoutParams(0,-2,1);titleSize.setMarginStart(ui.dp(14));row.addView(title,titleSize);
        row.addView(ui.icon("chevron",P_SECONDARY),ui.size(18,18));
        row.setContentDescription(text);row.setClickable(true);row.setFocusable(true);row.setOnClickListener(v->click.run());
        list.addView(row,new LinearLayout.LayoutParams(-1,-2));
    }
    /** 深灰卡片里的一行开关：状态由外部的真实状态驱动，点击只发出请求。 */
    private final class SwitchRow {
        final LinearLayout view=ui.row();
        final MobileUi.Icon icon;final TextView title;private final Switch toggle;private boolean checked;
        SwitchRow(String iconName,String text,Runnable click){
            view.setPadding(ui.dp(14),0,ui.dp(14),0);view.setMinimumHeight(ui.dp(52));
            icon=ui.icon(iconName,P_INK);view.addView(icon,ui.size(24,24));
            title=label(text,16,P_INK);LinearLayout.LayoutParams titleSize=new LinearLayout.LayoutParams(0,-2,1);titleSize.setMarginStart(ui.dp(14));view.addView(title,titleSize);
            toggle=new Switch(getContext());toggle.setClickable(false);toggle.setFocusable(false);toggle.setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
            toggle.setThumbTintList(new ColorStateList(new int[][]{{android.R.attr.state_checked},{}},new int[]{Color.WHITE,0xFFD6D9DE}));
            toggle.setTrackTintList(new ColorStateList(new int[][]{{android.R.attr.state_checked},{}},new int[]{BLUE,0xFF2A2D33}));
            view.addView(toggle);
            view.setContentDescription(text);view.setClickable(true);view.setFocusable(true);view.setOnClickListener(v->click.run());
            view.setAccessibilityDelegate(new View.AccessibilityDelegate(){
                @Override public void onInitializeAccessibilityNodeInfo(View host,android.view.accessibility.AccessibilityNodeInfo info){
                    super.onInitializeAccessibilityNodeInfo(host,info);info.setClassName("android.widget.Switch");info.setCheckable(true);info.setChecked(checked);
                }
            });
        }
        void render(boolean value){checked=value;toggle.setChecked(value);}
    }
    private void renderInfo(){
        if(infoValue==null)return;
        String mode=network.mode(),rtt=RemoteNetworkStatistics.latency(network.rtt);
        boolean hasMode=!"—".equals(mode),hasRtt=!"—".equals(rtt);
        infoValue.setText(hasMode&&hasRtt?mode+" · "+rtt:hasMode?mode:hasRtt?rtt:"—");
    }
    private void renderPrivacy(){
        if(menu!=null&&menuPage.equals("controls")&&(privacyRow!=null)!=privacy.desktopAvailable){
            openMenu("controls");return;
        }
        long now=android.os.SystemClock.elapsedRealtime();privacy.tick(now);
        if(privacyFeedback!=null){String feedback=privacy.feedback(now);privacyFeedback.setText(feedback);privacyWarning.setVisibility(feedback.isEmpty()?GONE:VISIBLE);}
        if(privacyRow==null)return;
        boolean enabled=privacy.enabled(now);String action=privacy.active()?L10n.tr("关闭隐私屏"):L10n.tr("开启隐私屏");
        privacyRow.icon.setName(enabled?"eye_off":"eye");
        privacyRow.title.setText(privacy.buttonTitle(now));
        privacyRow.render(enabled);
        privacyRow.view.setContentDescription(action+"，"+privacy.status(now));
        privacyRow.view.setEnabled(privacy.canToggle(now));privacyRow.view.setAlpha(privacyRow.view.isEnabled()?1f:.45f);
    }
    private final class SettingRow {
        final int field;final int[] values;final SegmentedControl group;
        SettingRow(LinearLayout body,int field,String title,String[] labels,int[] values){
            this.field=field;this.values=values;
            TextView label=label(title,13,P_SECONDARY);body.addView(label);ui.gap(body,6);
            group=new SegmentedControl(ui,labels,selectionIndex(),settings.supported,true,index->actions.videoSettings(field,values[index]));
            group.setPadding(ui.dp(2),ui.dp(2),ui.dp(2),ui.dp(2));body.addView(group);
            for(int i=0;i<labels.length;i++){
                TextView button=(TextView)group.getChildAt(i);button.setTextSize(13);button.setMinHeight(ui.dp(36));button.setSingleLine();button.setAutoSizeTextTypeUniformWithConfiguration(9,13,1,android.util.TypedValue.COMPLEX_UNIT_SP);button.setContentDescription(title+"，"+labels[i]);
                button.setLayoutParams(new LinearLayout.LayoutParams(0,ui.dp(36),1));
            }
        }
        int selectionIndex(){int selected=field==0?settings.selection.quality:field==1?settings.selection.frameRate:settings.selection.preference;
            for(int i=0;i<values.length;i++)if(values[i]==selected)return i;return 0;
        }
        void render(){group.setSelection(selectionIndex());group.setOptionsEnabled(settings.supported);}
    }
    private void renderResolutions(){
        if(resolutionButton==null)return;
        RemoteDisplayResolutions.Display display=resolutions.display(resolutionDisplay);
        boolean enabled=display!=null&&!display.modes.isEmpty()&&!resolutions.pending;
        resolutionButton.setText(display==null?L10n.tr("设备不支持"):display.current.label()+" ▾");
        resolutionButton.setEnabled(enabled);resolutionButton.setAlpha(enabled?1f:.45f);
        String feedback=resolutions.feedback();resolutionFeedback.setText(feedback);resolutionFeedback.setVisibility(feedback.isEmpty()?GONE:VISIBLE);
    }
    private void chooseResolution(){
        RemoteDisplayResolutions.Display display=resolutions.display(resolutionDisplay);
        if(display==null||resolutions.pending||display.modes.isEmpty())return;
        String[] labels=new String[display.modes.size()];int selected=-1;
        for(int i=0;i<labels.length;i++){labels[i]=display.modes.get(i).label();if(display.current.same(display.modes.get(i)))selected=i;}
        resolutionDialog=new android.app.AlertDialog.Builder(getContext()).setTitle(L10n.tr("被控端分辨率"))
            .setSingleChoiceItems(labels,selected,(dialog,index)->{
                dialog.dismiss();resolutionDialog=null;
                RemoteDisplayResolutions.Display current=resolutions.display(resolutionDisplay);
                if(current!=null&&current.id==display.id&&current.key.equals(display.key))actions.displayResolution(display.modes.get(index));
            }).setNegativeButton(L10n.tr("取消"),null).show();
    }
    private void renderVideoSettings(){
        if(videoFeedback!=null){String feedback=settings.feedback();videoFeedback.setText(feedback);videoFeedback.setVisibility(feedback.isEmpty()?GONE:VISIBLE);}
        for(SettingRow row:settingRows)row.render();
    }
    private void networkPage(LinearLayout body){
        endpointsExpanded = false;
        trafficCells=new TextView[4][3];trafficRows=new LinearLayout[4];String[] names={L10n.tr("视频"),L10n.tr("音频"),L10n.tr("数据"),L10n.tr("合计")};
        LinearLayout heading=trafficRow(body,"",new TextView[3],false);((TextView)heading.getChildAt(1)).setText(L10n.tr("接收"));((TextView)heading.getChildAt(2)).setText(L10n.tr("发送"));((TextView)heading.getChildAt(3)).setText(L10n.tr("丢包率"));
        for(int i=0;i<heading.getChildCount();i++)((TextView)heading.getChildAt(i)).setTextColor(P_SECONDARY);
        for(int i=0;i<4;i++)trafficRows[i]=trafficRow(body,names[i],trafficCells[i],i==3);
        ui.gap(body,10);divider(body,0);ui.gap(body,10);
        String[] titles={L10n.tr("帧率"),L10n.tr("分辨率"),L10n.tr("画面延时"),L10n.tr("连接延时（RTT）"),L10n.tr("连接方式"),L10n.tr("本端地址"),L10n.tr("对端地址"),L10n.tr("媒体加密"),L10n.tr("被控端编码器"),L10n.tr("控制端解码器")};networkDetails=new TextView[titles.length];
        for(int i=0;i<titles.length;i++){LinearLayout row=ui.row();
            boolean longValue=i>=LOCAL_ENDPOINT && i!=ENCRYPTION;
            TextView title=label(titles[i],13,P_SECONDARY);row.addView(title,longValue?new LinearLayout.LayoutParams(-2,-2):new LinearLayout.LayoutParams(0,-2,1));
            if(i==ENCRYPTION){encryptionLock=ui.icon("lock",P_GREEN);encryptionOpen=ui.icon("unlock",P_SECONDARY);for(View icon:new View[]{encryptionLock,encryptionOpen}){LinearLayout.LayoutParams p=ui.size(14,14);p.setMarginEnd(ui.dp(4));row.addView(icon,p);}}
            TextView value=label("—",13,P_INK);value.setFontFeatureSettings("tnum");
            if(longValue){value.setGravity(Gravity.END);value.setSingleLine();value.setEllipsize(android.text.TextUtils.TruncateAt.MARQUEE);value.setMarqueeRepeatLimit(-1);value.setSelected(true);LinearLayout.LayoutParams p=new LinearLayout.LayoutParams(0,-2,1);p.setMarginStart(ui.dp(8));row.addView(value,p);}else row.addView(value);
            if(i==CONNECTION_MODE) {
                row.setOnClickListener(v -> { endpointsExpanded=!endpointsExpanded; renderNetwork(); });
            }
            networkDetails[i]=value;
            LinearLayout.LayoutParams layout=new LinearLayout.LayoutParams(-1,-2);
            if(i>0)layout.topMargin=ui.dp(8);
            body.addView(row,layout);
        }
        renderNetwork();
    }
    private LinearLayout trafficRow(LinearLayout body,String title,TextView[] cells,boolean total){
        LinearLayout row=ui.row();row.setPadding(ui.dp(4),ui.dp(5),ui.dp(4),ui.dp(5));body.addView(row);if(total)row.setBackground(ui.background(0x333A7BFC,6));
        TextView label=label(title,12,P_INK);if(total)label.setTypeface(null,Typeface.BOLD);row.addView(label,ui.size(30,-2));
        for(int i=0;i<3;i++){TextView cell=label("—",12,P_INK);if(total)cell.setTypeface(null,Typeface.BOLD);cell.setGravity(Gravity.END);cell.setSingleLine();cell.setFontFeatureSettings("tnum");cell.setAutoSizeTextTypeUniformWithConfiguration(8,12,1,android.util.TypedValue.COMPLEX_UNIT_SP);
            LinearLayout.LayoutParams p=i==2?ui.size(48,16):new LinearLayout.LayoutParams(0,ui.dp(16),1);p.setMarginStart(ui.dp(4));row.addView(cell,p);cells[i]=cell;}
        return row;
    }
    private void renderNetwork(){
        if(trafficCells==null)return;
        String[] names={L10n.tr("视频"),L10n.tr("音频"),L10n.tr("数据"),L10n.tr("合计")};
        for(int i=0;i<4;i++){
            RemoteNetworkStatistics.Traffic traffic=network.report==null?null:network.report.traffic[i];
            String in=RemoteNetworkStatistics.bitrate(traffic==null?-1:traffic.inbound),out=RemoteNetworkStatistics.bitrate(traffic==null?-1:traffic.outbound),loss=RemoteNetworkStatistics.loss(traffic==null?Double.NaN:traffic.loss);
            trafficCells[i][0].setText(in);trafficCells[i][1].setText(out);trafficCells[i][2].setText(loss);trafficRows[i].setContentDescription(L10n.format("{0}，接收 {1}，发送 {2}，丢包率 {3}",names[i],in,out,loss));
        }
        boolean direct=network.report!=null && network.report.mode==0
                && !network.report.localEndpoint.isEmpty() && !network.report.remoteEndpoint.isEmpty();
        if(!direct) endpointsExpanded=false;
        View modeRow=(View)networkDetails[CONNECTION_MODE].getParent();
        modeRow.setClickable(direct);
        modeRow.setFocusable(direct);
        String mode=network.mode();
        if(direct) mode+=endpointsExpanded?"  ▾":"  ▸";
        String[] values={network.fps+" FPS",network.resolution(),RemoteNetworkStatistics.latency(network.latency),
                RemoteNetworkStatistics.latency(network.rtt),mode,direct?network.report.localEndpoint:"",
                direct?network.report.remoteEndpoint:"",network.report==null?"—":network.report.srtp?L10n.tr("SRTP 已启用"):L10n.tr("未启用"),
                network.remoteEncoder.isEmpty()?"—":network.remoteEncoder,network.localDecoder.isEmpty()?"—":network.localDecoder};
        for(int i=LOCAL_ENDPOINT;i<=REMOTE_ENDPOINT;i++)
            ((View)networkDetails[i].getParent()).setVisibility(endpointsExpanded?VISIBLE:GONE);
        // Reassigning identical text every statistics tick restarts the marquee.
        for(int i=0;i<values.length;i++)if(!android.text.TextUtils.equals(networkDetails[i].getText(),values[i]))networkDetails[i].setText(values[i]);
        networkDetails[CONNECTION_MODE].setTextColor(direct?P_BLUE:P_INK);
        networkDetails[ENCRYPTION].setTextColor(network.report!=null&&network.report.srtp?P_GREEN:P_SECONDARY);
        encryptionLock.setVisibility(network.report!=null&&network.report.srtp?VISIBLE:GONE);encryptionOpen.setVisibility(network.report!=null&&!network.report.srtp?VISIBLE:GONE);
    }
    /** 面板内容的最大高度由外层根据可用空间设置，超出部分滚动。 */
    private static final class BoundedScrollView extends ScrollView {
        int maxHeight=Integer.MAX_VALUE;
        BoundedScrollView(Context context){super(context);}
        @Override protected void onMeasure(int widthSpec,int heightSpec){
            int mode=MeasureSpec.getMode(heightSpec),size=MeasureSpec.getSize(heightSpec);
            int limit=mode==MeasureSpec.UNSPECIFIED?maxHeight:Math.min(size,maxHeight);
            super.onMeasure(widthSpec,MeasureSpec.makeMeasureSpec(limit,MeasureSpec.AT_MOST));
        }
    }
    boolean closeKeyboard(){return keyboard.close();}
    void resetKeyboardContext(){keyboard.resetContext();}
    void keyboardInsets(int height,boolean visible,int navigation){keyboard.updateInsets(height,visible,navigation);}
    private void toggleKeyboard(){keyboard.bringToFront();keyboard.toggle();if(notice!=null)notice.bringToFront();}
    @android.annotation.SuppressLint("ClickableViewAccessibility") // Dragging is an additional action on the mouse bar's handle.
    private void drag(View handle,View target){
        handle.setOnTouchListener(new View.OnTouchListener() {
            final int[] screen = new int[2], container = new int[2];
            float startX, startY, originX, originY;
            boolean moved;
            int pointer = -1;

            @Override public boolean onTouch(View v, MotionEvent event) {
                switch (event.getActionMasked()) {
                    case MotionEvent.ACTION_DOWN:
                        pointer = event.getPointerId(0);
                        startX = event.getRawX(); startY = event.getRawY();
                        target.getLocationOnScreen(screen);
                        SessionControls.this.getLocationOnScreen(container);
                        originX = screen[0] - container[0]; originY = screen[1] - container[1];
                        moved = false;
                        break;
                    case MotionEvent.ACTION_MOVE:
                        if (event.getPointerId(0) != pointer) break;
                        float dx = event.getRawX() - startX, dy = event.getRawY() - startY;
                        if (!moved && Math.hypot(dx, dy) <= ui.dp(4)) break;
                        moved = true;
                        int margin = ui.dp(8);
                        float x = bound(originX + dx, margin, getWidth() - target.getWidth() - margin);
                        float y = bound(originY + dy, margin, getHeight() - toolbarInset - target.getHeight() - margin);
                        mouseX = x; mouseY = y;
                        positionMouse();
                        break;
                    case MotionEvent.ACTION_POINTER_UP:
                    case MotionEvent.ACTION_UP:
                        if (event.getPointerId(event.getActionIndex()) == pointer) pointer = -1;
                        break;
                    case MotionEvent.ACTION_CANCEL:
                        pointer = -1;
                        break;
                }
                return true;
            }
        });
    }
    void constrainPanels(){
        cancelMouseInput();
        applyToolbar();
        if(menu!=null||keyboard.isOpen())requestLayout();
        positionMouse();
    }
    @Override protected void onMeasure(int widthSpec,int heightSpec){
        int width=MeasureSpec.getSize(widthSpec),height=MeasureSpec.getSize(heightSpec);
        if(menu!=null){
            // 面板贴着工具栏上沿；竖屏最多占 62% 高度，横屏占满工具栏以上的空间，内容超出时滚动。
            LayoutParams p=(LayoutParams)menu.getLayoutParams();
            p.width=Math.min(width,ui.dp(SHEET_MAX_WIDTH_DP));p.bottomMargin=toolbarInset;
            int cap=height>width?Math.round(height*.62f):height-toolbarInset-ui.dp(8);
            menuScroll.maxHeight=Math.max(ui.dp(120),cap-ui.dp(sheetChromeDp()));
            LayoutParams s=(LayoutParams)shield.getLayoutParams();s.bottomMargin=toolbarInset;
        }
        super.onMeasure(widthSpec,heightSpec);
        boolean resized=false;
        if(keyboard.isOpen()){
            LayoutParams p=(LayoutParams)keyboard.getLayoutParams();
            int keyboardHeight=keyboard.preferredHeight(),inset=keyboard.bottomInset();
            if(p.height!=keyboardHeight||p.bottomMargin!=inset){p.height=keyboardHeight;p.bottomMargin=inset;resized=true;}
        }
        if(resized)super.onMeasure(widthSpec,heightSpec);
    }
    // 面板顶部（拖动条或返回行）占用的高度，用于从总高度中扣除。
    private int sheetChromeDp(){return menuPage.equals("controls")?24:52;}
    @Override protected void onLayout(boolean changed,int left,int top,int right,int bottom){
        super.onLayout(changed,left,top,right,bottom);
        // 键盘上沿相对视频区域底部的遮挡量：工具栏已经让出了底部空间，需扣除。
        keyboardInsetChanged.accept(keyboard.isOpen() ? Math.max(0,getHeight() - keyboard.getTop() - toolbarInset) : 0);
        positionMouse();
    }
    @Override protected void onAttachedToWindow(){super.onAttachedToWindow();if(android.os.Build.VERSION.SDK_INT<30)getViewTreeObserver().addOnGlobalLayoutListener(legacyKeyboardLayout);}
    @Override protected void onDetachedFromWindow(){getViewTreeObserver().removeOnGlobalLayoutListener(legacyKeyboardLayout);dismissNotice();cancelMouseInput();super.onDetachedFromWindow();}
    @Override protected void onSizeChanged(int width,int height,int oldWidth,int oldHeight){super.onSizeChanged(width,height,oldWidth,oldHeight);post(this::constrainPanels);}
    private static float bound(float value,float min,float max){return Math.max(min,Math.min(value,Math.max(min,max)));}
}
