import AppKit
import AVFoundation
import SkyKiteAgent
import SkyKiteClient
import SkyKiteCore

/// `skykite-client run`: in-process headless SkyKite session for dev/CI.
enum Connect {
    static var session: ClientSession?
    static var overlay: OverlayController?

    static func envKeys() -> [String: String] {
        let env = ProcessInfo.processInfo.environment
        let names = ["OPENAI_API_KEY", "ANTHROPIC_API_KEY", "GEMINI_API_KEY", "GOOGLE_API_KEY", "CLAUDE_API_KEY", "OPENROUTER_API_KEY", "GROQ_API_KEY"]
        var out: [String: String] = [:]
        for k in names {
            if let v = env[k], !v.isEmpty { out[k] = v }
        }
        return out
    }

    static func run(_ args: Args) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        var cfg = SessionConfig()
        let provider = args.options["provider"] ?? "fake:demo"
        var agentCfg = AgentSettings(provider: provider, keys: envKeys())
        agentCfg.decider = args.options["decider"]

        cfg.mode = args.mode()
        cfg.driveConsent = args.flags.contains("drive-consent")
        if cfg.mode == .drive && !cfg.driveConsent { fail("drive mode needs --drive-consent (it moves your real pointer)") }
        cfg.targetApp = args.app
        cfg.capture.maxFPS = Double(args.options["fps"] ?? "4") ?? 4
        cfg.capture.cropToTarget = !args.flags.contains("full-display")
        cfg.captureEnabled = !args.flags.contains("no-capture")
        cfg.demoFrame = args.flags.contains("demo-frame") || (Policy.isScripted(provider) && cfg.mode == .dryRun)
        if let c = args.options["confirm"] { cfg.autoConfirm = (c == "yes") }
        cfg.flyBeforeActing = args.flags.contains("overlay")
        if let i = args.options["interrupt-on-input"] { cfg.interruptOnUserInput = (i == "yes") }
        cfg.speakLive = args.flags.contains("speak")
        if args.flags.contains("overlay") {
            let o = OverlayController()
            o.show()
            overlay = o
        }
        let s = ClientSession(config: cfg, agentSettings: agentCfg, overlay: overlay)
        let t0 = Date()
        func log(_ m: String) { print(String(format: "[%6.2f] ", Date().timeIntervalSince(t0)) + m); fflush(stdout) }
        var frames = 0
        let exitOnTaskDone = args.options["text"] != nil && args.options["once"] == nil
        s.events.log = log
        s.events.connected = { c in
            log("session ready \(c.sessionID) provider=\(c.provider)")
            if let text = args.options["text"] {
                let delay = cfg.demoFrame ? 0.1 : 1.5
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    log("task \"\(text)\"")
                    s.sendText(text)
                }
            }
            if args.flags.contains("live") || args.options["live-provider"] != nil {
                log("live.start \(args.options["live-provider"] ?? LiveProviders.appDefault)")
                s.startLive(provider: args.options["live-provider"])
            }
        }
        s.events.liveState = { l in log("live \(l.on ? "on" : "off") \(l.provider ?? "")\(l.fps.map { " fps=\($0)" } ?? "")\(l.error.map { " error=\($0)" } ?? "")") }
        s.events.liveTranscript = { t in if t.final { log("\(t.role): \"\(t.text)\"") } }
        s.events.axQuery = { n, ms in log(String(format: "ax.query -> %d elements in %.0f ms", n, ms)) }
        s.events.disconnected = { why in log("disconnected: \(why)"); exit(3) }
        s.events.label = { l in log("label \(l.label)\(l.detail.map { " (\($0))" } ?? "")") }
        s.events.say = { log("say \"\($0)\"") }
        s.events.task = { t in
            log("task \(t.taskID) \(t.state) \"\(t.title)\"\(t.notes.last.map { " — \($0)" } ?? "")")
            if exitOnTaskDone && (t.state == "done" || t.state == "stopped") {
                s.close()
                exit(t.state == "done" ? 0 : 1)
            }
        }
        s.events.error = { e in log("error \(e.code): \(e.message)") }
        s.events.clock = { c in
            log("clock \(c.cmdID) obs=\(fmt(c.obs)) net=\(fmt(c.net)) inf=\(fmt(c.inf)) disp=\(fmt(c.disp)) app=\(fmt(c.app)) fb=\(fmt(c.fb))")
        }
        s.events.safety = { e, done in if done { log("safety \(e.cmdID) \(e.outcome ?? "?")\(e.reason.map { ": \($0)" } ?? "")") } }
        s.events.frame = { f in
            frames += 1
            if frames == 1 || frames % 20 == 0 { log("frame seq=\(f.seq) \(f.width)x\(f.height) \(f.jpeg.count / 1024) KB") }
        }
        s.events.commandDone = { c, out in
            let obs = out.observed.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
            log("cmd \(c.id) \(out.ok ? "ok" : "FAIL") \(c.line)  via=\(out.via)\(out.error.map { " error=\($0)" } ?? "") \(obs)")
        }
        session = s
        s.start()
        if let once = args.options["once"].flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + once) {
                log("done after \(once) s; frames captured \(s.framesSent)")
                s.close()
                exit(0)
            }
        }
        app.run()
    }

    static func fmt(_ v: Double?) -> String { v.map { String(format: "%.0f", $0) } ?? "-" }
}

/// `skykite-client doctor`: permissions, displays, keyboard layout. Prompts for nothing.
enum Doctor {
    static func run() {
        func line(_ k: String, _ ok: Bool, _ note: String = "") { print("\(ok ? "ok  " : "MISS") \(k)\(note.isEmpty ? "" : "  (\(note))")") }
        line("Screen Recording", CGPreflightScreenCaptureAccess())
        line("Accessibility", AXPermission.trusted, "controls apps and detects mouse/keyboard takeover")
        line("Post events", CGPreflightPostEventAccess())
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        line("Microphone", mic == .authorized, mic == .notDetermined ? "not asked yet" : "")
        for d in Displays.all() {
            let m = Displays.mapping(for: d)
            print("     display \(d.id): \(Int(d.widthPt))x\(Int(d.heightPt)) pt @\(d.scale)x origin \(Int(d.x)),\(Int(d.y)) -> frames \(m.shotW)x\(m.shotH)")
        }
        print("     keyboard layout: \(KeyboardLayout.shared.currentLayoutID)  'a' -> key \(KeyboardLayout.shared.keyCode(for: "a").map(String.init) ?? "?")")
    }
}
