import Cocoa
import Carbon.HIToolbox
import ServiceManagement

let args = CommandLine.arguments
if args.count >= 2, ["--get", "--set"].contains(args[1]) {
    var c: Int32 = 0, m: Int32 = 0
    if args[1] == "--set" {
        guard args.count == 3, let v = Int32(args[2]), (0...100).contains(v) else { print("usage: --set 0-100"); exit(2) }
        print(dock_set(0x10, v) ? "ok" : "failed")
    }
    guard dock_get(0x10, &c, &m) else { print("no reply"); exit(1) }
    print("brightness \(c)/\(m)"); exit(0)
}

/// One monitor setting: a slider row that always sends only the newest value.
final class Control: NSObject {
    static let queue = DispatchQueue(label: "ddc")
    let vcp: UInt8, name: String
    let view = NSView(frame: NSRect(x: 0, y: 0, width: 270, height: 50))
    let slider = NSSlider(value: 0, minValue: 0, maxValue: 100, target: nil, action: nil)
    let label = NSTextField(labelWithString: "")
    private(set) var value: Int?
    private var pending: Int?, busy = false, check: DispatchWorkItem?
    var onFailure: () -> Void = {}

    init(_ vcp: UInt8, _ name: String) {
        self.vcp = vcp; self.name = name
        super.init()
        label.frame = NSRect(x: 16, y: 28, width: 238, height: 17)
        slider.frame = NSRect(x: 14, y: 4, width: 242, height: 22)
        slider.target = self; slider.action = #selector(moved); slider.isContinuous = true
        slider.setAccessibilityLabel(name)
        view.addSubview(label); view.addSubview(slider); render()
    }
    func render() {
        label.stringValue = value.map { "\(name): \($0)%" } ?? "\(name): Monitor not found"
        slider.isEnabled = value != nil
        if let v = value { slider.integerValue = v }
    }
    @objc func moved() { set(slider.integerValue) }
    func set(_ v: Int) {
        value = min(100, max(0, v)); pending = value; render(); pump()
    }
    private func pump() {
        guard !busy, let v = pending else { return }
        pending = nil; busy = true
        Self.queue.async {
            _ = dock_send(self.vcp, Int32(v))
            DispatchQueue.main.async {
                self.busy = false
                if self.pending != nil { self.pump() } else { self.verifySoon() }
            }
        }
    }
    /// Read back once the user has stopped, and resend if the monitor missed the last step.
    private func verifySoon() {
        check?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, !self.busy, self.pending == nil, let v = self.value else { return }
            self.busy = true
            Self.queue.async {
                var c: Int32 = 0, m: Int32 = 0
                let ok = (dock_get(self.vcp, &c, &m) && c == Int32(v)) || dock_set(self.vcp, Int32(v))
                DispatchQueue.main.async {
                    self.busy = false
                    if self.pending != nil { self.pump() } else if !ok { self.onFailure(); self.refresh() }
                }
            }
        }
        check = w; DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: w)
    }
    func refresh(_ done: @escaping () -> Void = {}) {
        Self.queue.async {
            var c: Int32 = 0, m: Int32 = 0
            let ok = dock_get(self.vcp, &c, &m)
            DispatchQueue.main.async {
                if !self.busy && self.pending == nil { self.value = ok ? Int(c) : nil; self.render() }
                done()
            }
        }
    }
}

