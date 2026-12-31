import AppKit
import CryptoKit
import ServiceManagement

@main
final class App: NSObject, NSApplicationDelegate {
    private var bridge: Bridge?
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let status = NSMenuItem(title: tr("Starting", "正在启动"), action: nil, keyEquivalent: "")
    private let pause = NSMenuItem(title: tr("Pause", "暂停同步"), action: #selector(togglePause), keyEquivalent: "")
    private let login = NSMenuItem(title: tr("Start at login", "登录时启动"), action: #selector(toggleLogin), keyEquivalent: "")

    static func main() {
        let app = NSApplication.shared
        let delegate = App()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_: Notification) {
        let menu = NSMenu()
        for entry in [status, .separator(), pause, login, .separator()] { menu.addItem(entry) }
        pause.target = self
        login.target = self
        menu.addItem(withTitle: tr("Quit", "退出"), action: #selector(NSApplication.terminate), keyEquivalent: "q")
        item.menu = menu

        if !UserDefaults.standard.bool(forKey: "loginConfigured") {
            try? SMAppService.mainApp.register()
            UserDefaults.standard.set(true, forKey: "loginConfigured")
        }
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off

        let file = URL.applicationSupportDirectory.appending(path: "ClipBridge/key")
        guard let text = try? String(contentsOf: file, encoding: .utf8),
              let key = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)), key.count == 32
        else { return show(tr("Pairing key is missing", "缺少配对密钥"), ok: false) }
        let bridge = Bridge(pasteboard: .general, key: SymmetricKey(data: key))
        bridge.onStatus = { [weak self] in self?.show($0, ok: $1) }
        self.bridge = bridge
        show(tr("Looking for the other Mac", "正在查找另一台 Mac"), ok: false)
        bridge.start()
    }

    private func show(_ text: String, ok: Bool) {
        status.title = text
        let symbol = bridge?.paused == true ? "pause.circle" : ok ? "doc.on.clipboard" : "exclamationmark.triangle"
        item.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: text)
        item.button?.toolTip = text
        NSLog("ClipBridge: %@", text)
    }

    @objc private func togglePause() {
        guard let bridge else { return }
        bridge.paused.toggle()
        pause.state = bridge.paused ? .on : .off
        if bridge.paused { show(tr("Paused", "已暂停"), ok: true) }
    }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        try? service.status == .enabled ? service.unregister() : service.register()
        login.state = service.status == .enabled ? .on : .off
    }
}
