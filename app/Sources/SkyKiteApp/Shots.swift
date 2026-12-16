import AppKit
import SkyKiteClient
import SkyKiteCore
import SwiftUI

/// `SkyKiteApp --shot popover|settings`: render one window with sample data offline.
enum Shots {
    static var keep: [AnyObject] = []

    static func run(name: String, argv: [String]) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        if let i = argv.firstIndex(of: "--theme"), i + 1 < argv.count {
            app.appearance = NSAppearance(named: argv[i + 1] == "dark" ? .darkAqua : .aqua)
        }
        let state = sample(for: name)
        let w: NSWindow
        switch name {
        case "popover", "popover-background", "popover-preview":
            let host = NSHostingView(rootView: PopoverView(state: state)
                .background(P.surface)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.popover))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.popover).stroke(P.hairline, lineWidth: 0.5)))
            let size = host.fittingSize
            w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.contentView = host
        case "popover-scope":
            let host = NSHostingView(rootView: ScopeMenuPreviewShot(state: state))
            let size = host.fittingSize
            w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.contentView = host
        default:
            w = AppWindows.make(name, state: state)
        }
        if let i = argv.firstIndex(of: "--render"), i + 1 < argv.count, let v = w.contentView {
            if v.bounds.isEmpty {
                let fit = v.fittingSize
                w.setContentSize(NSSize(width: max(fit.width, 440), height: max(fit.height, 560)))
            }
            w.displayIfNeeded()
            v.layoutSubtreeIfNeeded()
            guard let bitmap = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { exit(1) }
            v.cacheDisplay(in: v.bounds, to: bitmap)
            try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: argv[i + 1]))
            exit(0)
        }
        w.level = .floating
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        w.center()
        w.orderFrontRegardless()
        keep.append(w)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            let mainH = CGDisplayBounds(CGMainDisplayID()).height
            let f = w.frame
            let s = String(format: "%.0f,%.0f,%.0f,%.0f", f.minX, mainH - f.maxY, f.width, f.height)
            if let i = argv.firstIndex(of: "--frame-file"), i + 1 < argv.count {
                try? String(w.windowNumber).write(toFile: argv[i + 1], atomically: true, encoding: .utf8)
            }
            print("window \(w.windowNumber) \(s)")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { exit(0) }
        app.run()
    }

    static func sample(for name: String) -> AppState {
        let s = AppState.shared
        s.provider = "Gemini"
        s.model = "gemini-3.1-flash-lite"
        s.status = .connected
        s.label = .idle
        s.permissionsDismissed = true
        s.sampleTargetName = nil
        s.current = nil
        s.lastOutcome = nil

        switch name {
        case "popover-background":
            s.mode = .background
            s.target = NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == "com.apple.finder" }
            s.sampleTargetName = "Notes"
            s.label = .working
            s.current = ActiveTask(
                id: "t_demo_bg",
                title: "Draft weekly release notes in Notes",
                started: Date().addingTimeInterval(-6),
                steps: [
                    Step(id: "c1", line: "click 320 180", text: "Focused note editor", status: .done, totalMs: 420),
                    Step(id: "c2", line: "type [hidden]", text: "Typed text", status: .done, totalMs: 680),
                    Step(id: "c3", line: "inspect", text: "Verifying result…", status: .active),
                ]
            )
        case "popover-scope":
            s.mode = .background
            s.target = nil
            s.sampleTargetName = "Notes"
            s.lastOutcome = nil
        case "popover-preview":
            s.mode = .dryRun
            s.target = nil
            s.lastOutcome = nil
        default:
            s.mode = .drive
            s.target = nil
            s.lastOutcome = LastOutcome(
                title: "Open Terminal and run ls",
                summary: "Opened Terminal and ran ls.",
                ok: true,
                steps: 3,
                duration: 4.2
            )
        }
        return s
    }
}

/// Offline preview showing the single-app Scope selector expanded cleanly over the popover.
private struct ScopeMenuPreviewShot: View {
    @ObservedObject var state: AppState

    private struct AppEntry {
        let name: String
        let path: String
        let selected: Bool
    }

    private let sampleApps: [AppEntry] = [
        .init(name: "Notes", path: "/System/Applications/Notes.app", selected: true),
        .init(name: "Safari", path: "/Applications/Safari.app", selected: false),
        .init(name: "Terminal", path: "/System/Applications/Utilities/Terminal.app", selected: false),
    ]

    var body: some View {
        ZStack(alignment: .topTrailing) {
            PopoverView(state: state)
                .background(P.surface)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.popover))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.popover).stroke(P.hairline, lineWidth: 0.5))
                .padding(.bottom, 128)

            VStack(alignment: .leading, spacing: 2) {
                menuRow(icon: "display", title: "All Screen", selected: false)
                Divider().padding(.vertical, 3)
                Text("Background · hands-free")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(P.ink3)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                ForEach(sampleApps, id: \.name) { app in
                    appRow(app)
                }
                Divider().padding(.vertical, 3)
                Text("Safe preview")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(P.ink3)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                menuRow(icon: "eye", title: "Preview only (Dry-run)", selected: false)
                menuRow(icon: "play.circle", title: "Run 10s Demo", selected: false)
            }
            .padding(6)
            .frame(width: 214)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(P.surface))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(P.hairlineStrong, lineWidth: 0.6))
            .shadow(color: .black.opacity(0.16), radius: 14, y: 6)
            .padding(.top, 34)
            .padding(.trailing, 34)
        }
        .padding(8)
        .background(Color.clear)
    }

    private func menuRow(icon: String, title: String, selected: Bool) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 11.5))
                .foregroundStyle(selected ? .white : P.ink2)
                .frame(width: 16)
            Text(title)
                .font(.system(size: 12.5))
                .foregroundStyle(selected ? .white : P.ink)
            Spacer()
        }
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? P.canopy : Color.clear))
    }

    private func appRow(_ app: AppEntry) -> some View {
        HStack(spacing: 7) {
            if app.selected {
                Image(systemName: "checkmark")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 16)
            } else {
                Image(nsImage: NSWorkspace.shared.icon(forFile: app.path))
                    .resizable()
                    .frame(width: 16, height: 16)
            }
            Text(app.name)
                .font(.system(size: 12.5, weight: app.selected ? .medium : .regular))
                .foregroundStyle(app.selected ? .white : P.ink)
            Spacer()
        }
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(RoundedRectangle(cornerRadius: 6).fill(app.selected ? P.canopy : Color.clear))
    }
}
