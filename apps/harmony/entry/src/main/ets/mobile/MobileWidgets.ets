import { tr } from './Localization';
import { LengthMetricsUnit } from '@kit.ArkUI';

export class MobileTheme {
  static readonly background: string = '#EEF2F7';
  static readonly ink: string = '#1F2329';
  static readonly secondary: string = '#737378';
  static readonly line: string = '#E2E2E7';
  static readonly blue: string = '#3A7BFC';
  static readonly red: string = '#FF3B30';
  static readonly green: string = '#248A3D';
  // 在线状态圆点（纯装饰，文字仍用对比度更高的 green）。
  static readonly online: string = '#2BC36B';
  static readonly orange: string = '#FF8A1F';
  // 会话页深色操作面板配色。
  static readonly panel: string = '#EB2B2F36';
  static readonly panelTile: string = '#4A4F57';
  static readonly panelCard: string = '#42464E';
  static readonly panelInk: string = '#F2F4F7';
  static readonly panelMuted: string = '#9AA1AD';
  static readonly panelLine: string = '#26FFFFFF';
}
// Vector geometry follows Android MobileUi.Icon; no font-dependent emoji glyphs.
@Component
export struct MobileIcon {
  @Prop @Watch('draw') name: string = 'info';
  @Prop @Watch('draw') color: string = MobileTheme.ink;
  iconExtent: number = 22;
  private context: CanvasRenderingContext2D = new CanvasRenderingContext2D(new RenderingContextSettings(true), LengthMetricsUnit.PX);
  private paths(): string[] {
    switch (this.name) {
      case 'cursor': return ['M1 1L1 13L5 10L9 17L12 15L8 9L15 9Z'];
      case 'folder': return ["M2 19V5h7l3 3h10v11z"];
      case 'keyboard': return ["M5.0 5.0H19.0Q22.0 5.0 22.0 8.0V16.0Q22.0 19.0 19.0 19.0H5.0Q2.0 19.0 2.0 16.0V8.0Q2.0 5.0 5.0 5.0Z", "M6 9h.01M10 9h.01M14 9h.01M18 9h.01M6 12h.01M10 12h.01M14 12h.01M18 12h.01M7 16h10"];
      case 'envelope': return ["M4.0 5.0H20.0Q22.0 5.0 22.0 7.0V17.0Q22.0 19.0 20.0 19.0H4.0Q2.0 19.0 2.0 17.0V7.0Q2.0 5.0 4.0 5.0Z", "M3 6l9 7 9-7"];
      case 'settings': return ["M9.807,4.828L10.264,2.152L13.736,2.152L14.193,4.828L15.521,5.378L17.736,3.808L20.192,6.264L18.622,8.479L19.172,9.807L21.848,10.264L21.848,13.736L19.172,14.193L18.622,15.521L20.192,17.736L17.736,20.192L15.521,18.622L14.193,19.172L13.736,21.848L10.264,21.848L9.807,19.172L8.479,18.622L6.264,20.192L3.808,17.736L5.378,15.521L4.828,14.193L2.152,13.736L2.152,10.264L4.828,9.807L5.378,8.479L3.808,6.264L6.264,3.808L8.479,5.378Z", "M8.8 12.0a3.2 3.2 0 1 0 6.4 0a3.2 3.2 0 1 0 -6.4 0"];
      case 'refresh': return ["M19.5 8A8 8 0 1 0 20 15M20 3v6h-6"];
      case 'chart': return ["M3 3v18h19M7 17v-4M12 17V8M18 17V4"];
      case 'arrow': return ["M4 12h16M14 6l6 6-6 6"];
      case 'muted': return ["M3 9h4l5-5v16l-5-5H3zM16 9l6 6m0-6-6 6"];
      case 'history': return ["M5.5 5.5a8.5 8.5 0 1 1-1 12M3 4v6h6M12 7v6l4 2"];
      case 'unlock': return ["M7.0 10.0H17.0Q19.0 10.0 19.0 12.0V20.0Q19.0 22.0 17.0 22.0H7.0Q5.0 22.0 5.0 20.0V12.0Q5.0 10.0 7.0 10.0Z", "M8 10V6a4 4 0 0 1 7.5-2M12 15v2"];
      case 'check': return ["M5 12l4 4L19 6"];
      case 'info': return ["M3.0 12.0a9.0 9.0 0 1 0 18.0 0a9.0 9.0 0 1 0 -18.0 0", "M12 10v7M12 6h.01"];
      case 'display': return ["M4.0 3.0H20.0Q22.0 3.0 22.0 5.0V15.0Q22.0 17.0 20.0 17.0H4.0Q2.0 17.0 2.0 15.0V5.0Q2.0 3.0 4.0 3.0Z", "M12 17v4M7 21h10"];
      case 'lock': return ["M7.0 10.0H17.0Q19.0 10.0 19.0 12.0V20.0Q19.0 22.0 17.0 22.0H7.0Q5.0 22.0 5.0 20.0V12.0Q5.0 10.0 7.0 10.0Z", "M8 10V6a4 4 0 0 1 8 0v4M12 15v2"];
      case 'eye': return ["M2 12c5-9 15-9 20 0-5 9-15 9-20 0z", "M9.0 12.0a3.0 3.0 0 1 0 6.0 0a3.0 3.0 0 1 0 -6.0 0"];
      case 'mouse_left': return ["M5 12v-3a7 7 0 0 1 7-7v10z", "M12.0 2.0H12.0Q19.0 2.0 19.0 9.0V15.0Q19.0 22.0 12.0 22.0H12.0Q5.0 22.0 5.0 15.0V9.0Q5.0 2.0 12.0 2.0Z", "M12 2v10M5 12h14"];
      case 'sliders': return ["M3 6h3m4 0h11M3 12h10m4 0h4M3 18h3m4 0h11", "M6.0 6.0a2.0 2.0 0 1 0 4.0 0a2.0 2.0 0 1 0 -4.0 0", "M13.0 12.0a2.0 2.0 0 1 0 4.0 0a2.0 2.0 0 1 0 -4.0 0", "M6.0 18.0a2.0 2.0 0 1 0 4.0 0a2.0 2.0 0 1 0 -4.0 0"];
      case 'close': return ["M6 6l12 12M18 6L6 18"];
      case 'eye_off': return ["M3 3l18 18M10 5c5-1 9 3 12 7a21 21 0 0 1-4 5M6 6a22 22 0 0 0-4 6c5 8 11 9 16 5M10 10a3 3 0 0 0 4 4"];
      case 'chevron': return ["M9 5l7 7-7 7"];
      case 'back': return ["M15 4l-8 8 8 8"];
      case 'mouse': return ["M12.0 2.0H12.0Q19.0 2.0 19.0 9.0V15.0Q19.0 22.0 12.0 22.0H12.0Q5.0 22.0 5.0 15.0V9.0Q5.0 2.0 12.0 2.0Z", "M12 3v7"];
      case 'clipboard': return ["M8 4H6a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V6a2 2 0 0 0-2-2h-2", "M10.0 2.0H14.0Q16.0 2.0 16.0 4.0V5.0Q16.0 7.0 14.0 7.0H10.0Q8.0 7.0 8.0 5.0V4.0Q8.0 2.0 10.0 2.0Z"];
      case 'audio': return ["M3 9h4l5-5v16l-5-5H3zM17 6a8 8 0 0 1 0 12M15 9a4 4 0 0 1 0 6"];
      case 'mouse_right': return ["M12 2a7 7 0 0 1 7 7v3h-7z", "M12.0 2.0H12.0Q19.0 2.0 19.0 9.0V15.0Q19.0 22.0 12.0 22.0H12.0Q5.0 22.0 5.0 15.0V9.0Q5.0 2.0 12.0 2.0Z", "M12 2v10M5 12h14"];
      case 'user': return ["M8.0 8.0a4.0 4.0 0 1 0 8.0 0a4.0 4.0 0 1 0 -8.0 0", "M4 21v-1a6 6 0 0 1 6-6h4a6 6 0 0 1 6 6v1"];
      case 'key': return ["M2.0 8.0a5.0 5.0 0 1 0 10.0 0a5.0 5.0 0 1 0 -10.0 0", "M10.5 11.5L19 20m-4-4 3-3m0 6 3-3M6 7h.01"];
      case 'chevron_up': return ["M5 15l7-7 7 7"];
      case 'chevron_down': return ["M5 9l7 7 7-7"];
      case 'devices': return ["M4.0 4.0H15.0Q17.0 4.0 17.0 6.0V14.0Q17.0 16.0 15.0 16.0H4.0Q2.0 16.0 2.0 14.0V6.0Q2.0 4.0 4.0 4.0Z", "M9.5 16v4M6.5 20h6", "M19.0 9.0H21.0Q22.0 9.0 22.0 10.0V19.0Q22.0 20.0 21.0 20.0H19.0Q18.0 20.0 18.0 19.0V10.0Q18.0 9.0 19.0 9.0Z"];
      case 'remote': return ["M4 4H10V10H4Z", "M14 14H20V20H14Z", "M14 6H17Q20 6 20 9V10", "M10 18H7Q4 18 4 15V14"];
      case 'windows_all': return ["M4.0 4.0H20.0Q21.0 4.0 21.0 5.0V19.0Q21.0 20.0 20.0 20.0H4.0Q3.0 20.0 3.0 19.0V5.0Q3.0 4.0 4.0 4.0Z", "M3 12H21M9 4V20M15 4V20"];
      case 'desktop': return ["M4.0 4.0H20.0Q21.0 4.0 21.0 5.0V17.0Q21.0 18.0 20.0 18.0H4.0Q3.0 18.0 3.0 17.0V5.0Q3.0 4.0 4.0 4.0Z", "M8 21H16M12 18V21", "M7 8h.01M7 11h.01M10.5 8h.01M10.5 11h.01"];
      case 'operate': return ["M7 3H17Q21 3 21 7Q21 11 17 11H7Q3 11 3 7Q3 3 7 3Z", "M5 7a2 2 0 1 0 4 0a2 2 0 1 0 -4 0", "M7 13H17Q21 13 21 17Q21 21 17 21H7Q3 21 3 17Q3 13 7 13Z", "M15 17a2 2 0 1 0 4 0a2 2 0 1 0 -4 0"];
      case 'exit': return ["M10 4H6Q4 4 4 6V18Q4 20 6 20H10", "M10 12H21M17 8L21 12L17 16"];
      case 'data': return ["M3 12a9 9 0 1 0 18 0a9 9 0 1 0 -18 0", "M9 17V8M6.5 10.5L9 8L11.5 10.5", "M15 7V16M12.5 13.5L15 16L17.5 13.5"];
      case 'shield': return ["M12 3L20 6V12Q20 18 12 21Q4 18 4 12V6Z", "M13 8L10 13H14L11 17"];
      case 'image': return ["M5.0 4.0H19.0Q21.0 4.0 21.0 6.0V18.0Q21.0 20.0 19.0 20.0H5.0Q3.0 20.0 3.0 18.0V6.0Q3.0 4.0 5.0 4.0Z", "M3 17L9 11L14 16L16.5 13.5L21 18", "M14.5 8.5h.01"];
      case 'screen': return ["M6.0 5.0H18.0Q21.0 5.0 21.0 8.0V16.0Q21.0 19.0 18.0 19.0H6.0Q3.0 19.0 3.0 16.0V8.0Q3.0 5.0 6.0 5.0Z"];
      case 'usb': return ["M12 4V19", "M10 19a2 2 0 1 0 4 0a2 2 0 1 0 -4 0", "M12 14L7 11V8", "M12 11L17 9V7", "M5.5 5.5H8.5V8.5H5.5Z", "M15 5a2 2 0 1 0 4 0a2 2 0 1 0 -4 0"];
      case 'cube': return ["M12 3L20 7.5V16.5L12 21L4 16.5V7.5Z", "M4 7.5L12 12L20 7.5M12 12V21"];
      case 'grid4': return ["M5.0 4.0H9.0Q10.0 4.0 10.0 5.0V9.0Q10.0 10.0 9.0 10.0H5.0Q4.0 10.0 4.0 9.0V5.0Q4.0 4.0 5.0 4.0Z", "M15.0 4.0H19.0Q20.0 4.0 20.0 5.0V9.0Q20.0 10.0 19.0 10.0H15.0Q14.0 10.0 14.0 9.0V5.0Q14.0 4.0 15.0 4.0Z", "M5.0 14.0H9.0Q10.0 14.0 10.0 15.0V19.0Q10.0 20.0 9.0 20.0H5.0Q4.0 20.0 4.0 19.0V15.0Q4.0 14.0 5.0 14.0Z", "M15.0 14.0H19.0Q20.0 14.0 20.0 15.0V19.0Q20.0 20.0 19.0 20.0H15.0Q14.0 20.0 14.0 19.0V15.0Q14.0 14.0 15.0 14.0Z"];
      case 'win_logo': return ["M7 7H11.2V11.2H7Z", "M12.8 7H17V11.2H12.8Z", "M7 12.8H11.2V17H7Z", "M12.8 12.8H17V17H12.8Z"];
      case 'mbody': return ["M12 2Q19 2 19 9V15Q19 22 12 22Q5 22 5 15V9Q5 2 12 2Z"];
      case 'mhl': return ["M12 2Q5 2 5 9V12H12Z"];
      case 'mhr': return ["M12 2Q19 2 19 9V12H12Z"];
      case 'wheel': return ["M7.5 9L12 4.5L16.5 9Z", "M7.5 15L12 19.5L16.5 15Z", "M9.5 12a2.5 2.5 0 1 0 5 0a2.5 2.5 0 1 0 -5 0"];
      default: return ['M12 10v7M12 6h.01'];
    }
  }
  // 纯填充类图标（鼠标按键高亮、滚轮指示、Windows 标志）不描边，避免外扩。
  private fillOnly(): boolean {
    return this.name === 'mbody' || this.name === 'mhl' || this.name === 'mhr' || this.name === 'wheel' || this.name === 'win_logo';
  }
  private draw(): void {
    const ctx = this.context;
    // SVG path coordinates are pixels. Scale both geometry and stroke from the
    // 24-unit viewport into physical pixels, including the display density.
    const extent = this.getUIContext().vp2px(this.iconExtent);
    ctx.clearRect(0, 0, extent, extent); ctx.save(); ctx.scale(extent / 24, extent / 24);
    ctx.strokeStyle = this.color; ctx.fillStyle = this.color; ctx.lineWidth = 1.7; ctx.lineCap = 'round'; ctx.lineJoin = 'round';
    this.paths().forEach((data: string, index: number) => {
      const path = new Path2D(data, LengthMetricsUnit.PX);
      if (this.fillOnly()) { ctx.fill(path); return; }
      if (this.name === 'cursor') { ctx.fillStyle = '#FFFFFF'; ctx.lineWidth = 1.5; ctx.fill(path); }
      if (index === 0 && (this.name === 'mouse_left' || this.name === 'mouse_right')) ctx.fill(path);
      ctx.stroke(path);
    });
    ctx.restore();
  }
  build() {
    Canvas(this.context).width(this.iconExtent).height(this.iconExtent).onReady(() => this.draw())
      .hitTestBehavior(HitTestMode.None).accessibilityLevel('no')
  }
}
@Component
export struct MobileIconButton {
  @Prop icon: string = 'close';
  @Prop label: string = '';
  iconExtent: number = 40;
  iconSize: number = 22;
  color: string = MobileTheme.ink;
  buttonFill: string = '#FFFFFF';
  action: () => void = () => {};
  build() {
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      MobileIcon({ name: this.icon, iconExtent: this.iconSize, color: this.color })
    }.width(this.iconExtent).height(this.iconExtent).padding(0).borderRadius(10).backgroundColor(this.buttonFill)
      .accessibilityText(this.label).onClick(this.action)
  }
}
@Component
export struct MobilePrimaryButton {
  label: string = tr("连接");
  @Prop available: boolean = true;
  arrow: boolean = false;
  buttonHeight: number = 48;
  action: () => void = () => {};
  build() {
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      Row({ space: 8 }) {
        Text(this.label).fontSize(16).minFontSize(11).maxFontSize(16).maxLines(2).textAlign(TextAlign.Center).fontWeight(600).fontColor(Color.White)
        if (this.arrow) { MobileIcon({ name: 'arrow', iconExtent: 18, color: '#FFFFFF' }) }
      }.justifyContent(FlexAlign.Center).width('100%')
    }.height(this.buttonHeight).width('100%').padding({ left: 12, right: 12 }).borderRadius(12)
      .linearGradient({ angle: 135, colors: [[MobileTheme.blue, 0], ['#1F61C7', 1]] })
      .enabled(this.available).opacity(this.available ? 1 : 0.45).accessibilityText(this.label).onClick(this.action)
  }
}
@Component
export struct MobileSegment {
  labels: string[] = [];
  @Prop @Watch('selectionChanged') selection: number = 0;
  @Prop available: boolean = true;
  // 深色面板内使用：深灰底、品牌蓝选中块、白色文字。
  dark: boolean = false;
  changed: (index: number) => void = () => {};
  @State private selected: number = 0;
  @State private viewWidth: number = 1;
  aboutToAppear(): void { this.selected = this.selection; }
  private selectionChanged(): void { this.getUIContext().animateTo({ duration: 200, curve: Curve.EaseInOut }, () => this.selected = this.selection); }
  build() {
    Stack({ alignContent: Alignment.Start }) {
      Row() {}.width(Math.max(0, this.viewWidth - 4) / Math.max(1, this.labels.length)).height(28)
        .backgroundColor(this.dark ? MobileTheme.blue : Color.White).borderRadius(7).shadow({ radius: this.dark ? 0 : 2, color: '#18000000', offsetY: 1 }).translate({ x: 2 + this.selected * Math.max(0, this.viewWidth - 4) / Math.max(1, this.labels.length) })
      Row() {
        ForEach(this.labels, (label: string, index: number) => {
          Text(label).fontSize(12).minFontSize(9).maxFontSize(12).maxLines(2).fontWeight(this.selection === index ? 600 : 400).fontColor(this.dark ? '#FFFFFF' : MobileTheme.ink)
            .textAlign(TextAlign.Center).height(32).layoutWeight(1).enabled(this.available)
            .accessibilityLevel('yes').accessibilityText(label).accessibilitySelected(this.selection === index)
            .onClick(() => this.changed(index))
        }, (label: string) => label)
      }.padding({ left: 2, right: 2 }).width('100%')
    }.height(32).width('100%').backgroundColor(this.dark ? '#2F3339' : '#E9E9EE').borderRadius(9).opacity(this.available ? 1 : 0.5)
      .onAreaChange((_old: Area, next: Area) => this.viewWidth = Number(next.width))
  }
}
// 设备卡片/列表使用的平台小图标：在线为品牌蓝方块，离线为灰色。
@Component
export struct PlatformBadge {
  @Prop platform: string = '';
  @Prop online: boolean = true;
  badgeSize: number = 22;
  build() {
    Stack() {
      MobileIcon({ name: this.platform === 'windows' ? 'win_logo' : 'display', iconExtent: this.platform === 'windows' ? this.badgeSize : this.badgeSize - 6, color: '#FFFFFF' })
    }.width(this.badgeSize).height(this.badgeSize).borderRadius(6).backgroundColor(this.online ? MobileTheme.blue : '#B7BDC7')
  }
}
// 首页底部悬浮的胶囊 TabBar：半透明白底，选中项为浅蓝胶囊高亮。
@Component
export struct MobileTabBar {
  titles: string[] = [];
  icons: string[] = [];
  @Prop selected: number = 0;
  // 需要显示红点的 tab 序号，-1 表示没有。
  @Prop dot: number = -1;
  changed: (index: number) => void = () => {};
  build() {
    Row() {
      ForEach(this.titles, (title: string, index: number) => {
        Stack({ alignContent: Alignment.Top }) {
          Column({ space: 2 }) {
            MobileIcon({ name: this.icons[index], iconExtent: 24, color: this.selected === index ? MobileTheme.blue : '#4A5565' })
            Text(title).fontSize(11).minFontSize(8).maxFontSize(11).maxLines(1).textAlign(TextAlign.Center)
              .fontWeight(this.selected === index ? 600 : 400).fontColor(this.selected === index ? MobileTheme.blue : '#4A5565')
          }.width('100%').height('100%').justifyContent(FlexAlign.Center)
          if (this.dot === index) {
            Row() {}.width(8).height(8).borderRadius(4).backgroundColor(MobileTheme.red).margin({ top: 5, left: 22 }).hitTestBehavior(HitTestMode.None)
          }
        }.layoutWeight(1).height(52).borderRadius(26).backgroundColor(this.selected === index ? '#2A3A7BFC' : Color.Transparent)
          .accessibilityLevel('yes').accessibilityText(title).accessibilitySelected(this.selected === index)
          .onClick(() => this.changed(index))
      }, (title: string, index: number) => `${index}:${title}:${this.selected === index}`)
    }.padding(6).height(64).width('86%').constraintSize({ maxWidth: 330 }).backgroundColor('#EBFFFFFF').borderRadius(32)
      .border({ width: 0.75, color: '#D7DEE8' }).backdropBlur(20).shadow({ radius: 16, color: '#1A000000', offsetY: 6 })
  }
}
