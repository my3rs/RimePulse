import AppKit

/// 应用生命周期代理：实现关闭主窗口不退出并自动隐藏 Dock 图标，低内存后台常驻
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var closeObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // 延迟到窗口完成关闭后再检查可见普通窗口数量
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(80))
                self?.updateActivationPolicyIfNeeded()
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // 关闭主窗口后保持菜单栏常驻，不退出应用
        false
    }

    /// 恢复常规应用模式（显示 Dock 图标）并将应用置前
    static func activateMainApp() {
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// 若当前已无任何可见的普通窗口，切换为 `.accessory` 隐藏 Dock 图标
    private func updateActivationPolicyIfNeeded() {
        let hasVisibleMainWindow = NSApp.windows.contains { window in
            window.isVisible
                && window.level == .normal
                && window.canBecomeMain
                && !window.className.contains("MenuBarExtra")
        }

        if !hasVisibleMainWindow && NSApp.activationPolicy() != .accessory {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}
