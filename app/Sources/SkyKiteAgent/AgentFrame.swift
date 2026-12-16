import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One captured screen frame held in memory by the in-process agent.
public struct AgentFrame: Sendable {
    public var jpeg: Data
    public var width: Int
    public var height: Int
    public var seq: UInt32
    public var ts: Double
    public var displayID: UInt32
    public var widthPt: Double
    public var heightPt: Double
    public var changed: Bool
    public var changedRect: [Int]?
    public var windows: Int?

    public init(
        jpeg: Data,
        width: Int,
        height: Int,
        seq: UInt32,
        ts: Double,
        displayID: UInt32 = 0,
        widthPt: Double = 0,
        heightPt: Double = 0,
        changed: Bool = true,
        changedRect: [Int]? = nil,
        windows: Int? = nil
    ) {
        self.jpeg = jpeg
        self.width = width
        self.height = height
        self.seq = seq
        self.ts = ts
        self.displayID = displayID
        self.widthPt = widthPt
        self.heightPt = heightPt
        self.changed = changed
        self.changedRect = changedRect
        self.windows = windows
    }
}

/// Thread-safe bounded ring of recent screen frames with zero-polling async waiters.
public actor FrameStore {
    private let capacity: Int
    private var frames: [AgentFrame] = []
    private var waiters: [UUID: (predicate: @Sendable (AgentFrame) -> Bool, continuation: CheckedContinuation<AgentFrame?, Never>)] = [:]

    public init(capacity: Int = 16) {
        self.capacity = max(1, capacity)
    }

    public func push(_ frame: AgentFrame) {
        var f = frame
        if let prev = frames.last {
            if f.changedRect == [] {
                f.changed = false
            } else {
                f.changed = f.changed || (prev.jpeg != f.jpeg)
            }
        }
        frames.append(f)
        if frames.count > capacity {
            frames.removeFirst(frames.count - capacity)
        }
        var matched: [UUID] = []
        for (id, entry) in waiters where entry.predicate(f) {
            matched.append(id)
        }
        for id in matched {
            if let entry = waiters.removeValue(forKey: id) {
                entry.continuation.resume(returning: f)
            }
        }
    }

    public func newest() -> AgentFrame? {
        frames.last
    }

    public func latest(_ count: Int = 1) -> [AgentFrame] {
        Array(frames.suffix(max(1, count)))
    }

    public func clear() {
        frames.removeAll()
        let active = waiters
        waiters.removeAll()
        for (_, entry) in active {
            entry.continuation.resume(returning: nil)
        }
    }

    public func waitForFirst(timeout: Double = 5.0) async -> AgentFrame? {
        if let last = frames.last { return last }
        return await wait(timeout: timeout) { _ in true }
    }

    public func waitForFrame(after ts: Double, timeout: Double = 5.0) async -> AgentFrame? {
        if let hit = frames.last(where: { $0.ts > ts }) { return hit }
        return await wait(timeout: timeout) { $0.ts > ts }
    }

    public func waitForChange(after ts: Double, timeout: Double = 1.5) async -> AgentFrame? {
        if let hit = frames.last(where: { $0.ts > ts && $0.changed }) { return hit }
        return await wait(timeout: timeout) { $0.ts > ts && $0.changed }
    }

    public func waitForSeq(greaterThan seq: UInt32, timeout: Double = 5.0) async -> AgentFrame? {
        if let hit = frames.last, hit.seq > seq { return hit }
        return await wait(timeout: timeout) { $0.seq > seq }
    }

    private func wait(timeout: Double, predicate: @escaping @Sendable (AgentFrame) -> Bool) async -> AgentFrame? {
        let id = UUID()
        let timeoutNs = UInt64(max(0.01, timeout) * 1_000_000_000)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                waiters[id] = (predicate, cont)
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: timeoutNs)
                    await self?.cancelWaiter(id)
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func cancelWaiter(_ id: UUID) {
        if let entry = waiters.removeValue(forKey: id) {
            entry.continuation.resume(returning: nil)
        }
    }
}

/// Native ImageIO utilities for cropping `inspect` regions (zero Python/Pillow dependency).
public enum FrameImaging {
    public static func cropInspect(jpeg: Data, x: Int, y: Int, w: Int, h: Int, quality: Double = 0.8) -> Data? {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let iw = image.width, ih = image.height
        let x0 = max(0, min(iw - 1, x))
        let y0 = max(0, min(ih - 1, y))
        let cw = max(1, min(iw - x0, w))
        let ch = max(1, min(ih - y0, h))
        guard let cropped = image.cropping(to: CGRect(x: x0, y: y0, width: cw, height: ch)) else { return nil }

        let scale = min(4.0, 640.0 / Double(max(cw, ch, 1)))
        let finalImage: CGImage
        if scale > 1.05 {
            let tw = max(1, Int(Double(cw) * scale))
            let th = max(1, Int(Double(ch) * scale))
            let cs = CGColorSpaceCreateDeviceRGB()
            if let ctx = CGContext(
                data: nil, width: tw, height: th, bitsPerComponent: 8, bytesPerRow: 0,
                space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) {
                ctx.interpolationQuality = .high
                ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: tw, height: th))
                finalImage = ctx.makeImage() ?? cropped
            } else {
                finalImage = cropped
            }
        } else {
            finalImage = cropped
        }

        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, finalImage, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }
}
