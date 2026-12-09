import AppKit
import SwiftUI
import UniformTypeIdentifiers

@main
@MainActor
enum TeleprompterMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory) // menu bar only, no Dock icon
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var model: PrompterModel!
    private var panelController: PanelController!
    private var hotkeys: HotkeyManager!
    private var bindings: [HotkeyBinding] = []
    private var statusItem: NSStatusItem!
    private var editorWindow: NSWindow?
    private var settingsWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        model = PrompterModel(speech: AnalyzerSpeechSource())
        model.start()

        let host = NSHostingView(rootView: PrompterView(model: model))
        host.sizingOptions = []
        panelController = PanelController(model: model, content: host)

        bindings = HotkeyBinding.load()
        hotkeys = HotkeyManager { [weak self] action in self?.perform(action) }
        hotkeys.register(bindings)
        model.hotkeyUnavailable = hotkeys.unavailable

        setupStatusItem()
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.stopVoice()
        hotkeys.unregister()
    }

    // MARK: Actions

    private func perform(_ action: HotkeyAction) {
        switch action {
        case .startPause: model.togglePlay()
        case .reset: model.reset()
        case .lineUp: model.nudge(-1)
        case .lineDown: model.nudge(1)
        case .hideShow: model.togglePanel()
        case .clickThrough: model.toggleClickThrough()
        case .fontUp: model.adjustFont(2)
        case .fontDown: model.adjustFont(-2)
        case .voiceManual: model.toggleMode()
        }
    }

    // MARK: Status item

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "text.justify", accessibilityDescription: "Teleprompter")
        }
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        rebuild(menu)
    }

    func menuNeedsUpdate(_ menu: NSMenu) { rebuild(menu) }

    private func rebuild(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ sel: Selector, key: String = "", checked: Bool = false) {
            let item = NSMenuItem(title: title, action: sel, keyEquivalent: key)
            item.target = self
            item.state = checked ? .on : .off
            menu.addItem(item)
        }
        let status = NSMenuItem(title: model.footerText, action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        if model.lastFailure == .micDenied { add("Open Microphone Settings\u{2026}", #selector(openMicSettings)) }
        if model.lastFailure == .modelUnavailable { add("Retry voice", #selector(retryVoice)) }
        menu.addItem(.separator())
        add(model.isListening ? "Pause listening (\u{2303}\u{2325}P)" : "Start listening (\u{2303}\u{2325}P)", #selector(togglePlay))
        add("Voice mode (\u{2303}\u{2325}V)", #selector(toggleMode), checked: model.mode == .voice)
        add("Reset to top (\u{2303}\u{2325}R)", #selector(resetScript))
        add("Show panel (\u{2303}\u{2325}H)", #selector(togglePanel), checked: model.panelVisible)
        add("Click-through (\u{2303}\u{2325}C)", #selector(toggleClickThrough), checked: model.clickThrough)
        menu.addItem(.separator())
        add("Edit Script\u{2026}", #selector(openEditor))
        add("Open Script File\u{2026}", #selector(openFile))
        add("Settings\u{2026}", #selector(openSettings), key: ",")
        menu.addItem(.separator())
        add("Quit Teleprompter", #selector(quit), key: "q")
    }

    @objc private func togglePlay() { model.togglePlay() }
    @objc private func toggleMode() { model.toggleMode() }
    @objc private func resetScript() { model.reset() }
    @objc private func togglePanel() { model.togglePanel() }
    @objc private func toggleClickThrough() { model.toggleClickThrough() }
    @objc private func retryVoice() { model.retryVoice() }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func openMicSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openFile() {
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText, .text] + (UTType(filenameExtension: "md").map { [$0] } ?? [])
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { model.loadFile(url) }
    }

    @objc private func openEditor() {
        if editorWindow == nil {
            editorWindow = makeWindow(title: "Teleprompter Script", content: ScriptEditorView(model: model), resizable: true)
        }
        show(editorWindow)
    }

    @objc private func openSettings() {
        if settingsWindow == nil {
            settingsWindow = makeWindow(title: "Teleprompter Settings",
                                        content: SettingsView(model: model, bindings: bindings), resizable: false)
        }
        show(settingsWindow)
    }

    private func makeWindow<V: View>(title: String, content: V, resizable: Bool) -> NSWindow {
        var mask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
        if resizable { mask.insert(.resizable) }
        let w = NSWindow(contentViewController: NSHostingController(rootView: content))
        w.styleMask = mask
        w.title = title
        w.isReleasedWhenClosed = false
        w.center()
        return w
    }

    private func show(_ window: NSWindow?) {
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}
