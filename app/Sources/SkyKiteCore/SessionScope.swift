/// The GUI binds one running instance for the lifetime of a background session.
public enum SessionScope: Equatable {
    case needsTarget, display, process(Int32)

    public init(mode: InputMode, pid: Int32?) {
        if mode != .background { self = .display }
        else if let pid, pid > 0 { self = .process(pid) }
        else { self = .needsTarget }
    }
}
