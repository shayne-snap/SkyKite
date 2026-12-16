import AppKit
import Carbon
import Combine
import SkyKiteClient
import SkyKiteCore
import SwiftUI

// SkyKite: native pure-Swift macOS menu-bar app.
//
//   SkyKite.app                      normal launch
//   SkyKiteApp --shot popover|settings|history [--theme light|dark] [--render PATH]
//                                     render one window with sample data for screenshots

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    let state = AppState.shared
    var statusItem: NSStatusItem?
    let popover = NSPopover()
    var windows: [String: NSWindow] = [:]
    var hotkey: Hotkey?
    var statusObserver: AnyCancellable?

    func applicationDidFinishLaunching(_ n: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let btn = item.button {
            btn.image = StatusIcon.image(running: false)
            btn.imagePosition = .imageOnly
            btn.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            btn.target = self
            btn.action = #selector(togglePopover)
            btn.setAccessibilityLabel("SkyKite")
        }
        statusItem = item

        popover.behavior = .transient
        popover.delegate = self
        let popoverHost = NSHostingController(rootView: PopoverView(
            state: state,
            openSettings: { [weak self] in self?.show("settings") }
        ))
        popoverHost.sizingOptions = [.preferredContentSize]
        popover.contentViewController = popoverHost
        state.onSubmitDriveTask = { [weak self] in
            self?.popover.performClose(nil)
        }

        state.overlay.model.visible = true
        state.overlay.model.followPointer = false
        state.overlay.show()

        statusObserver = state.$menuBarText.sink { [weak self] text in
            guard let btn = self?.statusItem?.button else { return }
            let active = text != nil
            btn.image = StatusIcon.image(running: active)
            btn.imagePosition = active ? .imageLeading : .imageOnly
            btn.title = text.map { " \($0)" } ?? ""
            btn.setAccessibilityLabel(text.map { "SkyKite, \($0)" } ?? "SkyKite")
        }

        state.onTalkHotkeyChanged = { [weak self] preset in
            self?.registerTalkHotkey(preset)
        }
        registerTalkHotkey(state.talkHotkey)

        // If no API key is configured yet, pop open the menu-bar popover once so the
        // user immediately sees the inline setup card (with Get a key + Try Demo).
        if state.missingKey != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self, !self.popover.isShown else { return }
                self.togglePopover()
            }
        }
    }

    func registerTalkHotkey(_ preferred: TalkHotkey) {
        hotkey = nil
        var candidates: [TalkHotkey] = [preferred, .optionSpace, .controlOptionSpace, .controlShiftSpace]
        var seen = Set<TalkHotkey>()
        candidates = candidates.filter { seen.insert($0).inserted }

        for preset in candidates {
            let hk = Hotkey(
                keyCode: preset.carbonKeyCode,
                modifiers: preset.carbonModifiers,
                down: { [weak self] in self?.state.startListening() },
                up: { [weak self] in self?.state.stopListening() }
            )
            if hk.registered {
                hotkey = hk
                state.hotkeyLabel = preset.label
                return
            }
        }
        state.hotkeyLabel = "Mic"
    }

    func applicationWillTerminate(_ n: Notification) {
        state.session?.close()
    }

    @objc func togglePopover() {
        guard let b = statusItem?.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            popover.show(relativeTo: b.bounds, of: b, preferredEdge: .maxY)
            popover.contentViewController?.view.window?.makeKey()
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func show(_ name: String) {
        popover.performClose(nil)
        if let w = windows[name] {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let w = AppWindows.make(name, state: state)
        w.isReleasedWhenClosed = false
        w.center()
        windows[name] = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

enum AppWindows {
    static func make(_ name: String, state: AppState) -> NSWindow {
        let view: AnyView
        let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
        let title: String
        switch name {
        case "settings":
            view = AnyView(SettingsView(state: state))
            title = "Settings"
        default:
            view = AnyView(PopoverView(state: state).background(.regularMaterial))
            title = "SkyKite"
        }
        let host = NSHostingController(rootView: view)
        let w = NSWindow(contentViewController: host)
        w.styleMask = style
        w.title = title
        return w
    }
}

/// Menu-bar icon: Origami Kite outline as a monochrome template when idle, vibrant Coral dual-facet kite while active.
enum StatusIcon {
    static func image(running: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: true) { _ in
            let k: CGFloat = 15.0 / 28.0
            func pt(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: 1.5 + x * k, y: 1.5 + y * k) }
            let tip = pt(3.0, 3.0)
            let rightWing = pt(25.0, 10.9)
            let notch = pt(15.1, 15.1)
            let bottomWing = pt(10.9, 25.0)

            if running {
                let upper = NSBezierPath()
                upper.move(to: tip)
                upper.line(to: rightWing)
                upper.line(to: notch)
                upper.close()
                NSColor(srgbRed: 1.0, green: 0.56, blue: 0.38, alpha: 1).setFill()
                upper.fill()

                let lower = NSBezierPath()
                lower.move(to: tip)
                lower.line(to: notch)
                lower.line(to: bottomWing)
                lower.close()
                NSColor(srgbRed: 0.92, green: 0.21, blue: 0.34, alpha: 1).setFill()
                lower.fill()

                let ridge = NSBezierPath()
                ridge.move(to: tip)
                ridge.line(to: notch)
                ridge.lineWidth = 0.8
                NSColor.white.withAlphaComponent(0.55).setStroke()
                ridge.stroke()
            } else {
                let outline = NSBezierPath()
                outline.move(to: tip)
                outline.line(to: rightWing)
                outline.line(to: notch)
                outline.line(to: bottomWing)
                outline.close()
                outline.lineWidth = 1.35
                outline.lineJoinStyle = .round
                NSColor.black.setStroke()
                outline.stroke()

                let ridge = NSBezierPath()
                ridge.move(to: tip)
                ridge.line(to: notch)
                ridge.lineWidth = 0.9
                ridge.lineCapStyle = .round
                NSColor.black.withAlphaComponent(0.75).setStroke()
                ridge.stroke()
            }
            return true
        }
        img.isTemplate = !running
        return img
    }
}

private extension TalkHotkey {
    var carbonKeyCode: UInt32 { UInt32(kVK_Space) }
    var carbonModifiers: UInt32 {
        switch self {
        case .optionSpace: return UInt32(optionKey)
        case .controlOptionSpace: return UInt32(controlKey | optionKey)
        case .controlShiftSpace: return UInt32(controlKey | shiftKey)
        case .controlSpace: return UInt32(controlKey)
        }
    }
}

/// Global hotkey with press and release (push to talk), via Carbon.
final class Hotkey {
    var ref: EventHotKeyRef?
    var handler: EventHandlerRef?
    let down: () -> Void
    let up: () -> Void
    private(set) var registered = false

    init(keyCode: UInt32, modifiers: UInt32, down: @escaping () -> Void, up: @escaping () -> Void) {
        self.down = down
        self.up = up
        var types = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, data in
            guard let data, let event else { return noErr }
            let hk = Unmanaged<Hotkey>.fromOpaque(data).takeUnretainedValue()
            if GetEventKind(event) == UInt32(kEventHotKeyPressed) { hk.down() } else { hk.up() }
            return noErr
        }, 2, &types, me, &handler)
        let status = RegisterEventHotKey(keyCode, modifiers, EventHotKeyID(signature: OSType(0x534B_4B54), id: 1), GetApplicationEventTarget(), 0, &ref)
        registered = (status == noErr && ref != nil)
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
    }
}

// MARK: - Entry

let argv = CommandLine.arguments
let app = NSApplication.shared
if let i = argv.firstIndex(of: "--shot"), i + 1 < argv.count {
    Shots.run(name: argv[i + 1], argv: argv)
} else {
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
