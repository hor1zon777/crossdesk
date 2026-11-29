import SwiftUI
import UIKit
import UniformTypeIdentifiers

private enum RemoteKeyboardPalette {
    static let background = adaptive(light: .systemGray4,
                                     dark: .secondarySystemBackground)
    static let characterKey = adaptive(light: .white,
                                       dark: UIColor(white: 0.36, alpha: 1))
    static let specialKey = adaptive(light: .systemGray2,
                                     dark: UIColor(white: 0.22, alpha: 1))
    static let pressedKey = adaptive(light: .systemGray3,
                                     dark: UIColor(white: 0.48, alpha: 1))
    static let keyText = Color(uiColor: .label)
    static let keyShadow = Color.black.opacity(0.3)

    private static func adaptive(light: UIColor, dark: UIColor) -> Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
    }
}

private enum RemoteKeyboardMetrics {
    static let keySpacing: CGFloat = 5
    static let rowSpacing: CGFloat = 6
    static let cornerRadius: CGFloat = 7
    static let panelPadding: CGFloat = 6
}

private enum RemoteKeyboardMode: String {
    case system
    case computer
    case shortcuts
}

private struct RemoteViewportState: Equatable {
    var scale: CGFloat = 1
    var offset = CGSize.zero
}

private extension EnvironmentValues {
    var hasVerticalSystemBar: Bool {
        // The vertical bar environment value ships with the iOS 27.1 SDK.
        #if canImport(SwiftUI, _version: 8.0.85)
        if #available(iOS 27.1, *) { return toolbarVerticalEdge != nil }
        #endif
        return false
    }
}