final class HUD {
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 220, height: 56), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    private let text = NSTextField(labelWithString: ""), bar = NSLevelIndicator()
    private var hide: DispatchWorkItem?
    init() {
        let v = NSVisualEffectView(frame: panel.frame); v.material = .hudWindow; v.state = .active
        v.wantsLayer = true; v.layer?.cornerRadius = 14; v.layer?.masksToBounds = true
        text.frame = NSRect(x: 16, y: 29, width: 188, height: 18); text.alignment = .center
        bar.frame = NSRect(x: 16, y: 10, width: 188, height: 14); bar.levelIndicatorStyle = .continuousCapacity; bar.maxValue = 100
        v.addSubview(text); v.addSubview(bar)
        panel.contentView = v; panel.isOpaque = false; panel.backgroundColor = .clear
        panel.level = .statusBar; panel.ignoresMouseEvents = true; panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    }
    func show(_ s: String, _ level: Int) {
        text.stringValue = s; bar.integerValue = level
        if let f = NSScreen.main?.visibleFrame { panel.setFrameOrigin(NSPoint(x: f.midX - 110, y: f.minY + 90)) }
        panel.orderFrontRegardless(); hide?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.panel.orderOut(nil) }
        hide = w; DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: w)
    }
}

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let brightness = Control(0x10, "Brightness"), contrast = Control(0x12, "Contrast")
    var item: NSStatusItem!, hud: HUD!, tap: CFMachPort?, repeater: Timer?
    let keysItem = NSMenuItem(title: "Use Keyboard Brightness Keys", action: #selector(toggleKeys), keyEquivalent: "")
    let loginItem = NSMenuItem(title: "Start at Login", action: #selector(toggleLogin), keyEquivalent: "")

    func applicationDidFinishLaunching(_: Notification) {
        hud = HUD()
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "sun.max", accessibilityDescription: "Monitor brightness")
        let menu = NSMenu(); menu.delegate = self
        for c in [brightness, contrast] {
            let i = NSMenuItem(); i.view = c.view; menu.addItem(i)
            c.onFailure = { [weak self] in self?.hud.show("Monitor did not respond", 0) }
            c.refresh()
        }
        menu.addItem(.separator())
        let hint = NSMenuItem(title: "Shortcuts: ⌃⌥⌘↑ and ⌃⌥⌘↓", action: nil, keyEquivalent: ""); hint.isEnabled = false
        menu.addItem(hint)
        for i in [keysItem, loginItem] { i.target = self; menu.addItem(i) }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Dock Brightness", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu

        registerHotKeys()
        if UserDefaults.standard.bool(forKey: "mediaKeys") { startTap() }
        // First launch of the installed copy: the user asked for start at login.
        if !UserDefaults.standard.bool(forKey: "loginConfigured"), Bundle.main.bundlePath.contains("/Applications/") {
            do { try SMAppService.mainApp.register(); UserDefaults.standard.set(true, forKey: "loginConfigured") }
            catch { NSLog("login item: \(error)") }
        }
    }
    func menuWillOpen(_: NSMenu) {
        brightness.refresh(); contrast.refresh()
        keysItem.state = tap != nil ? .on : .off
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }
    func step(_ d: Int) {
        let apply = {
            guard let v = self.brightness.value else { self.hud.show("Monitor not found", 0); return }
            self.brightness.set(v + d)
            self.hud.show("Brightness \(self.brightness.value!)%", self.brightness.value!)
        }
        if brightness.value == nil { brightness.refresh(apply) } else { apply() }
    }

    // Carbon hot keys need no Accessibility permission, but do not auto-repeat.
    func registerHotKeys() {
        var specs = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        InstallEventHandler(GetApplicationEventTarget(), { _, e, _ in
            var id = EventHotKeyID()
            GetEventParameter(e, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            let d = id.id == 1 ? 5 : -5
            app.repeater?.invalidate(); app.repeater = nil
            if GetEventKind(e) == UInt32(kEventHotKeyPressed) {
                app.step(d)
                app.repeater = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { _ in
                    app.repeater = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { _ in app.step(d) }
                }
            }
            return noErr
        }, 2, &specs, nil, nil)
        for (id, key) in [(UInt32(1), kVK_UpArrow), (2, kVK_DownArrow)] {
            var ref: EventHotKeyRef?
            let r = RegisterEventHotKey(UInt32(key), UInt32(cmdKey | optionKey | controlKey), EventHotKeyID(signature: 0x44425254, id: id), GetApplicationEventTarget(), 0, &ref)
            if r != noErr { NSLog("hotkey \(id) failed: \(r)") }
        }
    }

    // Optional: real brightness keys. Needs Accessibility, so only on request.
    @objc func toggleKeys() {
        if let t = tap {
            CGEvent.tapEnable(tap: t, enable: false); CFMachPortInvalidate(t); tap = nil
            UserDefaults.standard.set(false, forKey: "mediaKeys"); return
        }
        UserDefaults.standard.set(true, forKey: "mediaKeys")
        if !AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary) { waitForTrust() } else { startTap() }
    }
    func waitForTrust() {
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { t in
            if AXIsProcessTrusted() { t.invalidate(); if self.tap == nil { self.startTap() } }
        }
    }
    func startTap() {
        let mask = CGEventMask(1 << 14 | 1 << CGEventType.keyDown.rawValue)
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask, callback: { _, type, e, _ in
            let pass = Unmanaged.passUnretained(e)
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let t = app.tap { CGEvent.tapEnable(tap: t, enable: true) }
                return pass
            }
            var dir = 0, down = true
            if type == .keyDown {
                let k = e.getIntegerValueField(.keyboardEventKeycode)
                dir = k == 144 ? 1 : k == 145 ? -1 : 0
            } else if let n = NSEvent(cgEvent: e), n.type == .systemDefined, n.subtype.rawValue == 8 {
                let k = (n.data1 & 0xFFFF0000) >> 16
                dir = k == 2 ? 1 : k == 3 ? -1 : 0
                down = (n.data1 & 0xFF00) >> 8 == 0x0A
            }
            guard dir != 0, app.brightness.value != nil else { return pass } // monitor absent: leave the key to macOS
            if down { app.step(5 * dir) }
            return nil
        }, userInfo: nil)
        guard let t = tap else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, t, 0), .commonModes)
    }
    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch { NSAlert(error: error).runModal() }
    }
}
let app = App()
NSApplication.shared.setActivationPolicy(.accessory)
NSApplication.shared.delegate = app
NSApplication.shared.run()
