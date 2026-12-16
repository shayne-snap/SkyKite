import Foundation

public struct DisplayInfo: Codable, Equatable, Sendable {
    public var id: UInt32
    public var widthPt: Double
    public var heightPt: Double
    public var scale: Double
    public var originX: Double
    public var originY: Double

    public init(id: UInt32, widthPt: Double, heightPt: Double, scale: Double, originX: Double, originY: Double) {
        self.id = id
        self.widthPt = widthPt
        self.heightPt = heightPt
        self.scale = scale
        self.originX = originX
        self.originY = originY
    }
}

public enum InputMode: String, Codable, CaseIterable, Sendable {
    case dryRun = "dry-run"
    case background
    case drive
}

public enum AgentLabel: String, Codable, CaseIterable, Sendable {
    case listening = "Listening"
    case thinking = "Thinking"
    case working = "Working"
    case paused = "Paused"
    case waiting = "Waiting for you"
    case idle = "Idle"
}

public struct LabelUpdated: Equatable, Sendable {
    public var label: String
    public var detail: String?

    public init(label: String, detail: String? = nil) {
        self.label = label
        self.detail = detail
    }

    public init(_ known: AgentLabel, detail: String? = nil) {
        self.label = known.rawValue
        self.detail = detail
    }

    public var known: AgentLabel { AgentLabel(rawValue: label) ?? .working }
}

public struct AgentCommand: Equatable, Sendable {
    public var id: String
    public var line: String
    public var frameSeq: UInt32?
    public var mode: InputMode

    public init(id: String, line: String, frameSeq: UInt32? = nil, mode: InputMode) {
        self.id = id
        self.line = line
        self.frameSeq = frameSeq
        self.mode = mode
    }
}

public struct CommandResult: Equatable, Sendable {
    public var cmdID: String
    public var ok: Bool
    public var at: Double
    public var error: String?
    public var observed: [String: String]

    public init(cmdID: String, ok: Bool, at: Double, error: String? = nil, observed: [String: String] = [:]) {
        self.cmdID = cmdID
        self.ok = ok
        self.at = at
        self.error = error
        self.observed = observed
    }
}

public enum NackScope: String, Codable, Sendable {
    case userInput = "user-input"
    case escape
    case permission
}

public struct SafetyEvent: Equatable, Sendable {
    public var cmdID: String
    public var risk: Double?
    public var outcome: String?
    public var reason: String?

    public init(cmdID: String, risk: Double? = nil, outcome: String? = nil, reason: String? = nil) {
        self.cmdID = cmdID
        self.risk = risk
        self.outcome = outcome
        self.reason = reason
    }
}

public struct ConfirmRequest: Equatable, Sendable {
    public var confirmID: String
    public var cmdID: String?
    public var summary: String
    public var countdown: Double

    public init(confirmID: String, cmdID: String?, summary: String, countdown: Double) {
        self.confirmID = confirmID
        self.cmdID = cmdID
        self.summary = summary
        self.countdown = countdown
    }
}

public struct InkDraw: Equatable, Sendable {
    public var shape: String  // circle | rect | arrow | line | text | clear
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double
    public var text: String?
    public var ttlMs: Int

    public init(shape: String, x: Double = 0, y: Double = 0, w: Double = 40, h: Double = 40, text: String? = nil, ttlMs: Int = 1200) {
        self.shape = shape
        self.x = x
        self.y = y
        self.w = w
        self.h = h
        self.text = text
        self.ttlMs = ttlMs
    }
}

public struct TaskUpdated: Equatable, Sendable {
    public var taskID: String
    public var state: String  // active | queued | done | stopped
    public var title: String
    public var notes: [String]

    public init(taskID: String, state: String, title: String, notes: [String] = []) {
        self.taskID = taskID
        self.state = state
        self.title = title
        self.notes = notes
    }
}

public struct ClockReport: Equatable, Sendable {
    public var cmdID: String
    public var obs: Double?
    public var net: Double?
    public var inf: Double?
    public var line: Double?
    public var disp: Double?
    public var app: Double?
    public var fb: Double?

    public init(cmdID: String, obs: Double? = nil, net: Double? = nil, inf: Double? = nil,
                line: Double? = nil, disp: Double? = nil, app: Double? = nil, fb: Double? = nil) {
        self.cmdID = cmdID
        self.obs = obs
        self.net = net
        self.inf = inf
        self.line = line
        self.disp = disp
        self.app = app
        self.fb = fb
    }
}

public struct ErrorEvent: Equatable, Sendable {
    public var code: String
    public var message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

public struct LiveState: Equatable, Sendable {
    public var on: Bool
    public var provider: String?
    public var fps: Double?
    public var error: String?

    public init(on: Bool, provider: String? = nil, fps: Double? = nil, error: String? = nil) {
        self.on = on
        self.provider = provider
        self.fps = fps
        self.error = error
    }
}

public struct LiveTranscript: Equatable, Sendable {
    public var role: String  // user | agent
    public var text: String
    public var final: Bool

    public init(role: String, text: String, final: Bool = false) {
        self.role = role
        self.text = text
        self.final = final
    }
}

public struct LiveActivity: Equatable, Sendable {
    public var who: String  // user | agent
    public var active: Bool
    public var interrupted: Bool

    public init(who: String, active: Bool, interrupted: Bool = false) {
        self.who = who
        self.active = active
        self.interrupted = interrupted
    }
}

/// One actionable AX element, frame in screenshot pixels of the latest frame.
public struct AXElementInfo: Equatable, Sendable {
    public var role: String
    public var title: String?
    public var label: String?
    public var placeholder: String?
    public var id: String?
    public var value: String?
    public var x: Int
    public var y: Int
    public var w: Int
    public var h: Int

    public init(role: String, title: String? = nil, label: String? = nil, placeholder: String? = nil,
                id: String? = nil, value: String? = nil, x: Int, y: Int, w: Int, h: Int) {
        self.role = role
        self.title = title
        self.label = label
        self.placeholder = placeholder
        self.id = id
        self.value = value
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }
}

public struct SessionReady: Equatable, Sendable {
    public var sessionID: String
    public var provider: String

    public init(sessionID: String, provider: String) {
        self.sessionID = sessionID
        self.provider = provider
    }
}

public enum SkyKite {
    public static let version = "0.1.0"
    public static let clientName = "SkyKite.app/0.3"
    /// Value put in kCGEventSourceUserData on every event SkyKite posts, so the
    /// listen-only tap can tell agent input from user input.
    public static let eventTag: Int64 = 0x05C7_D1FE
}
