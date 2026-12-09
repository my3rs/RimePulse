import AppKit
import Carbon
import Foundation
import IOKit.hid
import RimePulseCore

/// 通道 2：基于 macOS 原生 CGEventTap (.listenOnly) 的超轻量英文词捕获器
/// 严格隐私边界：密码框自动跳过并清空、支持黑名单应用、绝不落盘原始击键与上下文
final class EnglishWordTap: @unchecked Sendable {
    /// 默认屏蔽的隐私敏感应用与终端工具
    static let defaultBlacklistedBundleIDs: [String] = [
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.bitwarden.desktop",
        "com.apple.keychainaccess",
        "com.apple.Passwords",
        "com.apple.Terminal",
        "com.googlecode.iterm2"
    ]

    /// 检测是否已授予「输入监控」或「辅助功能」权限（任一授权即可创建 .listenOnly EventTap）
    static func hasPermission() -> Bool {
        CGPreflightListenEventAccess()
            || IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
            || AXIsProcessTrusted()
    }

    /// 触发系统「输入监控」权限登记（自动将 RimePulse 注册到系统设置列表中），随后再打开系统设置
    @MainActor
    static func requestPermissionAndOpenSettings() {
        // 先通过官方 IOHID + CoreGraphics API 触发 TCC 登记当前 App
        _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        _ = CGRequestListenEventAccess()

        // 延迟 0.5 秒再打开系统设置，确保系统已将本应用条目写入「输入监控」列表
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            openSystemPrivacySettings()
        }
    }

    /// 在 Finder 中定位当前运行的 RimePulse.app（方便特殊情况下直接拖入系统设置列表）
    @MainActor
    static func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    /// 打开系统设置 -> 隐私与安全性 -> 输入监控
    static func openSystemPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    private let onWordCommitted: @Sendable (String) -> Void
    private let stateQueue = DispatchQueue(label: "com.rimepulse.english-tap", qos: .utility)

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var workspaceObserver: NSObjectProtocol?
    private var inputSourceObserver: NSObjectProtocol?
    private var pendingTimer: DispatchSourceTimer?

    private var buffer = EnglishWordBuffer()
    private var blacklistedBundleIDs: Set<String>
    private var isCurrentAppBlacklisted: Bool = false
    /// 当前是否处于中文/第三方输入法（如鼠须管）；为 true 时跳过键盘流，避免把五笔/拼音编码误当英文词
    private var isCurrentInputSourceIME: Bool = false

    init(
        blacklistedBundleIDs: [String] = defaultBlacklistedBundleIDs,
        onWordCommitted: @escaping @Sendable (String) -> Void
    ) {
        self.blacklistedBundleIDs = Set(blacklistedBundleIDs)
        self.onWordCommitted = onWordCommitted
    }

    deinit {
        stop()
    }

    func updateBlacklist(_ bundleIDs: [String]) {
        stateQueue.async { [weak self] in
            guard let self else { return }
            self.blacklistedBundleIDs = Set(bundleIDs)
            DispatchQueue.main.async { [weak self] in
                self?.refreshCurrentFrontmostApp()
            }
        }
    }

    /// 启动只读键盘事件旁听；若尚未授予输入监控权限则返回 false
    @MainActor
    @discardableResult
    func start() -> Bool {
        guard eventTap == nil else { return true }
        guard Self.hasPermission() else { return false }

        refreshCurrentFrontmostApp()
        refreshCurrentInputSource()

        // 监听前台应用切换：缓存黑名单状态并在切应用时结算当前词，避免每次按键查询应用列表
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let bundleID = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            self?.handleAppActivated(bundleID: bundleID)
        }

        // 监听系统输入法切换：处于鼠须管等 IME 状态时自动跳过，避免五笔编码被误统计为英文词
        inputSourceObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshCurrentInputSource()
            }
        }

        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let instance = Unmanaged<EnglishWordTap>.fromOpaque(userInfo).takeUnretainedValue()
                instance.handleTapEvent(type: type, event: event)
                return Unmanaged.passUnretained(event)
            },
            userInfo: refcon
        ) else {
            stop()
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        self.eventTap = tap
        self.runLoopSource = source
        return true
    }

    func stop() {
        if let observer = workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            workspaceObserver = nil
        }
        if let observer = inputSourceObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
            inputSourceObserver = nil
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
        stateQueue.async { [weak self] in
            self?.pendingTimer?.cancel()
            self?.pendingTimer = nil
            _ = self?.buffer.invalidate(clearPending: true)
        }
    }

    // MARK: - 事件处理（极速纯内存操作）

    @MainActor
    private func refreshCurrentFrontmostApp() {
        let bundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        handleAppActivated(bundleID: bundleID)
    }

    private func handleAppActivated(bundleID: String?) {
        stateQueue.async { [weak self] in
            guard let self else { return }
            let blacklisted = bundleID.map { self.blacklistedBundleIDs.contains($0) } ?? false
            self.isCurrentAppBlacklisted = blacklisted
            if let committed = self.buffer.invalidate(clearPending: blacklisted) {
                self.onWordCommitted(committed)
            }
        }
    }

    @MainActor
    private func refreshCurrentInputSource() {
        let isIME = Self.detectCurrentInputSourceIsIME()
        stateQueue.async { [weak self] in
            guard let self else { return }
            self.isCurrentInputSourceIME = isIME
            if isIME {
                // 切到中文输入法时立即清空未结算缓冲
                _ = self.buffer.invalidate(clearPending: false)
            }
        }
    }

    /// 仅当当前是纯物理键盘布局（如 ABC / U.S.）时返回 false；处于鼠须管、拼音等 IME 时返回 true
    @MainActor
    private static func detectCurrentInputSourceIsIME() -> Bool {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else {
            return false
        }
        if let typePtr = TISGetInputSourceProperty(source, kTISPropertyInputSourceType) {
            let typeStr = Unmanaged<CFString>.fromOpaque(typePtr).takeUnretainedValue() as String
            if typeStr != (kTISTypeKeyboardLayout as String) {
                return true
            }
        }
        if let idPtr = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) {
            let sourceID = (Unmanaged<CFString>.fromOpaque(idPtr).takeUnretainedValue() as String).lowercased()
            if sourceID.contains("rime") || sourceID.contains("squirrel") || sourceID.contains("inputmethod") {
                return true
            }
        }
        return false
    }

    private func handleTapEvent(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return
        }
        guard type == .keyDown else { return }

        // 隐私第一道防线：处于系统密码输入框时立即清空并丢弃
        if IsSecureEventInputEnabled() {
            stateQueue.async { [weak self] in
                _ = self?.buffer.invalidate(clearPending: true)
            }
            return
        }

        let flags = event.flags
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)

        // 读取字符（极速栈缓冲，无堆分配）
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &length, unicodeString: &chars)
        let extractedChar: Character? = (length == 1)
            ? UnicodeScalar(chars[0]).map(Character.init)
            : nil

        let now = Date()
        stateQueue.async { [weak self] in
            guard let self, !self.isCurrentAppBlacklisted, !self.isCurrentInputSourceIME else { return }

            // 存在 Command / Option / Control 修饰键（快捷键、整词删除、粘贴等）直接作废当前词缓冲
            let hasShortcutModifier = !flags.intersection([.maskCommand, .maskAlternate, .maskControl]).isEmpty
            if hasShortcutModifier {
                if let committed = self.buffer.invalidate(clearPending: false) {
                    self.onWordCommitted(committed)
                }
                return
            }

            switch keyCode {
            case 51: // Backspace
                self.buffer.handleBackspace(at: now)
            case 36, 48, 49, 76: // Return, Tab, Space, Enter
                if let committed = self.buffer.handleDelimiter(at: now) {
                    self.onWordCommitted(committed)
                }
                self.schedulePendingFlushIfNeeded()
            case 53, 117, 123, 124, 125, 126: // Esc, ForwardDelete, 方向键
                if let committed = self.buffer.invalidate(clearPending: false) {
                    self.onWordCommitted(committed)
                }
            default:
                if let ch = extractedChar {
                    if let committed = self.buffer.appendCharacter(ch, at: now) {
                        self.onWordCommitted(committed)
                    }
                    self.schedulePendingFlushIfNeeded()
                }
            }
        }
    }

    /// 仅在存在待提交词时启动一次性 2.1 秒定时器，空闲时零唤醒
    private func schedulePendingFlushIfNeeded() {
        guard buffer.pendingWord != nil else {
            pendingTimer?.cancel()
            pendingTimer = nil
            return
        }
        pendingTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: stateQueue)
        timer.schedule(deadline: .now() + buffer.undoWindow + 0.1)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            if let committed = self.buffer.flushExpiredPending(at: Date()) {
                self.onWordCommitted(committed)
            }
            self.pendingTimer?.cancel()
            self.pendingTimer = nil
        }
        pendingTimer = timer
        timer.resume()
    }
}