struct RemoteSessionView: View {
    @ObservedObject var session: RemoteSessionModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.hasVerticalSystemBar) private var hasVerticalSystemBar
    @State private var mouseInput = RemoteMouseInput()
    @State private var virtualMouseVisible = true
    @State private var virtualMouseCenter: CGPoint?
    @StateObject private var systemKeyboardContext = RemoteKeyboardInputContext()
    @StateObject private var keyboardGeometry = RemoteKeyboardGeometry()
    @StateObject private var shortcutStore = RemoteShortcutStore()
    @State private var shortcutManagerVisible = false
    @State private var shortcutManagerPlatform = "unknown"
    @State private var previousKeyboardMode: RemoteKeyboardMode = .computer
    @State private var keyboardInputVisible = false
    @State private var keyboardMode: RemoteKeyboardMode = .system
    @State private var animateSystemKeyboardPresentation = true
    @State private var waitingForSystemKeyboard = false
    @State private var viewport = RemoteViewportState()
    @State private var showingFileImporter = false
    @State private var disconnectConfirmationVisible = false
    @State private var cursorPosition: CGPoint?
    @State private var statusMenuVisible = false
    @State private var statusOrbCenter: CGPoint?
    @GestureState private var statusOrbDragTranslation = CGSize.zero
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var toastMessage: String?
    @State private var toastToken = 0
    // 统计信息里的连接时长从会话页出现时开始计时。
    @State private var sessionStartedAt = Date()

    var body: some View {
        let isPhone = UIDevice.current.userInterfaceIdiom == .phone
        let videoEdges: Edge.Set = hasVerticalSystemBar ? .all : (isPhone ? .bottom : [])
        ZStack {
            Color.black.ignoresSafeArea()
            GeometryReader { proxy in
                ZStack(alignment: .topLeading) {
                    if let videoRect = RemoteVideoGeometry.aspectFitRect(
                        containerSize: proxy.size,
                        videoSize: session.displayGeometrySize
                    ) {
                        ZStack(alignment: .topLeading) {
                            NativeVideoView(
                                pixelBuffer: session.pixelBuffer,
                                frameID: session.currentVideoFrameID,
                                captureUptime: session.frameCaptureUptime,
                                onFrameSubmitted: session.recordVideoFrameSubmission,
                                pictureInPicture: session.pictureInPicture
                            )

                            if let cursorPosition,
                               session.pixelBuffer != nil {
                                RemoteCursorOverlay(
                                    normalizedPosition: cursorPosition,
                                    normalizedVisualOffset:
                                        session.remoteCursorVisualOffset,
                                    contentSize: videoRect.size,
                                    viewportScale: viewport.scale,
                                    shape: visibleCursorShape
                                )
                                .allowsHitTesting(false)
                            }
                        }
                            .frame(width: videoRect.width,
                                   height: videoRect.height)
                            .position(x: videoRect.midX, y: videoRect.midY)
                            .scaleEffect(viewport.scale, anchor: .center)
                            .offset(viewport.offset)
                    }

                    RemoteTouchInputView(
                        mouseInput: mouseInput,
                        keyboardGeometry: keyboardInputVisible ? keyboardGeometry : nil,
                        videoSize: session.displayGeometrySize,
                        controlMode: session.mouseControlMode,
                        remoteCursorPosition: session.remoteCursorPosition,
                        remoteCursorPositionRevision: session.remoteCursorPositionRevision,
                        viewportScale: viewport.scale,
                        viewportOffset: viewport.offset,
                        viewportChanged: { scale, offset in
                            // Scale and offset describe one affine transform.
                            // Publish them atomically so all layers observe the
                            // same viewport.
                            viewport = RemoteViewportState(scale: scale,
                                                           offset: offset)
                        },
                        move: { x, y in
                            mouseInput.position(x: x, y: y)
                            cursorPosition = CGPoint(x: CGFloat(x), y: CGFloat(y))
                            session.bridge.sendPointer(x: x, y: y, action: .move)
                        },
                        leftDown: { x, y in
                            mouseInput.position(x: x, y: y)
                            mouseInput.setGestureLeft(true)
                        },
                        leftUp: { x, y in
                            mouseInput.position(x: x, y: y)
                            mouseInput.setGestureLeft(false)
                        },
                        rightClick: { x, y in
                            systemKeyboardContext.remoteFocusWillChange()
                            session.bridge.sendPointer(x: x, y: y, action: .rightDown)
                            session.bridge.sendPointer(x: x, y: y, action: .rightUp)
                        },
                        scroll: { x, y, dx, dy in
                            mouseInput.position(x: x, y: y)
                            cursorPosition = CGPoint(x: CGFloat(x), y: CGFloat(y))
                            session.bridge.sendScrollX(x, y: y,
                                                       deltaX: dx, deltaY: dy)
                        }
                    )
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .allowsHitTesting(session.pixelBuffer != nil)

                }
                .frame(width: proxy.size.width, height: proxy.size.height)
                .clipped()
            }
            // Remote pointer coordinates are measured from the left edge of the video.
            .environment(\.layoutDirection, .leftToRight)
            // Video and input can use the home indicator area together.
            // Floating controls still use the safe area around the display cutout.
            .ignoresSafeArea(.container, edges: videoEdges)
            .ignoresSafeArea(.keyboard)
            .transaction { transaction in
                transaction.animation = nil
                transaction.disablesAnimations = true
            }

            if session.pixelBuffer == nil {
                VStack(spacing: 12) {
                    ProgressView()
                        .tint(.white)
                    Text(session.videoStatus)
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.white)
                }
                .padding(20)
                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 14))
                .allowsHitTesting(true)
            }

            if keyboardInputVisible {
                ZStack {
                    if keyboardMode == .system {
                        RemoteSystemKeyboard(session: session,
                            inputContext: systemKeyboardContext,
                            geometry: keyboardGeometry,
                            animatePresentation: animateSystemKeyboardPresentation,
                            didPresent: { waitingForSystemKeyboard = false },
                            shortcuts: shortcutStore.pinned(platform: session.remotePlatform.rawValue),
                            sendShortcut: session.sendShortcut,
                            showShortcuts: { previousKeyboardMode = .shortcuts; keyboardMode = .shortcuts },
                            switchKeyboard: { keyboardMode = .computer },
                            dismiss: { keyboardInputVisible = false })
                    }
                    if keyboardMode != .system || waitingForSystemKeyboard {
                        dockedKeyboard
                    }
                }
                .zIndex(20)
            }

            floatingStatusControls
                .zIndex(30)

            if session.isConnected && session.privacyScreen.unlockNotice {
                privacyUnlockOverlay.zIndex(60)
            }
            if disconnectConfirmationVisible {
                disconnectConfirmationOverlay
                    .zIndex(50)
            }
        }
        .statusBarHidden(isPhone || hasVerticalSystemBar)
        .persistentSystemOverlays(isPhone ? .hidden : .automatic)
        .alert(NSLocalizedString("升级提示", comment: ""), isPresented: Binding(
            get: { !session.privacyScreen.unlockNotice && session.remoteUpdateMessage != nil },
            set: { if !$0 && !session.privacyScreen.unlockNotice { session.dismissRemoteUpdate() } }
        )) {
            Button(NSLocalizedString("知道了", comment: ""), role: .cancel) { session.dismissRemoteUpdate() }
        } message: {
            Text(session.remoteUpdateMessage ?? "")
        }
        .onValueChange(of: session.privacyScreen.unlockNotice) { visible in
            if visible {
                mouseInput.releaseAll()
                keyboardInputVisible = false
                shortcutManagerVisible = false
            }
        }
        .onAppear {
            mouseInput.send = { x, y, flag, wheel in
                cursorPosition = CGPoint(x: CGFloat(x), y: CGFloat(y))
                if flag == 1 || flag == 3 { systemKeyboardContext.remoteFocusWillChange() }
                switch flag {
                case 0: session.bridge.sendPointer(x: x, y: y, action: .move)
                case 1: session.bridge.sendPointer(x: x, y: y, action: .leftDown)
                case 2: session.bridge.sendPointer(x: x, y: y, action: .leftUp)
                case 3: session.bridge.sendPointer(x: x, y: y, action: .rightDown)
                case 4: session.bridge.sendPointer(x: x, y: y, action: .rightUp)
                case 7: session.bridge.sendScrollX(x, y: y, deltaX: 0, deltaY: wheel)
                default: break
                }
            }
            if let point = session.remoteCursorPosition {
                mouseInput.position(x: Float(point.x), y: Float(point.y))
            }
        }
        .onDisappear {
            mouseInput.releaseAll()
            mouseInput.send = nil
            keyboardInputVisible = false
            viewport = RemoteViewportState()
            cursorPosition = nil
            statusMenuVisible = false
            statusOrbCenter = nil
            toastMessage = nil
        }
        .onValueChange(of: session.controlStatus) { message in
            showToast(message)
        }
        .onValueChange(of: session.clipboardStatus) { message in
            showToast(message)
        }
        .onValueChange(of: session.selectedDisplay) { _ in
            systemKeyboardContext.remoteFocusWillChange()
            mouseInput.releaseAll()
            mouseInput.position(x: 0.5, y: 0.5)
            cursorPosition = nil
            viewport = RemoteViewportState()
        }
        .onValueChange(of: session.mouseControlMode) { _ in
            mouseInput.releaseAll()
            cursorPosition = session.remoteCursorPosition
            if let point = cursorPosition {
                mouseInput.position(x: Float(point.x), y: Float(point.y))
            }
        }
        .onValueChange(of: scenePhase) { phase in
            if phase != .active { mouseInput.releaseAll() }
            if phase == .background { keyboardInputVisible = false }
        }
        .onValueChange(of: keyboardInputVisible) { visible in
            if !visible {
                animateSystemKeyboardPresentation = true
                waitingForSystemKeyboard = false
            }
        }
        .onValueChange(of: session.isConnected) { connected in
            if !connected {
                mouseInput.releaseAll()
                keyboardInputVisible = false
                shortcutManagerVisible = false
            }
        }
        .onValueChange(of: session.remoteCursorPositionRevision) { _ in
            guard !mouseInput.hasVirtualButton, let position = session.remoteCursorPosition else { return }
            mouseInput.position(x: Float(position.x), y: Float(position.y))
            cursorPosition = position
        }
        .fileImporter(isPresented: $showingFileImporter,
                      allowedContentTypes: [.item],
                      allowsMultipleSelection: false) { result in
            if case let .success(urls) = result, let url = urls.first {
                session.sendFile(url)
            } else if case .failure = result {
                session.fileImportFailed()
            }
        }
        .fullScreenCover(isPresented: $shortcutManagerVisible, onDismiss: {
            if session.isConnected && scenePhase == .active && !session.privacyScreen.unlockNotice {
                keyboardMode = .shortcuts
                keyboardInputVisible = true
            }
        }) {
            RemoteShortcutManager(store: shortcutStore, platform: shortcutManagerPlatform)
        }
    }

    private var privacyUnlockOverlay: some View {
        ZStack {
            Color.black.opacity(0.28).ignoresSafeArea().contentShape(Rectangle()).onTapGesture { }
            VStack(spacing: 0) {
                VStack(spacing: 12) {
                    Text(NSLocalizedString("隐私屏已被解锁", comment: "")).font(.headline)
                    Text(NSLocalizedString("被控端已通过组合键解除隐私屏。点击“锁定”将重新开启隐私屏，并禁止本机使用组合键解锁。", comment: ""))
                        .font(.subheadline).foregroundStyle(.secondary)
                    let feedback = session.privacyScreen.feedback(at: session.privacyClock)
                    if !feedback.isEmpty { Text(feedback).font(.caption).foregroundStyle(.secondary) }
                }.padding(24)
                Divider()
                HStack(spacing: 0) {
                    Button(NSLocalizedString("确认", comment: "")) { session.privacyScreen.unlockNotice = false }
                        .frame(maxWidth: .infinity, minHeight: 48)
                    Divider().frame(height: 48)
                    Button(NSLocalizedString("锁定", comment: "")) { session.lockPrivacyScreen() }
                        .fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 48)
                        .disabled(!session.privacyScreen.canLock(at: session.privacyClock))
                }
            }
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .shadow(color: .black.opacity(0.2), radius: 18, y: 7)
            .frame(maxWidth: 380).padding(20)
        }
        .accessibilityAddTraits(.isModal)
    }

    private var disconnectConfirmationOverlay: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black.opacity(0.28)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.easeOut(duration: 0.16)) {
                            disconnectConfirmationVisible = false
                        }
                    }

                VStack(spacing: 0) {
                    VStack(spacing: 4) {
                        Text(NSLocalizedString("断开远程连接？", comment: ""))
                            .font(.headline)
                            .foregroundStyle(.primary)

                        Text(NSLocalizedString("断开后将返回首页", comment: ""))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 16)

                    if session.canLockDesktopOnDisconnect {
                        Divider()
                        // 选择会被记住，下次结束控制时沿用。
                        Toggle(isOn: $session.lockDesktopOnDisconnect) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(NSLocalizedString("结束控制后锁定桌面", comment: ""))
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text(NSLocalizedString("断开前请求 Windows 电脑锁屏", comment: ""))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                    }

                    Divider()

                    HStack(spacing: 0) {
                        Button {
                            withAnimation(.easeOut(duration: 0.16)) {
                                disconnectConfirmationVisible = false
                            }
                        } label: {
                            Text(NSLocalizedString("取消", comment: ""))
                                .font(.body)
                                .foregroundStyle(MobileTheme.brand)
                                .frame(maxWidth: .infinity)
                                .frame(height: 46)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Divider().frame(height: 46)

                        Button {
                            disconnectConfirmationVisible = false
                            session.disconnect()
                        } label: {
                            Text(NSLocalizedString("断开连接", comment: ""))
                                .font(.body.weight(.semibold))
                                .foregroundStyle(Color.red)
                                .frame(maxWidth: .infinity)
                                .frame(height: 46)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .background(
                    SessionTheme.panelTop,
                    in: RoundedRectangle(cornerRadius: 16,
                                         style: .continuous)
                )
                .clipShape(RoundedRectangle(cornerRadius: 16,
                                            style: .continuous))
                .shadow(color: .black.opacity(0.2), radius: 18, y: 7)
                // 与操作面板保持一致的深色外观。
                .environment(\.colorScheme, .dark)
                .frame(width: min(300, max(240, proxy.size.width - 32)))
                .position(x: proxy.size.width / 2,
                          y: proxy.size.height / 2)
                .transition(.scale(scale: 0.96).combined(with: .opacity))
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .ignoresSafeArea()
    }

    private var floatingStatusControls: some View {
        // Keep the orb and expanded menu inside the safe area so their initial
        // positions and drag bounds clear the Dynamic Island in either orientation.
        GeometryReader { proxy in
            let containerSize = proxy.size
            // 竖屏且没有展开键盘面板时，底部显示工具栏、操作面板停靠在工具栏上方；
            // 横屏或键盘面板展开时，沿用悬浮球 + 浮动菜单。
            let isPortraitLayout = containerSize.height > containerSize.width
            let toolbarVisible = isPortraitLayout && !keyboardInputVisible
            let toolbarHeight: CGFloat = toolbarVisible ? SessionTheme.toolbarHeight : 0
            let restingOrbCenter = boundedOrbCenter(in: containerSize)
            let orbCenter = constrainedOrbCenter(
                CGPoint(x: restingOrbCenter.x + statusOrbDragTranslation.width,
                        y: restingOrbCenter.y + statusOrbDragTranslation.height),
                in: containerSize
            )
            let panelWidth = min(max(1, containerSize.width - 16),
                                 containerSize.height < 400 ? 400 : 360)

            ZStack(alignment: .topLeading) {
                if statusMenuVisible {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture {
                            closeOperationsMenu()
                        }
                }

                statusInfoOverlay(containerSize: containerSize, showsStats: isPortraitLayout)

                if virtualMouseVisible, session.pixelBuffer != nil {
                    VirtualMouseBar(input: mouseInput,
                                    center: boundedMouseCenter(virtualMouseCenter, in: containerSize,
                                                               bottomReserved: toolbarHeight),
                                    constrain: { boundedMouseCenter($0, in: containerSize,
                                                                    bottomReserved: toolbarHeight) },
                                    moved: { self.virtualMouseCenter = $0 })
                }

                if toolbarVisible {
                    dockedOperationsPanel(containerSize: containerSize, toolbarHeight: toolbarHeight)

                    SessionBottomToolbar(operationsOpen: statusMenuVisible,
                                         showAllWindows: sendWindowOverview,
                                         showDesktop: sendShowDesktop,
                                         showKeyboard: showKeyboardPanel,
                                         toggleOperations: toggleOperationsMenu)
                        .frame(width: containerSize.width, height: toolbarHeight)
                        .position(x: containerSize.width / 2,
                                  y: containerSize.height - toolbarHeight / 2)
                } else {
                    FloatingMenuLayout(orbCenter: orbCenter, panelWidth: panelWidth) {
                        if statusMenuVisible {
                            operationsMenu(docked: false)
                                .transition(.scale(scale: 0.94, anchor: .topTrailing)
                                    .combined(with: .opacity))
                        }
                    }
                    .frame(width: containerSize.width, height: containerSize.height)
                    .allowsHitTesting(statusMenuVisible)

                    statusOrbView(orbCenter: orbCenter,
                                  restingOrbCenter: restingOrbCenter,
                                  containerSize: containerSize)
                }
            }
            .frame(width: containerSize.width, height: containerSize.height)
            .onValueChange(of: containerSize) { _ in mouseInput.releaseAll() }
        }
    }

    private func operationsMenu(docked: Bool) -> some View {
        FloatingSessionMenu(
            session: session,
            docked: docked,
            virtualMouseVisible: virtualMouseVisible,
            toggleMouse: toggleVirtualMouse,
            releaseMouse: mouseInput.releaseAll,
            showKeyboard: showKeyboardPanel,
            showShortcuts: showShortcutPanel,
            rotateScreen: {
                mouseInput.releaseAll()
                AppOrientation.toggleRotation()
            },
            chooseFile: {
                statusMenuVisible = false
                keyboardInputVisible = false
                showingFileImporter = true
            },
            close: closeOperationsMenu,
            disconnect: {
                mouseInput.releaseAll()
                statusMenuVisible = false
                keyboardInputVisible = false
                withAnimation(.easeOut(duration: 0.18)) {
                    disconnectConfirmationVisible = true
                }
            }
        )
    }

    /// 竖屏：操作面板停靠在底部工具栏上方，最高占屏幕约 62%，内容多时在面板内滚动。
    private func dockedOperationsPanel(containerSize: CGSize, toolbarHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            if statusMenuVisible {
                // 通栏贴合工具栏上沿，仅顶部为大圆角（对应参考截图的底部弹出面板）。
                operationsMenu(docked: true)
                    .frame(maxHeight: containerSize.height * 0.62)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            Color.clear.frame(height: toolbarHeight)
        }
        .frame(width: containerSize.width, height: containerSize.height)
    }

    private func statusOrbView(orbCenter: CGPoint,
                               restingOrbCenter: CGPoint,
                               containerSize: CGSize) -> some View {
        CrossDeskStatusOrb(isExpanded: statusMenuVisible)
            .frame(width: 54, height: 54)
            .contentShape(Circle())
            .position(orbCenter)
            .onTapGesture {
                toggleOperationsMenu()
            }
            .gesture(
                DragGesture(minimumDistance: 1)
                    .updating($statusOrbDragTranslation) { value, state, _ in
                        state = value.translation
                    }
                    .onChanged { _ in
                        mouseInput.releaseAll()
                        if statusMenuVisible {
                            statusMenuVisible = false
                        }
                    }
                    .onEnded { value in
                        statusOrbCenter = constrainedOrbCenter(
                            CGPoint(x: restingOrbCenter.x + value.translation.width,
                                    y: restingOrbCenter.y + value.translation.height),
                            in: containerSize
                        )
                    }
            )
    }

    /// 左上角的统计信息（竖屏）与其下方的提示 toast。
    private func statusInfoOverlay(containerSize: CGSize, showsStats: Bool) -> some View {
        VStack(spacing: 12) {
            if showsStats {
                HStack(spacing: 0) {
                    SessionStatsOverlay(session: session, startedAt: sessionStartedAt)
                        .allowsHitTesting(false)
                    Spacer(minLength: 0)
                }
            }
            if let toastMessage {
                SessionToast(message: toastMessage, dismiss: dismissToast)
                    .environment(\.layoutDirection, layoutDirection)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .frame(width: containerSize.width, height: containerSize.height)
        // 统计信息始终靠物理左侧显示，避免与右上角的悬浮球重叠。
        .environment(\.layoutDirection, .leftToRight)
    }

    private func toggleOperationsMenu() {
        mouseInput.releaseAll()
        withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
            statusMenuVisible.toggle()
        }
    }

    private func closeOperationsMenu() {
        withAnimation(.easeOut(duration: 0.14)) {
            statusMenuVisible = false
        }
    }

    private func toggleVirtualMouse() {
        mouseInput.releaseAll()
        virtualMouseVisible.toggle()
        statusMenuVisible = false
    }

    private func showKeyboardPanel() {
        statusMenuVisible = false
        keyboardInputVisible.toggle()
    }

    /// 底部工具栏“展开所有窗口”：按被控端平台发送任务视图 / 总览快捷键。
    /// Windows（及未知平台）为 Win+Tab，macOS 为 Ctrl+↑（调度中心），Linux 随桌面环境而定。
    private func sendWindowOverview() {
        mouseInput.releaseAll()
        statusMenuVisible = false
        switch session.remotePlatform {
        case .macos:
            session.sendKeyChord(38, modifiers: [17])
        case .linux:
            switch shortcutStore.desktop {
            case "gnome": session.sendKeyChord(65, modifiers: [91])
            case "kde": session.sendKeyChord(87, modifiers: [91])
            default: session.sendKeyChord(9, modifiers: [91])
            }
        default:
            session.sendKeyChord(9, modifiers: [91])
        }
    }

    /// 底部工具栏“显示桌面”：Windows 为 Win+D，macOS 为 F11，Linux 为 Super+D（KDE 为 Ctrl+F12）。
    private func sendShowDesktop() {
        mouseInput.releaseAll()
        statusMenuVisible = false
        switch session.remotePlatform {
        case .macos:
            session.sendKeyChord(122, modifiers: [])
        case .linux:
            if shortcutStore.desktop == "kde" {
                session.sendKeyChord(123, modifiers: [17])
            } else {
                session.sendKeyChord(68, modifiers: [91])
            }
        default:
            session.sendKeyChord(68, modifiers: [91])
        }
    }

    /// 打开键盘区的快捷键面板（与键盘上的“更多”切换到的是同一个面板）。
    private func showShortcutPanel() {
        mouseInput.releaseAll()
        statusMenuVisible = false
        previousKeyboardMode = .shortcuts
        keyboardMode = .shortcuts
        keyboardInputVisible = true
    }

    private func showToast(_ message: String) {
        guard !message.isEmpty, !statusMenuVisible else { return }
        toastToken &+= 1
        let token = toastToken
        withAnimation(.easeOut(duration: 0.2)) {
            toastMessage = message
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            if toastToken == token {
                dismissToast()
            }
        }
    }

    private func dismissToast() {
        withAnimation(.easeOut(duration: 0.2)) {
            toastMessage = nil
        }
    }

    private func boundedMouseCenter(_ preferred: CGPoint?, in size: CGSize,
                                    bottomReserved: CGFloat = 0) -> CGPoint {
        let halfWidth = VirtualMouseBar.size.width / 2
        let halfHeight = VirtualMouseBar.size.height / 2
        let point = preferred ?? CGPoint(x: size.width - halfWidth - 16,
                                         y: size.height - halfHeight - 24 - bottomReserved)
        let x = min(max(point.x, halfWidth + 8), max(halfWidth + 8, size.width - halfWidth - 8))
        let maxY = max(halfHeight + 8, size.height - halfHeight - 8 - bottomReserved)
        var y = min(max(point.y, halfHeight + 8), maxY)
        if keyboardInputVisible && keyboardMode != .system {
            let keyboardSize = keyboardPanelSize(in: size)
            let center = keyboardCenter(in: size, panelSize: keyboardSize)
            let keyboardRect = CGRect(x: center.x - keyboardSize.width / 2, y: center.y - keyboardSize.height / 2, width: keyboardSize.width, height: keyboardSize.height)
            if keyboardRect.intersects(CGRect(origin: CGPoint(x: x - halfWidth, y: y - halfHeight), size: VirtualMouseBar.size)) {
                y = keyboardRect.minY - 6 - halfHeight
                if y - halfHeight < 8 { y = keyboardRect.maxY + 6 + halfHeight }
            }
        }
        return CGPoint(x: x, y: min(max(y, halfHeight + 8), maxY))
    }

    private var dockedKeyboard: some View {
        GeometryReader { proxy in
            let containerSize = CGSize(width: proxy.size.width,
                                       height: proxy.size.height + proxy.safeAreaInsets.bottom)
            let windowSize = CGSize(
                width: proxy.size.width + proxy.safeAreaInsets.leading + proxy.safeAreaInsets.trailing,
                height: containerSize.height + proxy.safeAreaInsets.top)
            let panelSize = keyboardPanelSize(in: containerSize,
                                             bottomInset: proxy.safeAreaInsets.bottom,
                                             windowSize: windowSize)
            remoteKeyboardPanel(bottomInset: proxy.safeAreaInsets.bottom)
                .frame(width: panelSize.width, height: panelSize.height)
                .background(RemoteKeyboardPanelFrame(geometry: keyboardGeometry))
                .position(keyboardCenter(in: containerSize, panelSize: panelSize))
                .transaction { transaction in
                    transaction.animation = nil
                }
        }
        .ignoresSafeArea(.keyboard)
    }

    private func returnToSystemKeyboard() {
        previousKeyboardMode = keyboardMode
        animateSystemKeyboardPresentation = false
        waitingForSystemKeyboard = true
        keyboardMode = .system
    }

    private func remoteKeyboardPanel(bottomInset: CGFloat) -> some View {
        Group {
            if keyboardMode == .shortcuts || (waitingForSystemKeyboard && previousKeyboardMode == .shortcuts) {
                RemoteShortcutPanel(store: shortcutStore, session: session,
                    systemKeyboard: returnToSystemKeyboard,
                    dismiss: { keyboardInputVisible = false },
                    manage: {
                        mouseInput.releaseAll()
                        keyboardInputVisible = false
                        statusMenuVisible = false
                        shortcutManagerPlatform = session.remotePlatform.rawValue
                        shortcutManagerVisible = true
                    })
            } else {
                RemoteComputerKeyboard(session: session,
                    switchKeyboard: returnToSystemKeyboard,
                    showShortcuts: { previousKeyboardMode = .shortcuts; keyboardMode = .shortcuts },
                    dismiss: { keyboardInputVisible = false })
            }
        }
        .padding(.bottom, bottomInset)
        .background(RemoteKeyboardPalette.background)
    }

    private func keyboardPanelSize(in containerSize: CGSize,
                                   bottomInset: CGFloat = 0,
                                   windowSize: CGSize? = nil) -> CGSize {
        CGSize(width: min(780, max(0, containerSize.width)),
               height: min(containerSize.height,
                           keyboardGeometry.panelHeight(in: windowSize ?? containerSize,
                                                        bottomInset: bottomInset)))
    }

    private func keyboardCenter(in containerSize: CGSize,
                                panelSize: CGSize) -> CGPoint {
        CGPoint(x: containerSize.width / 2,
                y: containerSize.height - panelSize.height / 2)
    }

    private func boundedOrbCenter(in size: CGSize) -> CGPoint {
        let initial = statusOrbCenter ?? CGPoint(x: size.width - 39, y: 44)
        return constrainedOrbCenter(initial, in: size)
    }

    private func constrainedOrbCenter(_ point: CGPoint, in size: CGSize) -> CGPoint {
        let horizontalMargin: CGFloat = 39
        let verticalMargin: CGFloat = 39
        return CGPoint(
            x: min(max(point.x, horizontalMargin),
                   max(horizontalMargin, size.width - horizontalMargin)),
            y: min(max(point.y, verticalMargin),
                   max(verticalMargin, size.height - verticalMargin))
        )
    }

    private var visibleCursorShape: Int {
        guard session.hasRemoteCursorState,
              session.remoteCursorVisible,
              session.remoteCursorShape != 1 else {
            // The desktop hides its native cursor from the captured frame and
            // can therefore report a hidden cursor while remote input is
            // active. Keep the iOS-side touch cursor visible in that state.
            return 0
        }
        return session.remoteCursorShape
    }

}

private enum RemoteKeyboardKeyStyle {
    case character
    case special
}

private struct RemoteKeyboardKeyCap: View {
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    let title: String?
    let symbol: String?
    let style: RemoteKeyboardKeyStyle
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 17, weight: .regular))
                } else if let title, title.contains("\n") {
                    let legends = title.components(separatedBy: "\n")
                    if verticalSizeClass == .compact {
                        HStack(spacing: 3) {
                            Text(legends[1]).font(.system(size: 17))
                            Text(legends[0]).font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        VStack(spacing: 0) {
                            Text(legends[0])
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                            Text(legends[1])
                                .font(.system(size: 18))
                        }
                    }
                } else {
                    Text(title ?? "")
                        .font(.system(size: labelFontSize,
                                      weight: .regular))
                        .multilineTextAlignment(.center)
                        .lineLimit(1)
                        .minimumScaleFactor(0.62)
                }
            }
            .foregroundStyle(active ? Color.black : RemoteKeyboardPalette.keyText)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(RemoteKeyboardPressStyle(backgroundColor: backgroundColor))
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var labelFontSize: CGFloat {
        guard let title else { return 14 }
        switch title.count {
        case 0...1: return 20
        case 2...3: return 14
        default: return 14
        }
    }

    private var backgroundColor: Color {
        // Match the system keyboard's latched Shift appearance.
        if active { return .white }
        switch style {
        case .character: return RemoteKeyboardPalette.characterKey
        case .special: return RemoteKeyboardPalette.specialKey
        }
    }
}

