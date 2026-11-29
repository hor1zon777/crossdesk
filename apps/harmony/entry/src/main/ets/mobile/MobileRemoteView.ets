import { RemoteShortcut, RemoteShortcuts } from './RemoteShortcuts';
import { RemoteShortcutPanel, RemoteShortcutManager } from './RemoteShortcutPanel';
import { tr } from './Localization';
import { ResolutionMode, resolutionLabel } from './RemoteDisplayResolutions';
import { MobileController, MobileState } from './MobileController';
import { RemoteViewport, MouseInput, TouchInput, TouchPoint, clamp, NetworkStatistics, Traffic, asciiKey } from './ControllerModels';
import { MobileTheme, MobileSegment, MobileIcon, MobileIconButton } from './MobileWidgets';

interface KeyRow { keys: string[]; }
// 虚拟鼠标：左键、右键两个圆形按钮 + 竖条滚轮，顶部 20 的细条用于拖动整体位置。
const mouseWheelHeight: number = 104;
const mouseBarWidth: number = 168;
const mouseBarHeight: number = 124;
@Component
export struct MobileRemoteView {
  @ObjectLink @Watch('stateChanged') state: MobileState;
  controller?: MobileController;
  @State private viewWidth: number = 1;
  @State private viewHeight: number = 1;
  // 含底部工具栏的整体高度，仅用于判断横屏低高度时压缩工具栏。
  @State private totalHeight: number = 1;
  @State private videoWidth: number = 1;
  @State private videoHeight: number = 1;
  @State private videoLeft: number = 0;
  @State private videoTop: number = 0;
  @State private zoom: number = 1;
  @State private cursorX: number = 0;
  @State private cursorY: number = 0;
  // 操作面板页面：'' 关闭；controls 总览；video/screen/device/security/tools/more/network 为二级页面。
  @State private menu: string = '';
  @State private endpointsExpanded: boolean = false;
  @State private keyboardHeight: number = 220;
  @State private keyboard: boolean = false;
  @State private computerKeyboard: boolean = false;
  @State private shortcutPanel: boolean = false;
  @State private shortcutManager: boolean = false;
  @State private pinnedShortcuts: RemoteShortcut[] = [];
  @State private shortcutRevision: number = 0;
  private shortcutStore?: RemoteShortcuts;
  private shortcutPlatform: string = '';
  @State private shift: boolean = false;
  @State private modifiers: number[] = [];
  @State private keyboardX: number = 8;
  @State private keyboardY: number = 150;
  @State private mouseVisible: boolean = true;
  @State private statsVisible: boolean = true;
  @State private toastDismissed: string = '';
  // 本次连接累计流量（按每秒速率估算）与会话起点。
  @State private trafficBytes: number = 0;
  private sessionStart: number = 0;
  private lastTick: number = 0;
  @State private mouseBarOrigin: TouchPoint | undefined = undefined;
  private mouseDragOrigin: TouchPoint = { x: 0, y: 0 };
  @State private leftHeld: boolean = false;
  @State private rightHeld: boolean = false;
  @State private wheelOffset: number = 0;
  private surface: XComponentController = new XComponentController();
  private viewport: RemoteViewport = new RemoteViewport();
  private mouse: MouseInput = new MouseInput((x: number, y: number, flag: number, scroll: number) => {
    this.controller?.pointer(x, y, flag, scroll); this.updateCursor();
  });
  private touches: TouchInput = new TouchInput(this.viewport, this.mouse);
  private longTimer: number = -1;
  private lastReset: number = -1;
  private lastWidth: number = 0;
  private lastHeight: number = 0;
  private lastRelative: boolean = true;
  private barX: number = 0;
  private barY: number = 0;
  private wheelY: number = 0;
  private wheelLast: number = 0;
  private keyboardOriginX: number = 0;
  private keyboardOriginY: number = 0;
  aboutToAppear(): void {
    if (this.controller) { this.controller.releaseInput = () => this.release(); this.shortcutStore = new RemoteShortcuts(this.controller.store); }
    this.sessionStart = this.controller?.now() ?? 0; this.lastTick = this.state.networkTime;
    this.refreshShortcuts(); this.stateChanged();
  }
  private refreshShortcuts(): void { this.pinnedShortcuts = this.shortcutStore?.pinned(this.state.platform) ?? []; this.shortcutRevision++; }
  private sendShortcut(item: RemoteShortcut): void {
    if (!this.state.ready || item.platform !== RemoteShortcuts.platform(this.state.platform)) return;
    this.modifiers = []; this.shift = false;
    if (item.service) this.controller?.sas(); else this.controller?.chord(item.key, item.modifiers);
  }
  private manageShortcuts(): void { this.controller?.release(); this.menu = ''; this.shortcutManager = true; }
  aboutToDisappear(): void { this.release(); if (this.controller) this.controller.releaseInput = () => {}; this.controller?.surface('0'); }
  private stateChanged(): void {
    if (!this.state.ready || this.state.modal === 'privacyUnlock') this.shortcutManager = false;
    if (this.shortcutPlatform !== this.state.platform) {
      this.shortcutPlatform = this.state.platform; this.shortcutManager = false; this.refreshShortcuts();
    }
    if (this.lastReset !== this.state.viewportReset || this.lastRelative !== this.state.relative) {
      this.release();
      if (this.lastReset !== this.state.viewportReset) { this.viewport.reset(); this.applyViewport(); }
      this.lastReset = this.state.viewportReset; this.lastRelative = this.state.relative;
    }
    this.touches.relative = this.state.relative;
    if (this.lastWidth !== this.state.width || this.lastHeight !== this.state.height) {
      this.lastWidth = this.state.width; this.lastHeight = this.state.height; this.fit();
    }
    if (!this.state.privacyFeedback) this.toastDismissed = '';
    this.accumulateTraffic();
  }
  private positive(value: number): number { return Number.isFinite(value) && value > 0 ? value : 0; }
  // 每秒统计刷新一次：用当前总收发速率（bps）乘以间隔估算本次连接累计流量。
  private accumulateTraffic(): void {
    if (this.lastTick === this.state.networkTime) return;
    const report = this.controller?.network.current(this.state.networkTime);
    if (this.lastTick > 0 && report) {
      const seconds = Math.min(3, Math.max(0, (this.state.networkTime - this.lastTick) / 1000));
      this.trafficBytes += (this.positive(report.total.inbound) + this.positive(report.total.outbound)) / 8 * seconds;
    }
    this.lastTick = this.state.networkTime;
  }
  private release(): void {
    this.touches.cancel(); this.leftHeld = this.rightHeld = false; this.modifiers = []; this.wheelOffset = 0;
    if (this.longTimer >= 0) clearTimeout(this.longTimer); this.longTimer = -1;
  }
  private fit(): void { this.viewport.fit(this.viewWidth, this.viewHeight, this.state.width, this.state.height); this.applyViewport(); }
  private applyViewport(): void {
    this.videoWidth = this.viewport.baseWidth; this.videoHeight = this.viewport.baseHeight; this.zoom = this.viewport.scale;
    this.videoLeft = this.viewport.baseLeft + this.viewport.offsetX; this.videoTop = this.viewport.baseTop + this.viewport.offsetY; this.updateCursor();
  }
  private updateCursor(): void {
    this.cursorX = this.viewport.left() + this.mouse.x * this.viewport.width(); this.cursorY = this.viewport.top() + this.mouse.y * this.viewport.height();
  }
  private touch(event: TouchEvent): void {
    if (event.source === SourceType.Mouse) return;
    const kind = event.type === TouchType.Down ? 'down' : event.type === TouchType.Move ? 'move' : event.type === TouchType.Up ? 'up' : 'cancel';
    if (kind === 'down') {
      this.touches.begin(); if (this.longTimer >= 0) clearTimeout(this.longTimer);
      if (event.touches.length === 1) this.longTimer = setTimeout(() => this.touches.hold(), 500);
    }
    if (kind === 'up' || kind === 'cancel' || event.touches.length > 1) { if (this.longTimer >= 0) clearTimeout(this.longTimer); this.longTimer = -1; }
    this.touches.touch(event.touches.map((t: TouchObject): TouchPoint => ({ x: t.x, y: t.y })), kind); this.applyViewport();
  }
  private physicalMouse(event: MouseEvent): void {
    if (!this.viewport.contains(event.x, event.y) && event.action !== MouseAction.Release) return;
    if (event.action === MouseAction.Move && this.keyboard) {
      this.viewport.panForAbsolutePointer(event.x, event.y);
      this.applyViewport();
    }
    this.mouse.move(this.viewport.x(event.x), this.viewport.y(event.y));
    const button = event.button === MouseButton.Left ? 0 : event.button === MouseButton.Right ? 1 : event.button === MouseButton.Middle ? 2 : -1;
    if (button >= 0 && (event.action === MouseAction.Press || event.action === MouseAction.Release))
      this.controller?.pointer(this.mouse.x, this.mouse.y, (event.action === MouseAction.Press ? 1 : 2) + button * 2, 0);
  }
  private barTouch(event: TouchEvent, button: number): void {
    const p = event.changedTouches[0]; if (!p) return;
    if (event.type === TouchType.Down) {
      this.barX = p.screenX; this.barY = this.wheelY = this.wheelLast = p.screenY;
      if (button !== 1) this.mouse.button(button === 0, true);
    } else if (event.type === TouchType.Move) {
      if (button === 1) {
        const delta = p.screenY - this.wheelY; this.wheelOffset = ((p.screenY - this.wheelLast) % 8 + 8) % 8;
        if (Math.abs(delta) > 8) { this.mouse.scroll(delta); this.wheelY = p.screenY; }
      } else if (this.mouse.held() && (p.screenX !== this.barX || p.screenY !== this.barY)) {
        const previousY = this.mouse.y;
        this.mouse.drag(p.screenX - this.barX, p.screenY - this.barY, this.viewport.width(), this.viewport.height());
        this.viewport.followPointer(this.mouse.x, this.mouse.y, previousY);
        this.applyViewport();
      }
      this.barX = p.screenX; this.barY = p.screenY;
    } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      if (button !== 1) this.mouse.button(button === 0, false); this.wheelOffset = 0;
    }
    this.leftHeld = this.mouse.left; this.rightHeld = this.mouse.right;
  }
  // 底部工具栏「展开所有窗口 / 显示桌面」：按远端平台发送对应的系统快捷键。
  // kind 0 = 展开所有窗口（Win+Tab / Ctrl+↑ / 概览），kind 1 = 显示桌面（Win+D / F11 / Super+D）。
  private systemShortcut(kind: number): void {
    if (!this.state.ready) return;
    this.menu = ''; this.modifiers = []; this.shift = false;
    const os = RemoteShortcuts.platform(this.state.platform);
    if (os === 'macos') {
      if (kind === 0) this.controller?.chord(38, [17]); else this.controller?.chord(122, []);
    } else if (os === 'linux') {
      if (kind === 0) {
        // KDE 用 Meta+W 概览；GNOME 及未选择桌面方案时单击 Super 进入活动概览。
        if (this.shortcutStore?.desktop() === 'kde') this.controller?.chord(87, [91]); else this.controller?.chord(91, []);
      } else this.controller?.chord(68, [91]);
    } else {
      this.controller?.chord(kind === 0 ? 9 : 68, [91]);
    }
  }
  private toggleKeyboard(): void {
    this.menu = ''; this.modifiers = []; this.keyboard = !this.keyboard;
    if (this.keyboard) {
      this.keyboardX = (this.viewWidth - this.keyboardWidth()) / 2;
      this.keyboardY = Math.max(8, this.viewHeight - this.keyboardHeight - 20);
    }
  }
  private togglePanel(): void {
    this.release();
    if (this.menu) { this.menu = ''; return; }
    this.keyboard = false; this.menu = 'controls';
  }
  private setMouseVisible(value: boolean): void {
    this.release(); this.mouseVisible = value;
  }
  private compact(): boolean { return this.totalHeight < 420; }
  private panelMaxHeight(): number {
    return Math.max(140, this.viewHeight < 500 ? this.viewHeight - 12 : Math.min(this.viewHeight * 0.66, 560));
  }
  private panelTitle(): string {
    switch (this.menu) {
      case 'video': return tr("画质"); case 'screen': return tr("屏幕"); case 'device': return tr("外设");
      case 'security': return tr("安全"); case 'tools': return tr("工具"); case 'more': return tr("更多");
      case 'network': return tr("网络状态"); default: return tr("操作");
    }
  }
  private duration(): string {
    const total = Math.max(0, Math.floor((this.state.networkTime - this.sessionStart) / 1000));
    const two = (n: number): string => n < 10 ? `0${n}` : `${n}`;
    return `${two(Math.floor(total / 3600))}:${two(Math.floor(total / 60) % 60)}:${two(total % 60)}`;
  }
  private bytesText(): string {
    const n = this.trafficBytes;
    return n >= 1048576 ? `${(n / 1048576).toFixed(1)} MB` : `${(n / 1024).toFixed(1)} KB`;
  }
  // 左上角等宽统计：时长 / 通道 / fps / 码率 / RTT / 帧延迟 / 丢包 / 分辨率。
  private statsText(): string {
    const now = this.state.networkTime;
    const network = this.controller?.network;
    const report = network?.current(now);
    const rtt = network !== undefined && now - network.rttTime < 3000 ? network.rtt : -1;
    const lines: string[] = [
      this.duration(),
      network?.mode(now) ?? '—',
      `${network?.fps(now) ?? 0} fps`,
      NetworkStatistics.rate(report?.total.inbound ?? -1),
      NetworkStatistics.delay(rtt),
      `${NetworkStatistics.delay(network?.latency(now) ?? -1)} frm.`,
      `${NetworkStatistics.loss(report?.total.loss ?? -1)} loss`
    ];
    if (this.state.hasFrame) lines.push(`${this.state.height}P`);
    return lines.join('\n');
  }
  private mousePosition(): TouchPoint {
    const x = clamp(this.mouseBarOrigin?.x ?? (this.viewWidth - mouseBarWidth - 16), 8, this.viewWidth - mouseBarWidth - 8);
    const maxY = this.viewHeight - mouseBarHeight - 8;
    let y = clamp(this.mouseBarOrigin?.y ?? (this.viewHeight - mouseBarHeight - 24), 8, maxY);
    if (this.keyboard) {
      const kb = this.keyboardPosition();
      if (x < kb.x + this.keyboardWidth() && x + mouseBarWidth > kb.x &&
        y < kb.y + this.keyboardHeight && y + mouseBarHeight > kb.y) {
        y = kb.y - mouseBarHeight - 6;
        if (y < 8) y = kb.y + this.keyboardHeight + 6;
      }
    }
    return { x: x, y: clamp(y, 8, maxY) };
  }
  private dragMouseBar(event: GestureEvent): void {
    this.mouseBarOrigin = {
      x: clamp(this.mouseDragOrigin.x + event.offsetX, 8, this.viewWidth - mouseBarWidth - 8),
      y: clamp(this.mouseDragOrigin.y + event.offsetY, 8, this.viewHeight - mouseBarHeight - 8)
    };
  }
  private keyboardPosition(): TouchPoint {
    return { x: clamp(this.keyboardX, 8, this.viewWidth - this.keyboardWidth() - 8),
      y: clamp(this.keyboardY, 8, this.viewHeight - this.keyboardHeight - 8) };
  }
  private keyboardWidth(): number { return Math.max(1, Math.min(this.computerKeyboard ? 520 : 440, this.viewWidth - 16)); }
  private keyboardTitle(key: string): string {
    switch (key) {
      case 'copy': return tr("复制");
      case 'paste': return tr("粘贴");
      case 'select_all': return tr("全选");
      case 'space': return tr("空格");
      case 'computer': return tr("电脑");
      case 'clipboard': return tr("剪贴板");
      case 'Win': return RemoteShortcuts.modifierName(91, this.state.platform);
      case 'Alt': return RemoteShortcuts.modifierName(18, this.state.platform);
      default: return this.shift && key.length === 1 ? key.toUpperCase() : key;
    }
  }
  private keyboardRows(): KeyRow[] {
    return this.computerKeyboard ? [
      { keys: ['Esc', 'F1', 'F2', 'F3', 'F4', 'F5', 'F6'] }, { keys: ['Tab', 'Ctrl', 'Alt', 'Win', '↑', '⌫'] },
      { keys: ['copy', 'paste', 'select_all', '←', '↓', '→'] }, { keys: ['ABC', 'space', 'Enter'] }
    ] : [{ keys: ['1','2','3','4','5','6','7','8','9','0'] }, { keys: ['q','w','e','r','t','y','u','i','o','p'] },
      { keys: ['a','s','d','f','g','h','j','k','l'] }, { keys: ['⇧','z','x','c','v','b','n','m','⌫'] },
      { keys: ['computer','clipboard','space','.','Enter'] }];
  }
  private keyboardKey(value: string): void {
    if (value === '⇧') { this.shift = !this.shift; return; }
    if (value === 'computer' || value === 'ABC') { this.computerKeyboard = value === 'computer'; return; }
    if (value === 'clipboard') { this.state.modal = 'clipboard'; return; }
    const modifier = value === 'Ctrl' ? 17 : value === 'Alt' ? 18 : value === 'Win' ? 91 : 0;
    if (modifier) { this.modifiers = this.modifiers.includes(modifier) ? this.modifiers.filter((m: number) => m !== modifier) : [...this.modifiers, modifier]; return; }
    if (value === 'copy' || value === 'paste' || value === 'select_all') { this.controller?.shortcut(value === 'copy' ? 67 : value === 'paste' ? 86 : 65); this.modifiers = []; this.shift = false; return; }
    const names = ['space','⌫','Enter','Esc','Tab','↑','↓','←','→']; const codes = [32,8,13,27,9,38,40,37,39];
    let code = names.includes(value) ? codes[names.indexOf(value)] : /^F[1-6]$/.test(value) ? 111 + Number(value.substring(1)) : 0;
    if (!code && this.modifiers.length) { const key = asciiKey(this.shift ? value.toUpperCase() : value); code = key & 255; if (key & 256) this.modifiers = [...this.modifiers, 16]; }
    if (code) { this.controller?.chord(code, this.modifiers); this.modifiers = []; }
    else this.controller?.text(this.shift ? value.toUpperCase() : value);
    this.shift = false;
  }
  private keyboardDrag(event: GestureEvent): void {
    this.keyboardX = clamp(this.keyboardOriginX + event.offsetX, 8, this.viewWidth - this.keyboardWidth() - 8);
    this.keyboardY = clamp(this.keyboardOriginY + event.offsetY, 8, Math.max(8, this.viewHeight - this.keyboardHeight - 8));
  }
  @Builder
  ResolutionMenu(modes: ResolutionMode[], displayId: number, displayKey: string) {
    Menu() {
      ForEach(modes, (mode: ResolutionMode) => {
        MenuItem({ content: resolutionLabel(mode) })
          .onClick(() => this.controller?.updateResolution(mode, displayId, displayKey))
      }, (mode: ResolutionMode) => resolutionLabel(mode))
    }
  }

  @Builder
  NetworkRow(title: string, traffic: Traffic | undefined) {
    Row({ space: 4 }) {
      Text(title).fontSize(12).minFontSize(8).maxFontSize(12).maxLines(1).fontWeight(title === tr("合计") ? 600 : 400).fontColor(MobileTheme.panelInk).width(52)
      Text(NetworkStatistics.rate(traffic?.inbound ?? -1)).fontSize(12).minFontSize(8).maxLines(1).fontColor(MobileTheme.panelInk).layoutWeight(1).textAlign(TextAlign.End)
      Text(NetworkStatistics.rate(traffic?.outbound ?? -1)).fontSize(12).minFontSize(8).maxLines(1).fontColor(MobileTheme.panelInk).layoutWeight(1).textAlign(TextAlign.End)
      Text(NetworkStatistics.loss(traffic?.loss ?? -1)).fontSize(12).fontColor(MobileTheme.panelInk).width(50).textAlign(TextAlign.End)
    }.padding({ left: 8, right: 8 }).height(32).width('100%').borderRadius(8).backgroundColor(title === tr("合计") ? '#1F7BA6FF' : Color.Transparent)
  }
  @Builder
  NetworkDetail(label: string, value: string, encrypted: boolean = false) {
    Row({ space: 4 }) {
      Text(label).fontSize(13).fontColor(MobileTheme.panelMuted).layoutWeight(1)
      if (encrypted) { MobileIcon({ name: 'lock', iconExtent: 14, color: '#4CD27A' }) }
      Text(value).fontSize(13).fontColor(encrypted ? '#4CD27A' : MobileTheme.panelInk).textAlign(TextAlign.End)
    }.width('100%').constraintSize({ minHeight: 26 })
  }
  @Builder
  NetworkCodec(label: string, value: string) {
    Row({ space: 8 }) {
      Text(label).fontSize(13).fontColor(MobileTheme.panelMuted).maxLines(1)
      Text(value).fontSize(13).fontColor(MobileTheme.panelInk).textAlign(TextAlign.End).layoutWeight(1)
        .maxLines(1).textOverflow({ overflow: TextOverflow.MARQUEE })
        .marqueeOptions({ start: true, step: 0.5, loop: -1, fromStart: true })
    }.width('100%').constraintSize({ minHeight: 26 })
  }
  // ---- 底部工具栏与深色操作面板 ----
  @Builder
  ToolButton(icon: string, label: string, active: boolean, action: () => void) {
    Column({ space: 4 }) {
      MobileIcon({ name: icon, iconExtent: 22, color: active ? '#7BA6FF' : '#D9DEE5' })
      Text(label).fontSize(12).minFontSize(8).maxFontSize(12).maxLines(1).textAlign(TextAlign.Center)
        .fontColor(active ? '#7BA6FF' : '#D9DEE5').width('100%')
    }.layoutWeight(1).height('100%').padding({ left: 2, right: 2 }).justifyContent(FlexAlign.Center)
      .accessibilityLevel('yes').accessibilityText(label).accessibilitySelected(active).onClick(action)
  }
  @Builder
  SessionToolbar() {
    Row() {
      this.ToolButton('windows_all', tr("展开所有窗口"), false, () => this.systemShortcut(0))
      this.ToolButton('desktop', tr("显示桌面"), false, () => this.systemShortcut(1))
      this.ToolButton('keyboard', tr("键盘"), this.keyboard, () => this.toggleKeyboard())
      this.ToolButton('operate', tr("操作"), this.menu !== '', () => this.togglePanel())
    }.width('100%').height(this.compact() ? 48 : 64).padding({ bottom: this.compact() ? 0 : 6 }).backgroundColor('#000000')
      .enabled(!this.shortcutManager)
  }
  @Builder
  PanelTile(icon: string, label: string, active: boolean, available: boolean, action: () => void, hint: string = '') {
    Column({ space: 8 }) {
      MobileIcon({ name: icon, iconExtent: 28, color: '#FFFFFF' })
      Text(label).fontSize(14).minFontSize(9).maxFontSize(14).maxLines(2).textAlign(TextAlign.Center).fontColor('#FFFFFF').width('100%')
    }.width(92).height(92).padding({ left: 4, right: 4 }).justifyContent(FlexAlign.Center).borderRadius(14)
      .backgroundColor(active ? MobileTheme.blue : MobileTheme.panelTile).opacity(available ? 1 : 0.45).enabled(available)
      .accessibilityLevel('yes').accessibilityText(hint ? `${label}，${hint}` : label).accessibilitySelected(active).onClick(action)
  }
  @Builder
  PanelRule() { Divider().strokeWidth(0.5).color(MobileTheme.panelLine).margin({ left: 16, right: 16 }) }
  // tone：'' 普通，'warn' 橙色（需要关注），'danger' 红色（断开）。
  @Builder
  PanelListRow(icon: string, title: string, detail: string, tone: string, action: () => void) {
    Row({ space: 14 }) {
      MobileIcon({ name: icon, iconExtent: 26, color: tone === 'warn' ? MobileTheme.orange : tone === 'danger' ? '#FF6B60' : '#FFFFFF' })
      Text(title).fontSize(18).fontColor(tone === 'warn' ? MobileTheme.orange : tone === 'danger' ? '#FF6B60' : '#FFFFFF').layoutWeight(1).maxLines(2)
      if (detail) { Text(detail).fontSize(15).fontColor(MobileTheme.panelMuted).maxLines(1) }
      MobileIcon({ name: 'chevron', iconExtent: 18, color: MobileTheme.panelMuted })
    }.width('100%').constraintSize({ minHeight: 58 }).padding({ left: 16, right: 12, top: 6, bottom: 6 })
      .accessibilityLevel('yes').accessibilityText(detail ? `${title} ${detail}` : title).onClick(action)
  }
  @Builder
  PanelToggle(icon: string, title: string, isOn: boolean, changed: (value: boolean) => void) {
    Row({ space: 14 }) {
      MobileIcon({ name: icon, iconExtent: 26, color: '#FFFFFF' })
      Text(title).fontSize(18).fontColor('#FFFFFF').layoutWeight(1).maxLines(2)
      Toggle({ type: ToggleType.Switch, isOn: isOn }).selectedColor(MobileTheme.blue).onChange(changed).accessibilityText(title)
    }.width('100%').constraintSize({ minHeight: 58 }).padding({ left: 16, right: 16, top: 6, bottom: 6 })
  }
  // 「屏幕触控 / 鼠标指针」分段控件：屏幕触控 = 绝对位置，鼠标指针 = 相对位置。
  @Builder
  PanelSegment(first: string, second: string, selection: number, changed: (index: number) => void) {
    Row({ space: 2 }) {
      Text(first).fontSize(16).fontWeight(selection === 0 ? 600 : 400).fontColor(selection === 0 ? '#FFFFFF' : '#C7CCD4')
        .textAlign(TextAlign.Center).maxLines(1).height(44).layoutWeight(1).borderRadius(10)
        .backgroundColor(selection === 0 ? MobileTheme.blue : Color.Transparent)
        .accessibilityLevel('yes').accessibilityText(first).accessibilitySelected(selection === 0).onClick(() => changed(0))
      Text(second).fontSize(16).fontWeight(selection === 1 ? 600 : 400).fontColor(selection === 1 ? '#FFFFFF' : '#C7CCD4')
        .textAlign(TextAlign.Center).maxLines(1).height(44).layoutWeight(1).borderRadius(10)
        .backgroundColor(selection === 1 ? MobileTheme.blue : Color.Transparent)
        .accessibilityLevel('yes').accessibilityText(second).accessibilitySelected(selection === 1).onClick(() => changed(1))
    }.padding(3).width('100%').height(50).backgroundColor('#2F3339').borderRadius(13)
  }
  @Builder
  PanelHeader(title: string) {
    Row({ space: 8 }) {
      MobileIconButton({ icon: 'back', label: tr("返回控制栏"), iconExtent: 40, iconSize: 22, color: MobileTheme.panelInk,
        buttonFill: MobileTheme.panelTile, action: () => this.menu = 'controls' })
      Text(title).fontSize(19).fontWeight(600).fontColor(MobileTheme.panelInk).layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      MobileIconButton({ icon: 'close', label: tr("关闭控制栏"), iconExtent: 40, iconSize: 22, color: MobileTheme.panelInk,
        buttonFill: MobileTheme.panelTile, action: () => this.menu = '' })
    }.width('100%').constraintSize({ minHeight: 44 })
  }
  @Builder
  PanelFileStatus() {
    if (this.state.transfer) { Text(this.state.transfer).fontSize(13).fontColor(MobileTheme.panelMuted).width('100%') }
    if (this.state.receivedPath) {
      Button(tr("保存收到的文件"), { type: ButtonType.Normal }).fontSize(16).fontColor('#FFFFFF').backgroundColor(MobileTheme.panelTile)
        .borderRadius(12).height(46).width('100%').onClick(() => this.controller?.saveFile())
    }
  }
  // 总览：流量行、隐私/安全提示、横向磁贴、常用开关与分组列表。
  @Builder
  PanelRoot() {
    Row({ space: 10 }) {
      MobileIcon({ name: 'data', iconExtent: 24, color: MobileTheme.panelMuted })
      Text(tr("本次连接已使用数据流量")).fontSize(16).fontColor(MobileTheme.panelMuted).layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(this.bytesText()).fontSize(17).fontColor(MobileTheme.panelMuted).maxLines(1)
    }.width('100%').constraintSize({ minHeight: 36 }).accessibilityLevel('yes')
      .accessibilityText(`${tr("本次连接已使用数据流量")} ${this.bytesText()}`).onClick(() => this.menu = 'network')
    if (this.state.privacyVisible && this.state.privacyFeedback !== '') {
      Row({ space: 10 }) {
        MobileIcon({ name: 'shield', iconExtent: 24, color: MobileTheme.orange })
        Text(tr("隐私安全状态需关注")).fontSize(16).fontColor(MobileTheme.orange).layoutWeight(1).maxLines(2)
      }.width('100%').constraintSize({ minHeight: 32 }).accessibilityLevel('yes').onClick(() => this.menu = 'security')
    }
    Scroll() {
      Row({ space: 10 }) {
        this.PanelTile('exit', tr("退出远控"), false, true,
          () => { this.release(); this.state.modal = 'disconnect'; this.menu = ''; this.keyboard = false; })
        this.PanelTile(this.state.muted ? 'muted' : 'audio', this.state.muted ? tr("静音") : tr("声音"), !this.state.muted, true, () => this.controller?.mute())
        if (this.state.privacyVisible) {
          this.PanelTile(this.state.privacyEnabled ? 'eye_off' : 'eye', this.state.privacyButtonTitle, this.state.privacyEnabled,
            this.state.ready && this.state.privacyCanToggle, () => this.controller?.togglePrivacy(), this.state.privacyStatus)
        }
        this.PanelTile('clipboard', tr("剪贴板"), false, true, () => { this.state.modal = 'clipboard'; this.menu = ''; })
        this.PanelTile('folder', tr("发送文件"), false, true, () => this.controller?.chooseFile())
        if (this.state.platform === 'windows') {
          this.PanelTile('lock', 'Ctrl+Alt+Del', false, true, () => this.controller?.sas())
        }
      }
    }.scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).width('100%')
    Text(tr("操作")).fontSize(16).fontColor(MobileTheme.panelMuted).width('100%').padding({ left: 4, top: 2 })
    Column() {
      Column() {
        this.PanelSegment(tr("屏幕触控"), tr("鼠标指针"), this.state.relative ? 1 : 0,
          (index: number) => this.controller?.setRelative(index === 1))
      }.padding(6).width('100%')
      this.PanelRule()
      this.PanelToggle('mouse', tr("虚拟鼠标"), this.mouseVisible, (value: boolean) => this.setMouseVisible(value))
    }.width('100%').backgroundColor(MobileTheme.panelCard).borderRadius(16).clip(true)
    Column() {
      this.PanelListRow('image', tr("画质"), '', '', () => this.menu = 'video')
      this.PanelRule()
      this.PanelListRow('screen', tr("屏幕"), '', '', () => this.menu = 'screen')
      this.PanelRule()
      this.PanelListRow('usb', tr("外设"), '', '', () => this.menu = 'device')
      this.PanelRule()
      this.PanelListRow('shield', tr("安全"), '', this.state.privacyVisible && this.state.privacyFeedback !== '' ? 'warn' : '', () => this.menu = 'security')
      this.PanelRule()
      this.PanelListRow('cube', tr("工具"), '', '', () => this.menu = 'tools')
      this.PanelRule()
      this.PanelListRow('grid4', tr("更多"), '', '', () => this.menu = 'more')
    }.width('100%').backgroundColor(MobileTheme.panelCard).borderRadius(16).clip(true)
    this.PanelFileStatus()
  }
  // 画质：画面质量、采集帧率、画面偏好。
  @Builder
  PanelVideo() {
    if (this.state.videoFeedback) { Text(this.state.videoFeedback).fontSize(13).fontColor(MobileTheme.panelMuted).width('100%') }
    Text(tr("画面质量")).fontSize(15).fontColor(MobileTheme.panelMuted).width('100%')
    MobileSegment({ labels: [tr("低"), tr("中"), tr("高")], selection: this.state.videoQuality, dark: true,
      available: this.state.videoSupported, changed: (i: number) => this.controller?.updateVideo(0, i) })
    Text(tr("画面采集帧率")).fontSize(15).fontColor(MobileTheme.panelMuted).width('100%')
    MobileSegment({ labels: ['30 fps', '60 fps'], selection: this.state.videoRate === 60 ? 1 : 0, dark: true,
      available: this.state.videoSupported, changed: (i: number) => this.controller?.updateVideo(1, i ? 60 : 30) })
    Text(tr("画面偏好")).fontSize(15).fontColor(MobileTheme.panelMuted).width('100%')
    MobileSegment({ labels: [tr("帧率优先"), tr("画质优先"), tr("平衡")], selection: this.state.videoSelectedPreference, dark: true,
      available: this.state.videoSupported, changed: (i: number) => this.controller?.updateVideo(2, i) })
  }
  // 屏幕：显示器切换与被控端分辨率。
  @Builder
  PanelScreen() {
    Column() {
      this.PanelListRow('display', tr("显示器"), this.state.displays.length ? `${this.state.selectedDisplay + 1}/${this.state.displays.length}` : '', '',
        () => { this.state.modal = 'displays'; this.menu = ''; })
    }.width('100%').backgroundColor(MobileTheme.panelCard).borderRadius(16).clip(true)
    Text(tr("被控端分辨率")).fontSize(15).fontColor(MobileTheme.panelMuted).width('100%')
    Button(`${this.state.resolutionCurrent} ▾`, { type: ButtonType.Normal })
      .fontSize(16).fontColor('#FFFFFF').backgroundColor(MobileTheme.panelTile).borderRadius(12)
      .width('100%').height(48).enabled(this.state.resolutionEnabled)
      .bindMenu(this.ResolutionMenu(this.state.resolutionModes, this.state.selectedDisplay, this.state.resolutionKey))
    if (this.state.resolutionFeedback) { Text(this.state.resolutionFeedback).fontSize(13).fontColor(MobileTheme.panelMuted).width('100%') }
  }
  // 外设：软键盘、快捷键管理、虚拟鼠标。
  @Builder
  PanelDevice() {
    Column() {
      this.PanelListRow('keyboard', tr("键盘"), '', '', () => this.toggleKeyboard())
      this.PanelRule()
      this.PanelListRow('sliders', tr("管理快捷键"), '', '', () => this.manageShortcuts())
      this.PanelRule()
      this.PanelToggle('mouse', tr("虚拟鼠标"), this.mouseVisible, (value: boolean) => this.setMouseVisible(value))
    }.width('100%').backgroundColor(MobileTheme.panelCard).borderRadius(16).clip(true)
  }
  // 安全：隐私屏开关与 Ctrl+Alt+Del。
  @Builder
  PanelSecurity() {
    Column() {
      if (this.state.privacyVisible) {
        Row({ space: 14 }) {
          MobileIcon({ name: this.state.privacyEnabled ? 'eye_off' : 'eye', iconExtent: 26, color: this.state.privacyEnabled ? '#7BA6FF' : '#FFFFFF' })
          Column({ space: 3 }) {
            Text(this.state.privacyButtonTitle).fontSize(18).fontColor('#FFFFFF').width('100%')
            Text(this.state.privacyStatus).fontSize(13).fontColor(MobileTheme.panelMuted).width('100%')
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        }.width('100%').constraintSize({ minHeight: 64 }).padding({ left: 16, right: 16, top: 8, bottom: 8 })
          .opacity(this.state.ready && this.state.privacyCanToggle ? 1 : 0.45).enabled(this.state.ready && this.state.privacyCanToggle)
          .accessibilityLevel('yes').accessibilitySelected(this.state.privacyEnabled)
          .accessibilityText(`${this.state.privacyButtonTitle}，${this.state.privacyStatus}`).onClick(() => this.controller?.togglePrivacy())
      }
      if (this.state.platform === 'windows') {
        if (this.state.privacyVisible) { this.PanelRule() }
        this.PanelListRow('lock', 'Ctrl+Alt+Del', '', '', () => this.controller?.sas())
      }
    }.width('100%').backgroundColor(MobileTheme.panelCard).borderRadius(16).clip(true)
    if (this.state.privacyVisible && this.state.privacyFeedback !== '') {
      Text(this.state.privacyFeedback).fontSize(14).lineHeight(20).fontColor(MobileTheme.orange).width('100%')
    }
  }
  // 工具：网络状态、剪贴板、文件传输。
  @Builder
  PanelTools() {
    Column() {
      this.PanelListRow('chart', tr("网络状态"), '', '', () => this.menu = 'network')
      this.PanelRule()
      this.PanelListRow('clipboard', tr("剪贴板"), '', '', () => { this.state.modal = 'clipboard'; this.menu = ''; })
      this.PanelRule()
      this.PanelListRow('folder', tr("发送文件"), '', '', () => this.controller?.chooseFile())
    }.width('100%').backgroundColor(MobileTheme.panelCard).borderRadius(16).clip(true)
    this.PanelFileStatus()
  }
  // 更多：统计信息开关与断开连接。
  @Builder
  PanelMore() {
    Column() {
      this.PanelToggle('info', tr("显示统计信息"), this.statsVisible, (value: boolean) => this.statsVisible = value)
      this.PanelRule()
      this.PanelListRow('exit', tr("退出远控"), '', 'danger',
        () => { this.release(); this.state.modal = 'disconnect'; this.menu = ''; this.keyboard = false; })
    }.width('100%').backgroundColor(MobileTheme.panelCard).borderRadius(16).clip(true)
  }
  @Builder
  PanelNetwork() {
    Row({ space: 4 }) {
      Text('').width(52)
      Text(tr("接收")).fontSize(12).fontColor(MobileTheme.panelMuted).layoutWeight(1).textAlign(TextAlign.End)
      Text(tr("发送")).fontSize(12).fontColor(MobileTheme.panelMuted).layoutWeight(1).textAlign(TextAlign.End)
      Text(tr("丢包率")).fontSize(12).minFontSize(8).maxFontSize(12).maxLines(2).fontColor(MobileTheme.panelMuted).width(50).textAlign(TextAlign.End)
    }.padding({ left: 8, right: 8 }).height(24).width('100%')
    Column() {
      this.NetworkRow(tr("视频"), this.controller?.network.current(this.state.networkTime)?.video)
      this.NetworkRow(tr("音频"), this.controller?.network.current(this.state.networkTime)?.audio)
      this.NetworkRow(tr("数据"), this.controller?.network.current(this.state.networkTime)?.data)
      this.NetworkRow(tr("合计"), this.controller?.network.current(this.state.networkTime)?.total)
    }.width('100%')
    Divider().strokeWidth(0.5).color(MobileTheme.panelLine).margin({ top: 2, bottom: 2 })
    this.NetworkDetail(tr("帧率"), `${this.controller?.network.fps(this.state.networkTime) ?? '—'} FPS`)
    this.NetworkDetail(tr("分辨率"), this.state.hasFrame ? `${this.state.width} × ${this.state.height}` : '—')
    this.NetworkDetail(tr("画面延时"), NetworkStatistics.delay(this.controller?.network.latency(this.state.networkTime) ?? -1))
    this.NetworkDetail(tr("连接延时（RTT）"), NetworkStatistics.delay(this.state.networkTime - (this.controller?.network.rttTime ?? 0) < 3000 ? this.controller?.network.rtt ?? -1 : -1))
    if (this.controller?.network.current(this.state.networkTime)?.mode === 0
      && this.controller?.network.report?.localEndpoint && this.controller?.network.report?.remoteEndpoint) {
      Row({ space: 4 }) {
        Text(tr("连接方式")).fontSize(13).fontColor(MobileTheme.panelMuted).layoutWeight(1)
        Text(tr("P2P 直连")).fontSize(13).fontColor('#7BA6FF')
        MobileIcon({ name: 'chevron', iconExtent: 14, color: '#7BA6FF' })
          .rotate({ angle: this.endpointsExpanded ? 90 : 0 })
      }.width('100%').constraintSize({ minHeight: 32 })
        .onClick(() => { this.endpointsExpanded = !this.endpointsExpanded; })
        .onDisAppear(() => { this.endpointsExpanded = false; })
      if (this.endpointsExpanded) {
        this.NetworkCodec(tr("本端地址"), this.controller?.network.report?.localEndpoint || '—')
        this.NetworkCodec(tr("对端地址"), this.controller?.network.report?.remoteEndpoint || '—')
      }
    } else {
      this.NetworkDetail(tr("连接方式"), this.controller?.network.mode(this.state.networkTime) ?? '—')
    }
    this.NetworkDetail(tr("媒体加密"), this.controller?.network.current(this.state.networkTime) === undefined ? '—' : this.controller?.network.report?.srtp ? tr("SRTP 已启用") : tr("未启用"), this.controller?.network.current(this.state.networkTime)?.srtp === true)
    this.NetworkCodec(tr("被控端编码器"), this.controller?.network.remoteEncoder || '—')
    this.NetworkCodec(tr("控制端解码器"), this.controller?.network.report?.decoder || '—')
  }
  @Builder
  ControlPanel() {
    Column() {
      // 面板上方的空白区域作为遮罩，点击收起面板。
      Column() {}.layoutWeight(1).width('100%').onClick(() => this.menu = '')
      Column() {
        Scroll() {
          Column({ space: 12 }) {
            if (this.menu === 'controls') { this.PanelRoot() }
            else {
              this.PanelHeader(this.panelTitle())
              if (this.menu === 'video') { this.PanelVideo() }
              else if (this.menu === 'screen') { this.PanelScreen() }
              else if (this.menu === 'device') { this.PanelDevice() }
              else if (this.menu === 'security') { this.PanelSecurity() }
              else if (this.menu === 'tools') { this.PanelTools() }
              else if (this.menu === 'more') { this.PanelMore() }
              else { this.PanelNetwork() }
            }
          }.width('100%').padding({ left: 14, right: 14, top: 16, bottom: 16 })
        }.width('100%').constraintSize({ maxHeight: this.panelMaxHeight() }).scrollBar(BarState.Off)
      }.width(Math.min(this.viewWidth, 560)).backgroundColor(MobileTheme.panel)
        .borderRadius({ topLeft: 24, topRight: 24, bottomLeft: 0, bottomRight: 0 }).backdropBlur(30)
    }.width('100%').height('100%').alignItems(HorizontalAlign.Center)
  }
  // 顶部居中的提示条：深色半透明胶囊，带关闭按钮。
  @Builder
  HintToast(text: string) {
    Row({ space: 6 }) {
      Text(text).fontSize(14).fontColor('#FFFFFF').maxLines(3).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
      Stack() { MobileIcon({ name: 'close', iconExtent: 16, color: '#FFFFFF' }) }.width(36).height(36)
        .accessibilityLevel('yes').accessibilityText(tr("关闭")).onClick(() => this.toastDismissed = text)
    }.padding({ left: 16, right: 6, top: 4, bottom: 4 }).width(Math.min(340, Math.max(120, this.viewWidth - 32)))
      .backgroundColor('#B31F2329').borderRadius(22).backdropBlur(20).border({ width: 0.75, color: '#33FFFFFF' })
      .position({ x: (this.viewWidth - Math.min(340, Math.max(120, this.viewWidth - 32))) / 2, y: 52 })
  }
  @Builder
  Keyboard() {
    Column({ space: 3 }) {
      Stack() { Row() {}.width(32).height(4).backgroundColor(MobileTheme.secondary).borderRadius(2) }
        .width('100%').height(14).accessibilityText(tr('拖动键盘'))
        .gesture(PanGesture().onActionStart(() => { this.keyboardOriginX = this.keyboardX; this.keyboardOriginY = this.keyboardY; })
          .onActionUpdate((e: GestureEvent) => this.keyboardDrag(e)))
      Row({ space: 2 }) {
        Button(this.shortcutPanel ? 'ABC' : this.computerKeyboard ? 'ABC' : '⌘', { type: ButtonType.Normal })
          .width(44).height(44).fontSize(15).padding(0).fontColor(MobileTheme.ink).backgroundColor(Color.Transparent)
          .accessibilityText(tr(this.computerKeyboard || this.shortcutPanel ? '键盘' : '电脑键盘'))
          .onClick(() => { if (this.shortcutPanel) { this.shortcutPanel = false; this.computerKeyboard = false; } else this.computerKeyboard = !this.computerKeyboard; this.modifiers = []; })
        if (this.shortcutPanel) {
          Text(tr('快捷键')).layoutWeight(1).fontSize(14).textAlign(TextAlign.Center)
        } else {
          Scroll() {
            Row({ space: 4 }) {
              ForEach(this.pinnedShortcuts, (item: RemoteShortcut) => {
                Button(item.title(), { type: ButtonType.Normal }).height(44).constraintSize({ minWidth: 44 }).fontSize(13)
                  .padding({ left: 10, right: 10 }).fontColor(MobileTheme.ink).backgroundColor(Color.Transparent)
                  .accessibilityText(`${item.title()}, ${item.chord()}`).onClick(() => this.sendShortcut(item))
              }, (item: RemoteShortcut) => item.id)
            }
          }.scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).layoutWeight(1)
        }
        Button('•••', { type: ButtonType.Normal }).width(44).height(44).padding(0).fontColor(MobileTheme.ink).backgroundColor(Color.Transparent)
          .accessibilityText(tr('更多快捷键')).onClick(() => { this.shortcutPanel = !this.shortcutPanel; this.modifiers = []; })
        MobileIconButton({ icon: 'close', label: tr('收起键盘'), iconExtent: 44, iconSize: 20, buttonFill: '#D1D6DE', action: () => { this.keyboard = false; this.modifiers = []; } })
      }.width('100%').height(44)
      if (this.shortcutPanel) {
        Column() {
          RemoteShortcutPanel({ store: this.shortcutStore, platform: RemoteShortcuts.platform(this.state.platform), revision: this.shortcutRevision,
            send: (item: RemoteShortcut) => this.sendShortcut(item), manage: () => this.manageShortcuts(), changed: () => this.refreshShortcuts() })
        }.width('100%').height(Math.min(230, Math.max(100, this.viewHeight - 88)))
      } else {
      Scroll() {
      Column({ space: 3 }) {
      ForEach(this.keyboardRows(), (row: KeyRow) => {
        Row({ space: 3 }) {
          ForEach(row.keys, (key: string) => {
            Text(this.keyboardTitle(key)).fontSize(key.length > 2 ? 11 : 14).minFontSize(8).maxFontSize(key.length > 2 ? 11 : 14).maxLines(1)
              .height(31).layoutWeight(key === 'space' ? 3 : 1).textAlign(TextAlign.Center).borderRadius(5).fontColor(MobileTheme.ink)
              .shadow({ radius: 0.5, color: '#33000000', offsetY: 1 })
              .backgroundColor((key === '⇧' && this.shift) || this.modifiers.includes(key === 'Ctrl' ? 17 : key === 'Alt' ? 18 : key === 'Win' ? 91 : -1) ? '#9BC7F7' : key.length > 1 || key === '⇧' ? '#AFB8C5' : '#FFFFFF')
              .accessibilityText(this.keyboardTitle(key)).accessibilityLevel('yes').onClick(() => this.keyboardKey(key))
          }, (key: string) => key)
        }.width('100%')
      })
      }.width('100%')
      }.width('100%').constraintSize({ maxHeight: Math.max(31, this.viewHeight - 88) }).scrollBar(BarState.Off)
      }
    }.padding(5).width(this.keyboardWidth()).backgroundColor('#D1D6DE').borderRadius(12)
      .shadow({ radius: 20, color: '#33000000', offsetY: 5 })
      .position(this.keyboardPosition())
      .onAreaChange((_old: Area, next: Area) => {
        this.keyboardHeight = Number(next.height);
        this.viewport.setKeyboardBounds({ x: Number(next.position.x), y: Number(next.position.y),
          width: Number(next.width), height: this.keyboardHeight });
        this.applyViewport();
      })
      .onDisAppear(() => { this.viewport.setKeyboardBounds(); this.applyViewport(); })
  }
  // 虚拟鼠标按键：圆形深灰底，鼠标图标对应一侧为品牌蓝，按下时底色提亮。
  @Builder
  MouseButton(button: number) {
    Stack() {
      MobileIcon({ name: 'mbody', iconExtent: 30, color: '#B8BDC6' })
      MobileIcon({ name: button === 0 ? 'mhl' : 'mhr', iconExtent: 30, color: MobileTheme.blue })
    }.width(52).height(52).borderRadius(26)
      .backgroundColor(button === 0 && this.leftHeld || button === 2 && this.rightHeld ? '#4A5778' : '#2C2E33')
      .accessibilityText(button === 0 ? tr("鼠标左键，按住拖动") : tr("鼠标右键，按住拖动"))
      .onTouch((event: TouchEvent) => this.barTouch(event, button))
  }
  @Builder
  MouseBar() {
    Column() {
      Stack() { Row() {}.width(28).height(3).borderRadius(2).backgroundColor('#5F656E') }
        .width('100%').height(20).accessibilityText(tr('拖动虚拟鼠标'))
        .gesture(PanGesture().onActionStart(() => { this.mouseDragOrigin = this.mousePosition(); })
          .onActionUpdate((event: GestureEvent) => this.dragMouseBar(event)))
      Row({ space: 10 }) {
        this.MouseButton(0)
        this.MouseButton(2)
        Stack() {
          Stack() {
            MobileIcon({ name: 'wheel', iconExtent: 28, color: MobileTheme.blue })
          }.width(34).height(52).borderRadius(10).backgroundColor('#DADDE3').translate({ y: this.wheelOffset - 4 })
        }.width(44).height(mouseWheelHeight).borderRadius(14).backgroundColor('#1E2024').clip(true)
          .accessibilityText(tr("滚轮，上下滑动"))
          .onTouch((event: TouchEvent) => this.barTouch(event, 1))
      }.height(mouseWheelHeight).alignItems(VerticalAlign.Center)
    }.width(mouseBarWidth).height(mouseBarHeight).position(this.mousePosition())
  }
  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column() {
        Stack({ alignContent: Alignment.TopStart }) {
          XComponent({ id: 'mobileVideo', type: XComponentType.SURFACE, controller: this.surface })
            .width(this.videoWidth).height(this.videoHeight).position({ x: this.videoLeft, y: this.videoTop })
            .scale({ x: this.zoom, y: this.zoom }).onLoad(() => this.controller?.surface(this.surface.getXComponentSurfaceId(), this.surface))
            .onDestroy(() => this.controller?.surface('0'))
          if (!this.state.hasFrame) {
            Column({ space: 12 }) {
              LoadingProgress().width(32).height(32).color(Color.White)
              Text(tr("等待远端画面…")).fontSize(14).fontColor(Color.White)
            }.padding(20).constraintSize({ minWidth: 200 }).backgroundColor('#B0202024').borderRadius(14)
              .position({ x: (this.viewWidth - 200) / 2, y: (this.viewHeight - 104) / 2 }).hitTestBehavior(HitTestMode.None)
          }
          Column() {}.width('100%').height('100%').focusable(!this.shortcutManager).enabled(!this.shortcutManager).defaultFocus(true)
            .onTouch((e: TouchEvent) => this.touch(e)).onMouse((e: MouseEvent) => this.physicalMouse(e))
            .onAxisEvent((event: AxisEvent) => { const delta = event.getVerticalAxisValue(); if (delta) this.mouse.scroll(-delta); })
            .onKeyEvent((e: KeyEvent) => { if (this.shortcutManager) return false; if (e.type === KeyType.Down || e.type === KeyType.Up) { this.controller?.physicalKey(e.keyCode, e.type === KeyType.Down); return true; } return false; })
            .onBlur(() => this.controller?.release())
            .accessibilityText(tr("远程桌面：轻触点击、长按右键、双指捏合缩放、放大后双指拖动画面，原始比例下双指滚动"))
          MobileIcon({ name: 'cursor', iconExtent: 24, color: '#000000' })
            .position({ x: this.cursorX - 1, y: this.cursorY - 1 }).hitTestBehavior(HitTestMode.None)
          if (this.statsVisible) {
            Text(this.statsText()).fontSize(12).lineHeight(17).fontFamily('monospace').fontColor('#F2F2F2')
              .position({ x: 14, y: 14 }).hitTestBehavior(HitTestMode.None).accessibilityLevel('no')
          }
          if (this.state.privacyFeedback !== '' && this.state.privacyFeedback !== this.toastDismissed && this.menu === '') { this.HintToast(this.state.privacyFeedback) }
          if (this.keyboard) { this.Keyboard() }
          if (this.mouseVisible && this.state.hasFrame) { this.MouseBar() }
          if (this.menu) { this.ControlPanel() }
        }.width('100%').layoutWeight(1).backgroundColor(Color.Black).clip(true)
          .onAreaChange((_old: Area, next: Area) => {
            this.release(); this.viewWidth = Number(next.width); this.viewHeight = Number(next.height); this.fit();
            this.keyboardX = clamp(this.keyboardX, 8, this.viewWidth - this.keyboardWidth() - 8);
          })
        this.SessionToolbar()
      }.width('100%').height('100%').backgroundColor(Color.Black)
        .onAreaChange((_old: Area, next: Area) => { this.totalHeight = Number(next.height); })
      if (this.shortcutManager) {
        RemoteShortcutManager({ store: this.shortcutStore, platform: RemoteShortcuts.platform(this.state.platform),
          changed: () => this.refreshShortcuts(), close: () => { this.shortcutManager = false; this.refreshShortcuts(); } })
      }
    }.width('100%').height('100%').backgroundColor(Color.Black)
  }
}
