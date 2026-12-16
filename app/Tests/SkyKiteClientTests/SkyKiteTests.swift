import AppKit
import Testing
@testable import SkyKiteClient
import SkyKiteCore

@Suite struct SkyKiteTests {
    @Test func backgroundRequiresRunningInstance() {
        #expect(SessionScope(mode: .background, pid: nil) == .needsTarget)
        #expect(SessionScope(mode: .background, pid: 0) == .needsTarget)
        #expect(SessionScope(mode: .background, pid: 101) == .process(101))
        #expect(SessionScope(mode: .dryRun, pid: 101) == .display)
        #expect(SessionScope(mode: .drive, pid: 101) == .display)
        if let app = NSWorkspace.shared.runningApplications.first(where: { $0.activationPolicy == .regular }) {
            #expect(Apps.find(String(app.processIdentifier)) == app)
        }
        #expect(Apps.find("-1") == nil)
    }

    @Test func selectionUsesUTF16WithoutSplittingEmoji() {
        let input = "天🌤空"
        #expect(TextInsertion.replacing(input, range: NSRange(location: 1, length: 2), with: "蓝") == "天蓝空")
        #expect(TextInsertion.replacing(input, range: NSRange(location: 2, length: 0), with: "X") == nil)
        #expect(TextInsertion.replacing(input, range: NSRange(location: NSNotFound, length: 0), with: "X") == nil)
    }

    @Test func uncertainWritesAreNeverRepeated() {
        for readback in [nil, "old", "more than expected", "expected"] {
            var attempts = 0
            let ok = TextInsertion.verify(expected: "expected", write: { attempts += 1; return true }, read: { readback })
            #expect(ok == (readback == "expected"))
            #expect(attempts == 1)
        }
    }
}