private struct RemoteKeyboardPressStyle: ButtonStyle {
    let backgroundColor: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: RemoteKeyboardMetrics.cornerRadius,
                                 style: .continuous)
                    .fill(configuration.isPressed
                          ? RemoteKeyboardPalette.pressedKey : backgroundColor)
                    .shadow(color: RemoteKeyboardPalette.keyShadow, radius: 0, y: 1)
            }
    }
}

private final class RemoteKeyboardFeedback: ObservableObject {
    private var generator: UIImpactFeedbackGenerator?

    func prepare() {
        if generator == nil { generator = UIImpactFeedbackGenerator(style: .light) }
        generator?.prepare()
    }

    func keyPressed() {
        let generator = generator ?? UIImpactFeedbackGenerator(style: .light)
        self.generator = generator
        generator.impactOccurred(intensity: 1.0)
        // Keep rapid typing responsive without repeatedly allocating generators.
        generator.prepare()
    }

    func stop() {
        generator = nil
    }
}

private enum RemoteComputerKeyAction {
    case stroke(UInt)
    case modifier(UInt)
    case switchKeyboard
    case dismiss
}

private struct RemoteComputerKey {
    let title: String?
    let symbol: String?
    let width: CGFloat
    let style: RemoteKeyboardKeyStyle
    let action: RemoteComputerKeyAction

    init(_ title: String,
         _ keyCode: UInt,
         width: CGFloat = 1,
         isModifier: Bool = false,
         style: RemoteKeyboardKeyStyle? = nil) {
        self.title = title
        self.symbol = nil
        self.width = width
        self.style = style ?? (isModifier ? .special : .character)
        self.action = isModifier ? .modifier(keyCode) : .stroke(keyCode)
    }

    init(_ title: String,
         width: CGFloat = 1,
         style: RemoteKeyboardKeyStyle = .special,
         action: RemoteComputerKeyAction) {
        self.title = title
        self.symbol = nil
        self.width = width
        self.style = style
        self.action = action
    }

