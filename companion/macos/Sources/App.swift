import AppKit
import CoreGraphics
import Darwin

@MainActor final class Companion: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var server: Server?
    private var capture: AudioCapture?
    private var session: UUID?
    private var starting = false
    private var message = "Idle · choose a mode to start"

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let symbol = NSImage(systemSymbolName: "waveform", accessibilityDescription: "PixelViz") {
            item.button?.image = symbol
        } else {
            item.button?.title = "PixelViz"
        }
        item.button?.toolTip = "PixelViz Companion"
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        menu.addItem(NSMenuItem(title: message, action: nil, keyEquivalent: ""))
        add("Start System Audio", #selector(startAudio), to: menu, enabled: session == nil)
        add("Start Test Pattern", #selector(startDemo), to: menu, enabled: session == nil)
        add("Stop", #selector(stop), to: menu, enabled: session != nil && !starting)
        menu.addItem(.separator())
        let addresses = Self.addresses()
        for address in addresses {
            add("Copy \(address):\(Server.port)", #selector(copyAddress(_:)), to: menu,
                value: "\(address):\(Server.port)")
        }
        if addresses.isEmpty {
            menu.addItem(NSMenuItem(title: "No Wi-Fi or Ethernet IPv4 address", action: nil, keyEquivalent: ""))
        }
        add("Copy Emulator Address", #selector(copyAddress(_:)), to: menu, value: "127.0.0.1:\(Server.port)")
        add("Open Recording Settings", #selector(openSettings), to: menu)
        menu.addItem(.separator())
        add("Quit PixelViz Companion", #selector(quit), to: menu, key: "q")
    }

    private func add(_ label: String, _ action: Selector, to menu: NSMenu, enabled: Bool = true,
                     value: String? = nil, key: String = "") {
        let entry = NSMenuItem(title: label, action: action, keyEquivalent: key)
        entry.target = self
        entry.representedObject = value
        entry.isEnabled = enabled
        menu.addItem(entry)
    }

    @objc private func copyAddress(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }

    @objc private func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func startAudio() {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            message = "Grant recording access, then reopen PixelViz"
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Allow system audio capture"
            alert.informativeText = "In Privacy & Security, allow recording for PixelViz Companion, then quit and reopen it. PixelViz uses system audio only. It does not send screen images, microphone audio, or raw sound."
            alert.addButton(withTitle: "Open Settings")
            alert.addButton(withTitle: "Later")
            if alert.runModal() == .alertFirstButtonReturn { openSettings() }
            return
        }
        start(demo: false)
    }

    @objc private func startDemo() { start(demo: true) }

    private func start(demo: Bool) {
        guard session == nil else { return }
        let id = UUID()
        session = id
        starting = true
        message = "Starting…"
        let feed = Feed(demo: demo)
        Task { [self] in
            do {
                if !demo {
                    let source = AudioCapture(feed: feed) { [weak self] error in
                        DispatchQueue.main.async {
                            guard let self, self.session == id else { return }
                            self.fail("Audio stopped: \(error.localizedDescription)")
                        }
                    }
                    capture = source
                    try await source.start()
                    guard session == id else { await source.stop(); return }
                }
                let listener = try Server(feed: feed)
                server = listener
                listener.start { [weak self] state in
                    DispatchQueue.main.async {
                        guard let self, self.session == id else { return }
                        switch state {
                        case .ready:
                            self.starting = false
                            self.message = demo ? "Test pattern · port \(Server.port)" : "System audio · port \(Server.port)"
                        case .failed(let error), .waiting(let error):
                            self.fail("Port \(Server.port): \(error.localizedDescription)")
                        default: break
                        }
                    }
                }
            } catch {
                guard session == id else { return }
                fail(error.localizedDescription)
            }
        }
    }

    private func fail(_ detail: String) {
        stop()
        message = detail
    }

    @objc private func stop() {
        session = nil
        starting = false
        server?.stop()
        server = nil
        if let capture {
            Task { await capture.stop() }
            self.capture = nil
        }
        message = "Idle · choose a mode to start"
    }

    @objc private func quit() { NSApp.terminate(nil) }

    private static func addresses() -> [String] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return [] }
        defer { freeifaddrs(first) }
        var result = Set<String>()
        var entry: UnsafeMutablePointer<ifaddrs>? = first
        while let current = entry {
            let iface = current.pointee
            entry = iface.ifa_next
            guard let addr = iface.ifa_addr, addr.pointee.sa_family == sa_family_t(AF_INET),
                  iface.ifa_flags & UInt32(IFF_UP | IFF_RUNNING) == UInt32(IFF_UP | IFF_RUNNING),
                  String(cString: iface.ifa_name).hasPrefix("en") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let address = String(cString: host)
                if !address.hasPrefix("169.254.") { result.insert(address) }
            }
        }
        return result.sorted()
    }
}

@main struct PixelViz {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = Companion()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
