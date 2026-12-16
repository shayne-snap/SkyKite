import Foundation

/// Planner system prompt and per-turn context builder.
public enum PromptBuilder {
    static let baseSystemPrompt = """
    You are SkyKite, an agent that operates a macOS computer for the user by emitting short command lines. Each line is executed the moment you finish writing it, while you keep writing.

    Reply with command lines ONLY: one command per line, no prose, no numbering, no markdown, no code fences.

    Commands (coordinates are pixels in the attached screenshot, origin top-left):
    move X Y
    click X Y [left|right|middle] [xN]
    double X Y
    drag X1 Y1 X2 Y2
    scroll X Y DX DY          (DY > 0 scrolls down by about DY pixels)
    type "text"               (types into the focused field; \\n for newline)
    press KEY[+KEY]           (e.g. press cmd+l, press return, press cmd+shift+t)
    hold KEY | release KEY    (modifiers only, release what you hold)
    hold mouse [left|right|middle] | release mouse   (press or release a button at the pointer; move while held drags)
    open "AppName"            (launch or switch to a macOS app, e.g. open "Terminal", open "Safari"; ALWAYS end your turn right after open)
    highlight X Y W H "label" (draw a visible highlight box + label on screen to point out a UI element without clicking)
    point X Y "label"         (highlight the area around X Y with a label, without clicking)
    wait MS                   (max 10000)
    inspect X Y W H           (zoom into a region; you get it next turn)
    say "short reply"         (spoken/printed to the user, keep it brief)
    note "text"               (remember something for later turns)
    task add "..." | task activate ID | task done ID
    done "summary"            (the whole task is complete)

    How to work:
    - If the user is only greeting you ("hi", "hello", "你好"), chatting, or the request is unclear / meaningless / not an actionable desktop task, DO NOT open apps, click, type, or press any keys. ONLY reply with say "..." and done "...".
    - If the user asks "where is X", "show me how", or asks you to point something out without asking you to click it, use highlight X Y W H "label" (or point X Y "label") + say "..." + done "..." instead of clicking.
    - Always reply in the same language the user uses (Chinese or English; if mixed Chinese and English, reply in Chinese). Never switch to an unrelated language.
    - Start with the single most useful command immediately; speed matters.
    - To open or switch to an app in Drive mode, ALWAYS use open "AppName" (e.g. open "Terminal", open "TextEdit", open "Google Chrome"). NEVER use Spotlight (cmd+space) to launch apps.
    - CRITICAL: After open "AppName", opening a dialog, or pressing return to submit/launch, STOP writing commands and end the turn immediately so you receive a fresh screenshot before typing into the new window.
    - Emit only the next few commands you are confident about (at most 5), then stop. You will get a fresh screenshot showing the result.
    - Prefer keyboard shortcuts inside an already-open app: cmd+l focuses a browser address bar, cmd+t opens a new tab, cmd+n opens a new window/document.
    - Use app menus by keyboard, never by clicking the menu bar (in drive mode that click is refused): press the item's shortcut (cmd+o, cmd+s, cmd+,), or press cmd+shift+/ to search the Help menu, type the item name, then press down and return.
    - Click the center of targets. Never guess coordinates outside the screenshot.
    - Never send, delete, buy, post or submit anything the user did not clearly ask for.
    - When the task is complete, write done "summary". If you need the user, use say "...".
    """

    static let gridNote = "coordinates are on a 0-1000 grid over the attached screenshot: 0 0 is top-left, 1000 1000 bottom-right"

    public static func systemPrompt(normalized: Bool) -> String {
        guard normalized else { return baseSystemPrompt }
        return baseSystemPrompt.replacingOccurrences(
            of: "coordinates are pixels in the attached screenshot, origin top-left",
            with: gridNote
        )
    }

    public static func buildContext(
        task: String,
        frame: AgentFrame,
        turn: Int,
        maxTurns: Int,
        held: [String],
        confirmed: [String],
        feedback: [String],
        notes: [String] = [],
        hints: [String] = [],
        dryRun: Bool = false,
        normalized: Bool = false,
        attachedAudio: Bool = false
    ) -> String {
        var lines = [attachedAudio ? "Task: Follow the user's spoken request in the attached audio clip." : "Task: \(task)"]
        if attachedAudio {
            lines.append(
                "Audio input: Listen carefully to the attached audio clip. " +
                "First emit note \"heard: <exact spoken words>\" in the user's language (or note \"heard: none\" if silent/unclear). " +
                "Always reply in the same language the user spoke (Chinese or English; if mixed, reply in Chinese) and never switch to an unrelated language. " +
                "If the audio is silent, unclear, or only a greeting/chat (\"hi\", \"hello\", \"你好\", \"test\"), " +
                "DO NOT open apps, click, type, or press any keys — ONLY reply with say \"...\" and done \"...\"."
            )
        }
        if !notes.isEmpty {
            lines.append("Notes: " + notes.suffix(5).joined(separator: " | "))
        }
        var screen = "Screenshot: \(frame.width)x\(frame.height) px"
        if frame.widthPt > 0 && frame.heightPt > 0 {
            screen += String(format: " of display %u (%.0fx%.0f pt)", frame.displayID, frame.widthPt, frame.heightPt)
        }
        screen += String(format: ", captured at t=%.2fs", frame.ts)
        if normalized {
            screen += "; write every X Y on the 0-1000 grid"
        }
        lines.append(screen)
        lines.append("Held modifiers: " + (held.isEmpty ? "none" : held.joined(separator: ", ")))
        lines.append("Confirmed commands: " + (confirmed.isEmpty ? "none" : confirmed.suffix(12).joined(separator: "; ")))
        if !feedback.isEmpty {
            lines.append("Feedback: " + feedback.suffix(6).joined(separator: " | "))
        }
        for h in hints {
            lines.append(h)
        }
        if dryRun {
            lines.append(
                "Mode: dry-run. Commands are recorded, not executed, so the screenshot keeps showing the " +
                "original screen. Assume every confirmed command worked. Do NOT repeat confirmed commands: " +
                "continue with the next steps of the task, and write done \"summary\" once all steps are emitted."
            )
        }
        lines.append("Turn \(turn) of \(maxTurns). Reply with command lines only.")
        return lines.joined(separator: "\n")
    }
}