    init(symbol: String,
         _ keyCode: UInt,
         width: CGFloat = 1,
         isModifier: Bool = false,
         style: RemoteKeyboardKeyStyle? = nil) {
        self.title = nil
        self.symbol = symbol
        self.width = width
        self.style = style ?? (isModifier ? .special : .character)
        self.action = isModifier ? .modifier(keyCode) : .stroke(keyCode)
    }

    init(symbol: String,
         width: CGFloat = 1,
         style: RemoteKeyboardKeyStyle = .special,
         action: RemoteComputerKeyAction) {
        self.title = nil
        self.symbol = symbol
        self.width = width
        self.style = style
        self.action = action
    }

    var accessibilityLabel: String {
        if let title { return title.replacingOccurrences(of: "\n", with: " ") }
        switch symbol {
        case "shift": return "Shift"
        case "delete.left": return NSLocalizedString("退格", comment: "")
        default: return NSLocalizedString("键盘操作", comment: "")
        }
    }

    var modifierCode: UInt? {
        if case let .modifier(keyCode) = action { return keyCode }
        return nil
    }
}

private enum RemoteComputerKeyboardPage: String, CaseIterable {
    case input = "字母数字"
    case controls = "符号功能"

    var rows: [[RemoteComputerKey]] {
        let shift = RemoteComputerKey(symbol: "shift", 0x10, isModifier: true)
        let backspace = RemoteComputerKey(symbol: "delete.left", 0x08, style: .special)
        switch self {
        case .input:
            return [
                [.init("!\n1", 0x31), .init("@\n2", 0x32), .init("#\n3", 0x33),
                 .init("$\n4", 0x34), .init("%\n5", 0x35), .init("^\n6", 0x36),
                 .init("&\n7", 0x37), .init("*\n8", 0x38), .init("(\n9", 0x39),
                 .init(")\n0", 0x30)],
                [.init("Q", 0x51), .init("W", 0x57), .init("E", 0x45),
                 .init("R", 0x52), .init("T", 0x54), .init("Y", 0x59),
                 .init("U", 0x55), .init("I", 0x49), .init("O", 0x4F),
                 .init("P", 0x50)],
                [.init("A", 0x41), .init("S", 0x53), .init("D", 0x44),
                 .init("F", 0x46), .init("G", 0x47), .init("H", 0x48),
                 .init("J", 0x4A), .init("K", 0x4B), .init("L", 0x4C)],
                [shift, .init("Z", 0x5A), .init("X", 0x58), .init("C", 0x43),
                 .init("V", 0x56), .init("B", 0x42), .init("N", 0x4E),
                 .init("M", 0x4D), backspace]
            ]
        case .controls:
            return [
                [.init("~\n`", 0xC0), .init("_\n-", 0xBD), .init("+\n=", 0xBB),
                 .init("{\n[", 0xDB), .init("}\n]", 0xDD), .init("|\n\\", 0xDC),
                 .init(":\n;", 0xBA), .init("\"\n'", 0xDE),
                 .init("<\n,", 0xBC), .init(">\n.", 0xBE), .init("?\n/", 0xBF)],
                [.init("F1", 0x70), .init("F2", 0x71), .init("F3", 0x72),
                 .init("F4", 0x73), .init("F5", 0x74), .init("F6", 0x75)],
                [.init("F7", 0x76), .init("F8", 0x77), .init("F9", 0x78),
                 .init("F10", 0x79), .init("F11", 0x7A), .init("F12", 0x7B)],
                [.init("Esc", 0x1B, style: .special), .init("Tab", 0x09, style: .special),
                 .init("Caps", 0x14), .init("Ins", 0x2D), .init("Del", 0x2E),
                 .init("Home", 0x24), .init("End", 0x23)],
                [shift, .init("←", 0x25), .init("↑", 0x26), .init("↓", 0x28),
                 .init("→", 0x27), .init("PgUp", 0x21), .init("PgDn", 0x22), backspace]
            ]
        }
    }

    func rows(compact: Bool) -> [[RemoteComputerKey]] {
        let rows = self.rows
        guard compact, self == .controls else { return rows }
        // Landscape has room for one full function-key row, leaving the same
        // five-row height budget as the input page (including common keys).
        return [rows[0], rows[1] + rows[2], rows[3], rows[4]]
    }
}

private struct RemoteComputerKeyboard: View {
    @ObservedObject var session: RemoteSessionModel
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @StateObject private var feedback = RemoteKeyboardFeedback()
    let switchKeyboard: () -> Void
    let showShortcuts: () -> Void
    let dismiss: () -> Void
    @State private var activeModifiers: Set<UInt> = []
    @State private var page: RemoteComputerKeyboardPage = .input

    private var commonRow: [RemoteComputerKey] { [
        .init("Ctrl", 0x11, isModifier: true),
        .init(RemoteShortcut.modifierName(91, platform: session.remotePlatform.rawValue), 0x5B, isModifier: true),
        .init(RemoteShortcut.modifierName(18, platform: session.remotePlatform.rawValue), 0x12, isModifier: true),
        .init(NSLocalizedString("空格", comment: ""), 0x20, width: 2.6),
        .init(NSLocalizedString("回车", comment: ""), 0x0D, width: 1.4, style: .special)
    ] }

    var body: some View {
        VStack(spacing: 0) {
            RemoteKeyboardToolbar(
                switchKeyboard: {
                    feedback.keyPressed()
                    releaseModifiers()
                    switchKeyboard()
                },
                more: {
                    releaseModifiers()
                    showShortcuts()
                },
                dismiss: {
                    feedback.keyPressed()
                    releaseModifiers()
                    dismiss()
                },
                dismissAccessibilityLabel: NSLocalizedString("收起电脑键盘", comment: "")
            ) {
                if verticalSizeClass == .compact {
                    pageTabs
                } else {
                    Spacer(minLength: 0)
                }
            }

            if verticalSizeClass != .compact {
                pageTabs
                    .padding(.horizontal, RemoteKeyboardMetrics.panelPadding)
            }

            GeometryReader { proxy in
                // Anchor both bottom rows to the input page's dimensions so
                // shared controls keep their size and position across pages.
                let inputRows = RemoteComputerKeyboardPage.input
                    .rows(compact: verticalSizeClass == .compact)
                let rows = page.rows(compact: verticalSizeClass == .compact)
                let inputRowCount = CGFloat(inputRows.count)
                let sharedRowHeight = max(0, (proxy.size.height -
                    inputRowCount * RemoteKeyboardMetrics.rowSpacing) / (inputRowCount + 1))
                let inputEdgeRow = inputRows.last ?? []
                let edgeKeyWidth = max(0, proxy.size.width -
                    CGFloat(max(0, inputEdgeRow.count - 1)) * RemoteKeyboardMetrics.keySpacing) /
                    max(1, inputEdgeRow.reduce(CGFloat.zero) { $0 + $1.width })

                VStack(spacing: RemoteKeyboardMetrics.rowSpacing) {
                    VStack(spacing: RemoteKeyboardMetrics.rowSpacing) {
                        ForEach(Array(rows.dropLast().enumerated()), id: \.offset) { _, row in
                            RemoteComputerKeyboardRow(
                                keys: row,
                                activeModifiers: activeModifiers,
                                action: handleKey
                            )
                        }
                    }
                    .frame(maxHeight: .infinity)

                    if let row = rows.last {
                        RemoteComputerKeyboardRow(
                            keys: row,
                            activeModifiers: activeModifiers,
                            action: handleKey,
                            fixedEdgeWidth: edgeKeyWidth
                        )
                        .frame(height: sharedRowHeight)
                    }

                    RemoteComputerKeyboardRow(
                        keys: commonRow,
                        activeModifiers: activeModifiers,
                        action: handleKey
                    )
                    .frame(height: sharedRowHeight)
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
            .padding(RemoteKeyboardMetrics.panelPadding)
        }
        .foregroundStyle(RemoteKeyboardPalette.keyText)
        .buttonStyle(.plain)
        .background(RemoteKeyboardPalette.background)
        .onAppear { feedback.prepare() }
        .onDisappear {
            releaseModifiers()
            feedback.stop()
        }
    }

    private var pageTabs: some View {
        HStack(spacing: 6) {
            ForEach(RemoteComputerKeyboardPage.allCases, id: \.self) { item in
                Button {
                    guard page != item else { return }
                    feedback.keyPressed()
                    page = item
                } label: {
                    Text(NSLocalizedString(item.rawValue, comment: ""))
                        .font(.system(size: 14, weight: page == item ? .semibold : .regular))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(page == item ? RemoteKeyboardPalette.specialKey : .clear,
                                    in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(String(format: NSLocalizedString("%1$@键盘页", comment: ""), NSLocalizedString(item.rawValue, comment: "")))
                .accessibilityAddTraits(page == item ? .isSelected : [])
            }
        }
        .frame(height: 36)
    }

    private func handleKey(_ key: RemoteComputerKey) {
        feedback.keyPressed()
        switch key.action {
        case let .modifier(keyCode):
            if activeModifiers.contains(keyCode) {
                activeModifiers.remove(keyCode)
            } else {
                activeModifiers.insert(keyCode)
            }
        case let .stroke(keyCode):
            session.sendKeyChord(keyCode, modifiers: Array(activeModifiers))
            activeModifiers.removeAll()
        case .switchKeyboard:
            releaseModifiers()
            switchKeyboard()
        case .dismiss:
            releaseModifiers()
            dismiss()
        }
    }

    private func releaseModifiers() {
        activeModifiers.removeAll()
    }
}

private struct RemoteComputerKeyboardRow: View {
    let keys: [RemoteComputerKey]
    let activeModifiers: Set<UInt>
    let action: (RemoteComputerKey) -> Void
    var fixedEdgeWidth: CGFloat? = nil

    var body: some View {
        GeometryReader { proxy in
            let spacing = RemoteKeyboardMetrics.keySpacing
            let edgeWidth = keys.count > 2 ? fixedEdgeWidth : nil
            let flexibleKeys = edgeWidth == nil ? keys[...] : keys.dropFirst().dropLast()
            let totalWidth = flexibleKeys.reduce(CGFloat.zero) { $0 + $1.width }
            let keySpace = max(0, proxy.size.width -
                               2 * (edgeWidth ?? 0) -
                               CGFloat(max(0, keys.count - 1)) * spacing)
            let unitWidth = keySpace / totalWidth

            HStack(spacing: spacing) {
                ForEach(Array(keys.enumerated()), id: \.offset) { index, key in
                    let width = index == 0 || index == keys.count - 1
                        ? (edgeWidth ?? unitWidth * key.width) : unitWidth * key.width
                    let isActive = key.modifierCode.map(activeModifiers.contains) ?? false
                    let visibleSymbol = isActive && key.symbol == "shift"
                        ? "shift.fill" : key.symbol
                    RemoteKeyboardKeyCap(
                        title: key.title,
                        symbol: visibleSymbol,
                        style: key.style,
                        active: isActive
                    ) {
                        action(key)
                    }
                    .frame(width: width)
                    .accessibilityLabel(key.accessibilityLabel)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        // These rows reproduce the physical PC keyboard layout.
        .environment(\.layoutDirection, .leftToRight)
        .frame(maxHeight: .infinity)
    }
}

private struct CrossDeskStatusOrb: View {
    let isExpanded: Bool

    private static let appIcon: UIImage? = {
        let primaryIcon = (Bundle.main.infoDictionary?["CFBundleIcons"]
            as? [String: Any])?["CFBundlePrimaryIcon"] as? [String: Any]
        let iconName = primaryIcon?["CFBundleIconName"] as? String
        let iconFiles = primaryIcon?["CFBundleIconFiles"] as? [String]
        return iconName.flatMap(UIImage.init(named:))
            ?? iconFiles?.last.flatMap(UIImage.init(named:))
            ?? UIImage(named: "AppIcon")
    }()

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Circle()
                .fill(Color(.secondarySystemBackground).opacity(0.96))

            if let icon = Self.appIcon {
                Image(uiImage: icon)
                    .resizable()
                    .scaledToFill()
                    .clipShape(Circle())
                    .padding(4)
            } else {
                Image(systemName: "desktopcomputer")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.blue)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .overlay {
            Circle()
                .stroke(Color.white.opacity(isExpanded ? 0.95 : 0.65),
                        lineWidth: isExpanded ? 2 : 1)
        }
        .compositingGroup()
        .accessibilityLabel(isExpanded ? NSLocalizedString("收起远程控制菜单", comment: "") : NSLocalizedString("展开远程控制菜单", comment: ""))
    }
}

/// Measure the menu before positioning it; no fixed height or later-frame
/// preference update is needed when changing pages, text size or orientation.
private struct FloatingMenuLayout: Layout {
    let orbCenter: CGPoint
    let panelWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews,
                     cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize,
                       subviews: Subviews, cache: inout ()) {
        guard let menu = subviews.first else { return }
        let size = menu.sizeThatFits(ProposedViewSize(
            width: panelWidth, height: max(0, bounds.height - 16)))
        let preferredX = orbCenter.x > bounds.width / 2
            ? orbCenter.x - 39 - size.width / 2
            : orbCenter.x + 39 + size.width / 2
        let center = CGPoint(
            x: bounds.minX + min(max(preferredX, size.width / 2 + 8),
                                bounds.width - size.width / 2 - 8),
            y: bounds.minY + min(max(orbCenter.y, size.height / 2 + 8),
                                bounds.height - size.height / 2 - 8))
        menu.place(at: center, anchor: .center, proposal: ProposedViewSize(size))
    }
}

/// 会话页的深色配色：操作面板、工具栏、功能块和分段控件共用。
private enum SessionTheme {
    static let panelTop = Color(red: 0x2C / 255, green: 0x30 / 255, blue: 0x38 / 255)
    static let panelBottom = Color(red: 0x1D / 255, green: 0x26 / 255, blue: 0x36 / 255)
    static let tile = Color(red: 0x4A / 255, green: 0x4E / 255, blue: 0x55 / 255)
    static let card = Color(red: 0x3C / 255, green: 0x40 / 255, blue: 0x47 / 255)
    static let track = Color(red: 0x2A / 255, green: 0x2D / 255, blue: 0x33 / 255)
    static let warning = Color(red: 1, green: 0x8A / 255, blue: 0)
    static let danger = Color(red: 1, green: 0.38, blue: 0.35)
    static let secondaryText = Color.white.opacity(0.6)
    static let toolbarHeight: CGFloat = 60
}

private enum SessionSymbol {
    /// 系统没有该符号时退回备用符号，避免出现空白图标。
    static func available(_ name: String, fallback: String) -> String {
        UIImage(systemName: name) == nil ? fallback : name
    }

    static var operations: String {
        available("switch.2", fallback: "slider.horizontal.3")
    }
    static var rotate: String {
        available("rectangle.landscape.rotate", fallback: "arrow.triangle.2.circlepath")
    }
    static var quality: String { available("photo", fallback: "slider.horizontal.3") }
    static var screen: String { available("display", fallback: "rectangle") }
    static var peripherals: String { available("cable.connector", fallback: "keyboard") }
    static var tools: String { available("wrench.and.screwdriver", fallback: "gearshape") }
    static var more: String { available("square.grid.2x2", fallback: "ellipsis") }
}

/// 操作面板的外轮廓：停靠在工具栏上方时仅顶部圆角，悬浮时四角圆角。
private struct SessionPanelShape: Shape {
    let radius: CGFloat
    let topOnly: Bool

    func path(in rect: CGRect) -> Path {
        let corners: UIRectCorner = topOnly ? [.topLeft, .topRight] : .allCorners
        let bezier = UIBezierPath(roundedRect: rect,
                                  byRoundingCorners: corners,
                                  cornerRadii: CGSize(width: radius, height: radius))
        return Path(bezier.cgPath)
    }
}

/// 竖屏时会话页底部的黑色工具栏：4 个等分的“图标 + 文字”入口。
/// 展开所有窗口 / 显示桌面发送被控端的系统快捷键；键盘、操作打开对应面板。
/// 虚拟鼠标开关与快捷键面板仍可从“操作”面板的“外设”分组进入。
private struct SessionBottomToolbar: View {
    let operationsOpen: Bool
    let showAllWindows: () -> Void
    let showDesktop: () -> Void
    let showKeyboard: () -> Void
    let toggleOperations: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            item(symbol: "rectangle.grid.2x2",
                 title: NSLocalizedString("展开所有窗口", comment: ""),
                 active: false,
                 action: showAllWindows)
            item(symbol: "display",
                 title: NSLocalizedString("显示桌面", comment: ""),
                 active: false,
                 action: showDesktop)
            item(symbol: "keyboard",
                 title: NSLocalizedString("键盘", comment: ""),
                 active: false,
                 action: showKeyboard)
            item(symbol: SessionSymbol.operations,
                 title: NSLocalizedString("操作", comment: ""),
                 active: operationsOpen,
                 action: toggleOperations)
        }
        .frame(maxHeight: .infinity)
        .background(Color.black)
    }

    private func item(symbol: String, title: String, active: Bool,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 22, weight: .regular))
                    .frame(height: 26)
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .foregroundStyle(active ? MobileTheme.brand : Color.white.opacity(0.85))
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// 竖屏时左上角的等宽白字统计信息（时长、连接方式、帧率、码率、延时、丢包、分辨率）。
private struct SessionStatsOverlay: View {
    // 不观察 session：统计值每秒采样一次，避免跟着每一帧视频重绘。
    let session: RemoteSessionModel
    let startedAt: Date
    @State private var snapshot: RemoteNetworkSnapshot
    @State private var frameSize: CGSize
    @State private var elapsed: TimeInterval = 0

    init(session: RemoteSessionModel, startedAt: Date) {
        self.session = session
        self.startedAt = startedAt
        _snapshot = State(initialValue: session.networkSnapshot)
        _frameSize = State(initialValue: session.frameSize)
    }

    private var lines: [String] {
        let total = snapshot.report?.total
        return [
            Self.clock(elapsed),
            snapshot.connectionMode,
            "\(snapshot.framesPerSecond) fps",
            RemoteNetworkSnapshot.bitrate(total?.inboundBitrate),
            RemoteNetworkSnapshot.latency(snapshot.rttMilliseconds),
            RemoteNetworkSnapshot.latency(snapshot.videoLatencyMilliseconds) + " frm.",
            RemoteNetworkSnapshot.lossRate(total?.lossRate) + " loss",
            frameSize.height > 0 ? "\(Int(frameSize.height))P" : "—"
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(verbatim: line)
            }
        }
        .font(.system(size: 13, design: .monospaced))
        .foregroundStyle(Color.white.opacity(0.9))
        .shadow(color: .black.opacity(0.6), radius: 1)
        .accessibilityHidden(true)
        .task {
            while !Task.isCancelled {
                snapshot = session.networkSnapshot
                frameSize = session.frameSize
                elapsed = max(0, Date().timeIntervalSince(startedAt))
                do {
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                } catch {
                    return
                }
            }
        }
    }

    private static func clock(_ interval: TimeInterval) -> String {
        let total = Int(interval)
        return String(format: "%02d:%02d:%02d", total / 3600, (total / 60) % 60, total % 60)
    }
}

/// 深色毛玻璃胶囊提示：带细描边和关闭按钮。
private struct SessionToast: View {
    let message: String
    let dismiss: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        HStack(spacing: 6) {
            Text(verbatim: message)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.white)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.8))
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(NSLocalizedString("关闭", comment: ""))
        }
        .padding(.leading, 18)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .background {
            ZStack {
                shape.fill(Material.ultraThinMaterial)
                shape.fill(Color.black.opacity(0.45))
            }
        }
        .overlay {
            shape.strokeBorder(Color.white.opacity(0.2), lineWidth: 0.8)
        }
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: 420)
    }
}

/// 深色轨道 + 蓝底选中段的分段控件。
private struct SessionSegmentedControl<Value: Hashable>: View {
    let options: [String]
    let values: [Value]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options.indices, id: \.self) { index in
                segment(index)
            }
        }
        .padding(4)
        .background(SessionTheme.track,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func segment(_ index: Int) -> some View {
        let selected = values[index] == selection
        return Button {
            selection = values[index]
        } label: {
            Text(options[index])
                .font(.system(size: 15, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.white : SessionTheme.secondaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(selected ? MobileTheme.brand : Color.clear,
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// 菜单列表中的一行：图标 + 文字 + 可选数值 + chevron。
private struct SessionMenuRow: View {
    let symbol: String
    let title: String
    var value: String? = nil
    var trailingSymbol: String? = "chevron.forward"
    var trailingColor = Color.white.opacity(0.45)
    var tint = Color.white

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 20))
                .frame(width: 28)
            Text(title)
                .font(.system(size: 17))
                .lineLimit(1)
            Spacer(minLength: 8)
            if let value {
                Text(verbatim: value)
                    .font(.system(size: 15))
                    .foregroundStyle(SessionTheme.secondaryText)
                    .lineLimit(1)
            }
            if let trailingSymbol {
                Image(systemName: trailingSymbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(trailingColor)
            }
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 14)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }
}

/// 竖屏时停靠在工具栏上方的“操作”面板；横屏或键盘展开时作为悬浮球旁的浮动菜单。
/// 首页：顶部信息行 + 横向功能磁贴 + 操作开关 + 分组列表（画质/屏幕/外设/安全/工具/更多）；
/// 点击分组进入同风格的二级页面。
private struct FloatingSessionMenu: View {
    @ObservedObject var session: RemoteSessionModel
    let docked: Bool
    let virtualMouseVisible: Bool
    let toggleMouse: () -> Void
    let releaseMouse: () -> Void
    private enum Page { case controls, videoSettings, screen, peripherals, security, tools, more, networkStats }
    @State private var page: Page = .controls
    @State private var endpointsExpanded = false
    @State private var displayedNetworkSnapshot: RemoteNetworkSnapshot
    @State private var displayedFrameSize: CGSize
    let showKeyboard: () -> Void
    let showShortcuts: () -> Void
    let rotateScreen: () -> Void
    let chooseFile: () -> Void
    let close: () -> Void
    let disconnect: () -> Void

    init(session: RemoteSessionModel,
         docked: Bool,
         virtualMouseVisible: Bool,
         toggleMouse: @escaping () -> Void,
         releaseMouse: @escaping () -> Void,
         showKeyboard: @escaping () -> Void,
         showShortcuts: @escaping () -> Void,
         rotateScreen: @escaping () -> Void,
         chooseFile: @escaping () -> Void,
         close: @escaping () -> Void,
         disconnect: @escaping () -> Void) {
        self.session = session
        self.docked = docked
        self.virtualMouseVisible = virtualMouseVisible
        self.toggleMouse = toggleMouse
        self.releaseMouse = releaseMouse
        self.showKeyboard = showKeyboard
        self.showShortcuts = showShortcuts
        self.rotateScreen = rotateScreen
        self.chooseFile = chooseFile
        self.close = close
        self.disconnect = disconnect
        // Render the first frame with real values instead of replacing empty
        // placeholders while the panel's insertion animation is running.
        _displayedNetworkSnapshot = State(initialValue: session.networkSnapshot)
        _displayedFrameSize = State(initialValue: session.frameSize)
    }

    var body: some View {
        // 停靠时通栏贴合工具栏、仅顶部大圆角；悬浮时四角圆角。
        let shape = SessionPanelShape(radius: docked ? 28 : 22, topOnly: docked)
        // Prefer the full natural-height panel. Only use a scrolling body when
        // the available safe-area height cannot contain all of its content.
        ViewThatFits(in: .vertical) {
            panel(scrolls: false).fixedSize(horizontal: false, vertical: true)
            panel(scrolls: true)
        }
        .padding(.horizontal, 14)
        .padding(.top, 16)
        .padding(.bottom, 14)
        .background {
            ZStack {
                shape.fill(Material.ultraThinMaterial)
                shape.fill(LinearGradient(colors: [SessionTheme.panelTop.opacity(0.94),
                                                   SessionTheme.panelBottom.opacity(0.96)],
                                          startPoint: .top, endPoint: .bottom))
            }
        }
        .overlay {
            shape.stroke(Color.white.opacity(0.12), lineWidth: 0.8)
        }
        .shadow(color: .black.opacity(0.4), radius: 18, y: 7)
        .environment(\.colorScheme, .dark)
        .task(id: session.selectedDisplay) {
            // This task survives ordinary video-frame redraws and is cancelled
            // when the menu closes. Rendering only reads the sampled values.
            while !Task.isCancelled {
                displayedNetworkSnapshot = session.networkSnapshot
                if displayedNetworkSnapshot.report?.hasDirectEndpoints != true {
                    endpointsExpanded = false
                }
                displayedFrameSize = session.frameSize
                do {
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                } catch {
                    return
                }
            }
        }
    }

    private func panel(scrolls: Bool) -> some View {
        VStack(spacing: 14) {
            menuHeader
            if scrolls {
                ScrollView { menuContent }
            } else {
                menuContent
            }
        }
    }

    private var connectionSummary: String {
        let parts = [displayedNetworkSnapshot.connectionMode,
                     RemoteNetworkSnapshot.latency(displayedNetworkSnapshot.rttMilliseconds)]
            .filter { $0 != "—" }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }

    private var closeButton: some View {
        Button(action: close) {
            Image(systemName: "xmark.circle.fill")
                .font(.title3)
                .foregroundStyle(Color.white.opacity(0.5))
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(NSLocalizedString("关闭控制栏", comment: ""))
    }

    private var pageTitle: String {
        switch page {
        case .controls: return NSLocalizedString("操作", comment: "")
        case .videoSettings: return NSLocalizedString("画质", comment: "")
        case .screen: return NSLocalizedString("屏幕", comment: "")
        case .peripherals: return NSLocalizedString("外设", comment: "")
        case .security: return NSLocalizedString("安全", comment: "")
        case .tools: return NSLocalizedString("工具", comment: "")
        case .more: return NSLocalizedString("更多", comment: "")
        case .networkStats: return NSLocalizedString("网络状态", comment: "")
        }
    }

    /// 二级页面的返回目标：网络状态属于“更多”，其余回到首页。
    private var backTarget: Page {
        page == .networkStats ? .more : .controls
    }

    @ViewBuilder private var menuHeader: some View {
        if page == .controls {
            // 顶部信息行：左侧图标 + 连接状态，右侧连接方式与延时；隐私屏需要关注时显示橙色警告行。
            let privacyFeedback = session.privacyScreen.feedback(at: session.privacyClock)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.up.arrow.down.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(Color.white.opacity(0.45))
                    Circle()
                        .fill(session.isConnected ? Color.green : SessionTheme.warning)
                        .frame(width: 8, height: 8)
                    Text(session.connectionStatus)
                        .font(.system(size: 17))
                        .foregroundStyle(SessionTheme.secondaryText)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text(verbatim: connectionSummary)
                        .font(.system(size: 15))
                        .foregroundStyle(SessionTheme.secondaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    closeButton
                }
                if !privacyFeedback.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.shield.fill")
                            .font(.system(size: 20))
                            .frame(width: 22)
                        Text(verbatim: privacyFeedback)
                            .font(.system(size: 15))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(SessionTheme.warning)
                }
            }
        } else {
            HStack(spacing: 8) {
                Button {
                    page = backTarget
                } label: {
                    Image(systemName: "chevron.backward")
                        .frame(width: 28, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(NSLocalizedString("返回控制栏", comment: ""))
                Text(pageTitle)
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                closeButton
            }
            if page == .videoSettings, !session.videoSettingsFeedback.isEmpty {
                Text(session.videoSettingsFeedback)
                    .font(.caption)
                    .foregroundStyle(SessionTheme.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder private var menuContent: some View {
        switch page {
        case .controls:
            VStack(alignment: .leading, spacing: 18) {
                quickTiles
                menuSection(NSLocalizedString("操作", comment: "")) { inputControls }
                groupList
                statusMessages
            }
        case .videoSettings:
            FloatingVideoSettings(session: session)
        case .screen:
            screenPage
        case .peripherals:
            peripheralsPage
        case .security:
            securityPage
        case .tools:
            toolsPage
        case .more:
            morePage
        case .networkStats:
            FloatingNetworkStatistics(snapshot: displayedNetworkSnapshot,
                                      frameSize: displayedFrameSize,
                                      endpointsExpanded: $endpointsExpanded)
        }
    }

    /// 横向可滚动的方形功能块：灰底，开启的状态为蓝底。
    private var quickTiles: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                FloatingControlButton(title: NSLocalizedString("退出远控", comment: ""),
                                      symbol: "rectangle.portrait.and.arrow.right",
                                      action: disconnect)
                FloatingControlButton(title: NSLocalizedString("旋转屏幕", comment: ""),
                                      symbol: SessionSymbol.rotate,
                                      action: rotateScreen)
                if !docked {
                    // 竖屏时键盘在底部工具栏；横屏没有工具栏，仍从这里打开。
                    FloatingControlButton(title: NSLocalizedString("键盘", comment: ""), symbol: "keyboard",
                                          action: showKeyboard)
                }
                FloatingControlButton(
                    title: session.audioEnabled ? NSLocalizedString("声音", comment: "") : NSLocalizedString("静音", comment: ""),
                    symbol: session.audioEnabled ? "speaker.wave.2" : "speaker.slash",
                    selected: session.audioEnabled,
                    action: session.toggleAudio
                )
                if session.privacyScreen.desktopAvailable {
                    let privacyEnabled = session.privacyScreen.enabled(at: session.privacyClock)
                    let privacyTogglable = session.isConnected && session.privacyScreen.canToggle(at: session.privacyClock)
                    FloatingControlButton(
                        title: session.privacyScreen.buttonTitle(at: session.privacyClock),
                        symbol: privacyEnabled ? "eye.slash" : "eye",
                        selected: privacyEnabled,
                        action: session.togglePrivacyScreen
                    )
                    .disabled(!privacyTogglable)
                    .opacity(privacyTogglable ? 1 : 0.45)
                    .accessibilityLabel(NSLocalizedString("隐私屏", comment: ""))
                    .accessibilityValue(session.privacyScreen.status(at: session.privacyClock))
                    .accessibilityHint(session.privacyScreen.active ? NSLocalizedString("关闭隐私屏", comment: "") : NSLocalizedString("开启隐私屏", comment: ""))
                }
                FloatingControlButton(title: NSLocalizedString("剪贴板", comment: ""), symbol: "doc.on.clipboard",
                                      action: session.sendClipboard)
                FloatingControlButton(title: NSLocalizedString("发送文件", comment: ""),
                                      symbol: "folder.badge.plus",
                                      action: chooseFile)
                if session.remotePlatform == .windows {
                    FloatingControlButton(title: "Ctrl+Alt+Del",
                                          symbol: "lock.trianglebadge.exclamationmark",
                                          action: session.sendSecureAttention)
                }
            }
        }
    }

    /// 开关行 + 分段控件（同一张圆角卡片）：虚拟鼠标显示与鼠标控制方式。
    private var inputControls: some View {
        menuCard {
            Toggle(isOn: Binding(get: { virtualMouseVisible },
                                 set: { _ in toggleMouse() })) {
                HStack(spacing: 12) {
                    Image(systemName: "computermouse")
                        .font(.system(size: 20))
                        .frame(width: 28)
                    Text(NSLocalizedString("虚拟鼠标", comment: ""))
                        .font(.system(size: 17))
                }
            }
            .tint(MobileTheme.brand)
            .padding(.horizontal, 14)
            .frame(minHeight: 52)

            menuDivider

            VStack(alignment: .leading, spacing: 8) {
                // 与参考截图一致：直接触摸（屏幕触控）在前，触控板式（鼠标指针）在后。
                SessionSegmentedControl(options: [MouseControlMode.absolute, MouseControlMode.relative].map(\.title),
                                        values: [MouseControlMode.absolute, MouseControlMode.relative],
                                        selection: $session.mouseControlMode)
                Text(session.mouseControlMode.detail)
                    .font(.caption)
                    .foregroundStyle(SessionTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 2)
            }
            .padding(10)
        }
    }

    private var currentDisplayName: String {
        session.displays.indices.contains(session.selectedDisplay)
            ? session.displays[session.selectedDisplay] : ""
    }

    /// 大圆角分组列表：图标 + 文字 + chevron，点击进入二级页面。
    /// 隐私屏需要关注时，“安全”一行显示为橙色。
    private var groupList: some View {
        let privacyAttention = !session.privacyScreen.feedback(at: session.privacyClock).isEmpty
        return menuCard {
            groupRow(.videoSettings, symbol: SessionSymbol.quality,
                     title: NSLocalizedString("画质", comment: ""))
            menuDivider
            groupRow(.screen, symbol: SessionSymbol.screen,
                     title: NSLocalizedString("屏幕", comment: ""))
            menuDivider
            groupRow(.peripherals, symbol: SessionSymbol.peripherals,
                     title: NSLocalizedString("外设", comment: ""))
            menuDivider
            groupRow(.security,
                     symbol: privacyAttention ? "exclamationmark.shield" : "lock.shield",
                     title: NSLocalizedString("安全", comment: ""),
                     tint: privacyAttention ? SessionTheme.warning : Color.white)
            menuDivider
            groupRow(.tools, symbol: SessionSymbol.tools,
                     title: NSLocalizedString("工具", comment: ""))
            menuDivider
            groupRow(.more, symbol: SessionSymbol.more,
                     title: NSLocalizedString("更多", comment: ""))
        }
    }

    private func groupRow(_ target: Page, symbol: String, title: String,
                          tint: Color = Color.white) -> some View {
        Button {
            endpointsExpanded = false
            page = target
        } label: {
            SessionMenuRow(symbol: symbol, title: title, tint: tint)
        }
        .buttonStyle(.plain)
    }

    /// 屏幕：被控端显示器选择与旋转本机屏幕方向。
    private var screenPage: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !session.displays.isEmpty {
                menuCard {
                    ForEach(Array(session.displays.enumerated()), id: \.offset) { index, name in
                        if index > 0 { menuDivider }
                        Button {
                            releaseMouse()
                            session.selectDisplay(index)
                        } label: {
                            let selected = index == session.selectedDisplay
                            SessionMenuRow(symbol: SessionSymbol.screen,
                                           title: name,
                                           trailingSymbol: selected ? "checkmark" : nil,
                                           trailingColor: MobileTheme.brand)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(index == session.selectedDisplay ? .isSelected : [])
                    }
                }
            }
            menuCard {
                Button(action: rotateScreen) {
                    SessionMenuRow(symbol: SessionSymbol.rotate,
                                   title: NSLocalizedString("旋转屏幕", comment: ""),
                                   trailingSymbol: nil)
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// 外设：键盘、快捷键、虚拟鼠标与鼠标控制方式。
    private var peripheralsPage: some View {
        VStack(alignment: .leading, spacing: 12) {
            menuCard {
                Button(action: showKeyboard) {
                    SessionMenuRow(symbol: "keyboard",
                                   title: NSLocalizedString("键盘", comment: ""),
                                   trailingSymbol: nil)
                }
                .buttonStyle(.plain)
                menuDivider
                Button(action: showShortcuts) {
                    SessionMenuRow(symbol: "command",
                                   title: NSLocalizedString("快捷键", comment: ""),
                                   trailingSymbol: nil)
                }
                .buttonStyle(.plain)
            }
            inputControls
        }
    }

    /// 安全：隐私屏与 Windows 安全选项（Ctrl+Alt+Del）。
    private var securityPage: some View {
        let privacyFeedback = session.privacyScreen.feedback(at: session.privacyClock)
        let privacyEnabled = session.privacyScreen.enabled(at: session.privacyClock)
        let privacyTogglable = session.isConnected && session.privacyScreen.canToggle(at: session.privacyClock)
        let showsPrivacy = session.privacyScreen.desktopAvailable
        let showsSecureAttention = session.remotePlatform == .windows
        return VStack(alignment: .leading, spacing: 12) {
            if !privacyFeedback.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.shield.fill")
                        .font(.system(size: 20))
                        .frame(width: 22)
                    Text(verbatim: privacyFeedback)
                        .font(.system(size: 15))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(SessionTheme.warning)
            }
            if showsPrivacy || showsSecureAttention {
                menuCard {
                    if showsPrivacy {
                        Button(action: session.togglePrivacyScreen) {
                            SessionMenuRow(symbol: privacyEnabled ? "eye.slash" : "eye",
                                           title: session.privacyScreen.buttonTitle(at: session.privacyClock),
                                           trailingSymbol: privacyEnabled ? "checkmark" : nil,
                                           trailingColor: MobileTheme.brand)
                        }
                        .buttonStyle(.plain)
                        .disabled(!privacyTogglable)
                        .opacity(privacyTogglable ? 1 : 0.45)
                        .accessibilityLabel(NSLocalizedString("隐私屏", comment: ""))
                        .accessibilityValue(session.privacyScreen.status(at: session.privacyClock))
                        .accessibilityHint(session.privacyScreen.active ? NSLocalizedString("关闭隐私屏", comment: "") : NSLocalizedString("开启隐私屏", comment: ""))
                    }
                    if showsPrivacy && showsSecureAttention {
                        menuDivider
                    }
                    if showsSecureAttention {
                        Button(action: session.sendSecureAttention) {
                            SessionMenuRow(symbol: "lock.trianglebadge.exclamationmark",
                                           title: "Ctrl+Alt+Del",
                                           trailingSymbol: nil)
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                Text(verbatim: "—")
                    .foregroundStyle(SessionTheme.secondaryText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
        }
    }

    /// 工具：剪贴板、文件传输。
    private var toolsPage: some View {
        VStack(alignment: .leading, spacing: 12) {
            menuCard {
                Button(action: session.sendClipboard) {
                    SessionMenuRow(symbol: "doc.on.clipboard",
                                   title: NSLocalizedString("剪贴板", comment: ""),
                                   trailingSymbol: nil)
                }
                .buttonStyle(.plain)
                menuDivider
                Button(action: chooseFile) {
                    SessionMenuRow(symbol: "folder.badge.plus",
                                   title: NSLocalizedString("发送文件", comment: ""),
                                   trailingSymbol: nil)
                }
                .buttonStyle(.plain)
            }
            statusMessages
        }
    }

    /// 更多：网络状态、声音开关、断开连接。
    private var morePage: some View {
        VStack(alignment: .leading, spacing: 12) {
            menuCard {
                Button {
                    endpointsExpanded = false
                    page = .networkStats
                } label: {
                    SessionMenuRow(symbol: "chart.bar.xaxis",
                                   title: NSLocalizedString("网络状态", comment: ""),
                                   value: connectionSummary)
                }
                .buttonStyle(.plain)
                menuDivider
                Button(action: session.toggleAudio) {
                    SessionMenuRow(symbol: session.audioEnabled ? "speaker.wave.2" : "speaker.slash",
                                   title: session.audioEnabled ? NSLocalizedString("声音", comment: "") : NSLocalizedString("静音", comment: ""),
                                   trailingSymbol: session.audioEnabled ? "checkmark" : nil,
                                   trailingColor: MobileTheme.brand)
                }
                .buttonStyle(.plain)
                menuDivider
                Button(action: disconnect) {
                    SessionMenuRow(symbol: "rectangle.portrait.and.arrow.right",
                                   title: NSLocalizedString("断开连接", comment: ""),
                                   trailingSymbol: nil,
                                   tint: SessionTheme.danger)
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder private var statusMessages: some View {
        let messages = [session.controlStatus, session.clipboardStatus]
            .filter { !$0.isEmpty }
        if !messages.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(messages.enumerated()), id: \.offset) { _, message in
                    Text(message)
                        .font(.caption2)
                        .foregroundStyle(SessionTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }

        if !session.transferStatus.isEmpty {
            HStack(spacing: 8) {
                Text(session.transferStatus)
                    .font(.caption2)
                    .foregroundStyle(SessionTheme.secondaryText)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if session.transferProgress > 0 && session.transferProgress < 1 {
                    ProgressView(value: session.transferProgress)
                        .frame(width: 60)
                }
                if let file = session.receivedFileURL {
                    ShareLink(item: file) {
                        Image(systemName: "square.and.arrow.up")
                    }
                }
            }
        }
    }

    private var menuDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.1))
            .frame(height: 0.5)
            .padding(.leading, 56)
    }

    private func menuCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return VStack(spacing: 0) { content() }
            .background(SessionTheme.card, in: shape)
            .clipShape(shape)
    }

    /// 带灰色小标题的一组内容。
    private func menuSection<Content: View>(_ title: String,
                                            @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(SessionTheme.secondaryText)
                .padding(.leading, 2)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ScrollingCodecName: View {
    let value: String
    @State private var textWidth: CGFloat = 0
    @State private var startedAt = Date()
    @ScaledMetric(relativeTo: .caption) private var lineHeight = 16.0

    var body: some View {
        GeometryReader { bounds in
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: textWidth <= bounds.size.width)) { context in
                Text(value)
                    .lineLimit(1)
                    .fixedSize()
                    .background {
                        GeometryReader { text in
                            Color.clear
                                .onAppear { textWidth = text.size.width }
                                .onValueChange(of: text.size.width) { textWidth = $0; startedAt = Date() }
                        }
                    }
                    .offset(x: offset(in: bounds.size.width, at: context.date))
                    .frame(width: bounds.size.width, height: bounds.size.height, alignment: .leading)
                    .clipped()
            }
            .onAppear { startedAt = Date() }
            .onValueChange(of: value) { _ in startedAt = Date() }
            .onValueChange(of: bounds.size.width) { _ in startedAt = Date() }
        }
        .frame(height: lineHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(value)
    }

    private func offset(in width: CGFloat, at time: Date) -> CGFloat {
        let distance = max(0, textWidth - width)
        guard distance > 0 else { return width - textWidth }
        // Pause for one second at each end, then repeat at 30 points/second.
        let phase = max(0, time.timeIntervalSince(startedAt)).truncatingRemainder(dividingBy: Double(distance) / 30 + 2)
        return -min(distance, CGFloat(max(0, phase - 1) * 30))
    }
}

private struct FloatingNetworkStatistics: View {
    let snapshot: RemoteNetworkSnapshot
    let frameSize: CGSize
    @Binding var endpointsExpanded: Bool

    var body: some View {
        VStack(spacing: 10) {
            VStack(spacing: 0) {
                trafficRow("", inbound: NSLocalizedString("接收", comment: ""), outbound: NSLocalizedString("发送", comment: ""), loss: NSLocalizedString("丢包率", comment: ""))
                    .foregroundStyle(.secondary)
                trafficRow(NSLocalizedString("视频", comment: ""), statistics: snapshot.report?.video)
                trafficRow(NSLocalizedString("音频", comment: ""), statistics: snapshot.report?.audio)
                trafficRow(NSLocalizedString("数据", comment: ""), statistics: snapshot.report?.data)
                trafficRow(NSLocalizedString("合计", comment: ""), statistics: snapshot.report?.total)
                    .fontWeight(.semibold)
                    .background(Color.blue.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
            }
            .font(.caption2.monospacedDigit())

            Divider()

            VStack(spacing: 7) {
                detail(NSLocalizedString("帧率", comment: ""), value: "\(snapshot.framesPerSecond) FPS")
                detail(NSLocalizedString("分辨率", comment: ""), value: resolution)
                detail(NSLocalizedString("画面延时", comment: ""), value: RemoteNetworkSnapshot.latency(snapshot.videoLatencyMilliseconds))
                detail(NSLocalizedString("连接延时（RTT）", comment: ""), value: RemoteNetworkSnapshot.latency(snapshot.rttMilliseconds))
                if let report = snapshot.report, report.hasDirectEndpoints {
                    Button {
                        endpointsExpanded.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Text(NSLocalizedString("连接方式", comment: "")).foregroundStyle(.secondary)
                            Spacer(minLength: 8)
                            Text(snapshot.connectionMode)
                            Image(systemName: endpointsExpanded ? "chevron.down" : "chevron.right")
                                .font(.caption2).accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    if endpointsExpanded {
                        detail(NSLocalizedString("本端地址", comment: ""), value: report.localEndpoint)
                        detail(NSLocalizedString("对端地址", comment: ""), value: report.remoteEndpoint)
                    }
                } else {
                    detail(NSLocalizedString("连接方式", comment: ""), value: snapshot.connectionMode)
                }
                HStack {
                    Text(NSLocalizedString("媒体加密", comment: ""))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    if let report = snapshot.report {
                        Label(report.srtpActive ? NSLocalizedString("SRTP 已启用", comment: "") : NSLocalizedString("未启用", comment: ""),
                              systemImage: report.srtpActive ? "lock.shield" : "lock.open")
                            .foregroundStyle(report.srtpActive ? Color.green : Color.secondary)
                    } else {
                        Text("—")
                    }
                }
                .accessibilityElement(children: .combine)
                codec(NSLocalizedString("被控端编码器", comment: ""), value: snapshot.remoteVideoEncoder)
                codec(NSLocalizedString("控制端解码器", comment: ""), value: snapshot.localVideoDecoder)
            }
            .font(.caption.monospacedDigit())
        }
        .padding(.vertical, 2)
    }

    private var resolution: String {
        guard frameSize.width > 0, frameSize.height > 0 else { return "—" }
        return "\(Int(frameSize.width)) × \(Int(frameSize.height))"
    }

    private func detail(_ title: String, value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
        }
        .accessibilityElement(children: .combine)
    }

    private func codec(_ title: String, value: String) -> some View {
        HStack(spacing: 8) {
            Text(title).foregroundStyle(.secondary).fixedSize()
            ScrollingCodecName(value: value.isEmpty ? "—" : value)
        }
        .accessibilityElement(children: .combine)
    }

    private func trafficRow(_ title: String, statistics: RemoteTrafficStatistics?) -> some View {
        trafficRow(title,
                   inbound: RemoteNetworkSnapshot.bitrate(statistics?.inboundBitrate),
                   outbound: RemoteNetworkSnapshot.bitrate(statistics?.outboundBitrate),
                   loss: RemoteNetworkSnapshot.lossRate(statistics?.lossRate))
            .accessibilityLabel(String(format: NSLocalizedString("%1$@，接收 %2$@，发送 %3$@，丢包率 %4$@", comment: ""), String(describing: title), String(describing: RemoteNetworkSnapshot.bitrate(statistics?.inboundBitrate)), String(describing: RemoteNetworkSnapshot.bitrate(statistics?.outboundBitrate)), String(describing: RemoteNetworkSnapshot.lossRate(statistics?.lossRate))))
    }

    private func trafficRow(_ title: String, inbound: String,
                            outbound: String, loss: String) -> some View {
        HStack(spacing: 4) {
            Text(title).frame(width: 48, alignment: .leading)
            Text(inbound).frame(maxWidth: .infinity, alignment: .trailing)
            Text(outbound).frame(maxWidth: .infinity, alignment: .trailing)
            Text(loss).frame(width: 46, alignment: .trailing)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .padding(.horizontal, 4)
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }
}

private struct FloatingVideoSettings: View {
    @ObservedObject var session: RemoteSessionModel
    @State private var showingResolutions = false

    var body: some View {
        let display = session.displayResolutions.display(session.selectedDisplay)
        let canChooseResolution = session.isConnected && !session.displayResolutions.pending
            && !session.privacyScreen.unlockNotice && display?.modes.isEmpty == false

        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(NSLocalizedString("被控端分辨率", comment: ""))
                    .font(.caption).foregroundStyle(.secondary)
                Button {
                    showingResolutions = true
                } label: {
                    HStack {
                        Text(display?.current.label ?? NSLocalizedString("设备不支持", comment: ""))
                        Spacer()
                        Image(systemName: "chevron.forward")
                            .accessibilityHidden(true)
                    }
                    .font(.subheadline).padding(10)
                    .background(SessionTheme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .disabled(!canChooseResolution)
                if session.displayResolutions.pending {
                    Text(NSLocalizedString("等待电脑端确认…", comment: "")).font(.caption).foregroundStyle(.secondary)
                } else if session.displayResolutions.failed {
                    Text(NSLocalizedString("调整失败，请重试。", comment: "")).font(.caption).foregroundStyle(.secondary)
                }
            }
            settingRow(NSLocalizedString("画面质量", comment: ""), options: [NSLocalizedString("低", comment: ""), NSLocalizedString("中", comment: ""), NSLocalizedString("高", comment: "")],
                       values: [0, 1, 2], selection: Binding(
                        get: { session.videoSettings.selection.quality },
                        set: { session.updateVideoSettings(quality: $0) }
                       ))
            settingRow(NSLocalizedString("画面采集帧率", comment: ""), options: ["30 fps", "60 fps"],
                       values: [30, 60], selection: Binding(
                        get: { session.videoSettings.selection.frameRate },
                        set: { session.updateVideoSettings(frameRate: $0) }
                       ))
            settingRow(NSLocalizedString("画面偏好", comment: ""), options: VideoAdaptationPolicy.allCases.map(\.title),
                       values: VideoAdaptationPolicy.allCases.map { $0.bridgeValue.rawValue },
                       selection: Binding(
                        get: { session.videoSettings.selection.preference },
                        set: { session.updateVideoSettings(preference: $0) }
                       ))
        }
        .padding(.vertical, 2)
        .sheet(isPresented: $showingResolutions) {
            if let display {
                DisplayResolutionList(display: display) { mode in
                    session.updateDisplayResolution(mode, displayID: display.display_id, displayKey: display.display_key)
                }
            }
        }
        .onValueChange(of: canChooseResolution ? display?.display_key : nil) { _ in
            showingResolutions = false
        }
    }

    private func settingRow(_ title: String, options: [String], values: [Int],
                            selection: Binding<Int>) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            SessionSegmentedControl(options: options, values: values, selection: selection)
                .disabled(!session.canChangeVideoSettings)
        }
    }
}

private struct DisplayResolutionList: View {
    let display: RemoteDisplayResolutionInfo
    let select: (RemoteDisplayResolution) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let modes = Set(display.modes).sorted { ($0.width, $0.height) > ($1.width, $1.height) }
        NavigationStack {
            List(modes, id: \.self) { mode in
                Button {
                    select(mode)
                    dismiss()
                } label: {
                    HStack {
                        Text(mode.label).foregroundStyle(.primary)
                        Spacer()
                        if mode == display.current {
                            Image(systemName: "checkmark").accessibilityHidden(true)
                        }
                    }
                }
                .accessibilityAddTraits(mode == display.current ? .isSelected : [])
            }
            .navigationTitle(NSLocalizedString("被控端分辨率", comment: ""))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(NSLocalizedString("取消", comment: "")) { dismiss() }
                }
            }
        }
    }
}

private struct FloatingControlButton: View {
    let title: String
    let symbol: String
    var selected = false
    var tint: Color? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            FloatingControlLabel(title: title, symbol: symbol, selected: selected, tint: tint)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// 方形功能块：图标在上、文字在下；灰底，开启（selected）时为蓝底。
private struct FloatingControlLabel: View {
    let title: String
    let symbol: String
    var selected = false
    var tint: Color? = nil

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 24, weight: .regular))
                // 固定图标区域高度，不同宽高比的图标下文字仍能对齐。
                .frame(height: 28)
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.7)
        }
        .foregroundStyle(tint ?? Color.white)
        .padding(.horizontal, 6)
        .frame(width: 88, height: 88)
        // 开启状态（如声音、隐私屏）用蓝底高亮，一眼可辨。
        .background(selected ? MobileTheme.brand : SessionTheme.tile, in: shape)
        .contentShape(shape)
    }
}

private struct RemoteCursorOverlay: View {
    let normalizedPosition: CGPoint
    let normalizedVisualOffset: CGPoint
    let contentSize: CGSize
    let viewportScale: CGFloat
    let shape: Int

    var body: some View {
        let scale = max(viewportScale, 0.0001)
        let x = min(max(normalizedPosition.x + normalizedVisualOffset.x, 0), 1) *
            contentSize.width
        let y = min(max(normalizedPosition.y + normalizedVisualOffset.y, 0), 1) *
            contentSize.height
        let offset = RemoteCursorGlyph.hotspotOffset(for: shape)

        ZStack(alignment: .topLeading) {
            RemoteCursorGlyph(shape: shape)
                // The cursor lives inside the exact same transformed view as
                // the decoded frame, so its anchor cannot drift from video
                // because of an independently reconstructed transform. Undo
                // the outer zoom for the glyph itself and pre-divide the
                // hotspot offset so the cursor remains a constant screen size.
                .scaleEffect(1 / scale, anchor: .center)
                .position(x: x + offset.x / scale,
                          y: y + offset.y / scale)
        }
        .frame(width: contentSize.width, height: contentSize.height,
               alignment: .topLeading)
    }
}

private struct RemoteCursorGlyph: View {
    let shape: Int

    var body: some View {
        Group {
            if shape == 0 {
                ZStack {
                    RemoteCursorArrowShape()
                        .stroke(Color.black, lineWidth: 1.75)
                    RemoteCursorArrowShape()
                        .fill(Color.white)
                }
                .frame(width: 12, height: 15)
            } else if shape == 7 {
                ZStack {
                    RemoteIBeamShape()
                        .stroke(Color.black, lineWidth: 2.5)
                    RemoteIBeamShape()
                        .stroke(Color.white, lineWidth: 1)
                }
                .frame(width: 12, height: 15)
            } else {
                Image(systemName: availableSymbolName)
                    .font(.system(size: 10.5, weight: .black))
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(.white)
                    .shadow(color: .black, radius: 0.75)
            }
        }
        .frame(width: 15, height: 15)
        .accessibilityHidden(true)
    }

    static func hotspotOffset(for shape: Int) -> CGPoint {
        switch shape {
        case 0:
            // The arrow path's visual tip is near (2.5, 0.6) inside its
            // 15-point container, rather than at the container origin.
            return CGPoint(x: 5, y: 7)
        case 3:
            return CGPoint(x: 4.5, y: 4.5)
        default:
            return .zero
        }
    }

    private var availableSymbolName: String {
        let desired: String
        switch shape {
        case 2: desired = "questionmark.circle.fill"
        case 3: desired = "hand.point.up.left.fill"
        case 4: desired = "arrow.triangle.2.circlepath"
        case 5: desired = "hourglass"
        case 6: desired = "scope"
        case 8: desired = "arrow.turn.up.right"
        case 9: desired = "plus.square.on.square"
        case 10: desired = "arrow.up.and.down.and.arrow.left.and.right"
        case 11, 12: desired = "nosign"
        case 13, 14: desired = "hand.raised.fill"
        case 15, 25: desired = "arrow.left.and.right"
        case 16, 26: desired = "arrow.up.and.down"
        case 17: desired = "arrow.up"
        case 18: desired = "arrow.right"
        case 19: desired = "arrow.down"
        case 20: desired = "arrow.left"
        case 21: desired = "arrow.up.right"
        case 22: desired = "arrow.up.left"
        case 23: desired = "arrow.down.right"
        case 24: desired = "arrow.down.left"
        case 27: desired = "arrow.up.right.and.arrow.down.left"
        case 28: desired = "arrow.up.left.and.arrow.down.right"
        default: desired = "arrow.up.left"
        }
        return UIImage(systemName: desired) == nil ? "arrow.up.left" : desired
    }
}

private struct RemoteCursorArrowShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + rect.width * 0.08,
                              y: rect.minY + rect.height * 0.04))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.08,
                                 y: rect.minY + rect.height * 0.78))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.34,
                                 y: rect.minY + rect.height * 0.60))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.55,
                                 y: rect.minY + rect.height * 0.94))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.73,
                                 y: rect.minY + rect.height * 0.84))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.52,
                                 y: rect.minY + rect.height * 0.51))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.88,
                                 y: rect.minY + rect.height * 0.49))
        path.closeSubpath()
        return path
    }
}

private struct RemoteIBeamShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let centerX = rect.midX
        let top = rect.minY + 2
        let bottom = rect.maxY - 2
        path.move(to: CGPoint(x: centerX, y: top))
        path.addLine(to: CGPoint(x: centerX, y: bottom))
        path.move(to: CGPoint(x: rect.minX + 5, y: top))
        path.addLine(to: CGPoint(x: rect.maxX - 5, y: top))
        path.move(to: CGPoint(x: rect.minX + 5, y: bottom))
        path.addLine(to: CGPoint(x: rect.maxX - 5, y: bottom))
        return path
    }
}
