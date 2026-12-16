// Produce SkyKite.icns: warm porcelain squircle + folded coral-orange origami kite pointer.
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let n = size * scale
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        let ctx = NSGraphicsContext.current!.cgContext
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: CGFloat(n) / 1024, y: CGFloat(n) / 1024)

        // 1. Apple Sequoia-proportioned warm porcelain squircle tile
        let tileRect = NSRect(x: 91, y: 91, width: 842, height: 842)
        let tile = NSBezierPath(roundedRect: tileRect, xRadius: 192, yRadius: 192)

        // Outer soft frame depth
        let outerFrame = NSBezierPath(roundedRect: tileRect.insetBy(dx: -2, dy: -2), xRadius: 194, yRadius: 194)
        NSGradient(
            starting: NSColor(srgbRed: 0.87, green: 0.89, blue: 0.92, alpha: 1),
            ending: NSColor(srgbRed: 0.95, green: 0.96, blue: 0.98, alpha: 1)
        )!.draw(in: outerFrame, angle: 90)

        // Porcelain satin fill
        NSGradient(
            starting: NSColor(srgbRed: 0.925, green: 0.937, blue: 0.960, alpha: 1),
            ending: NSColor(srgbRed: 0.996, green: 0.996, blue: 1.000, alpha: 1)
        )!.draw(in: tile, angle: 90)

        // Crisp inner specular rim
        let innerTile = NSBezierPath(roundedRect: tileRect.insetBy(dx: 16, dy: 16), xRadius: 176, yRadius: 176)
        NSGradient(
            starting: NSColor(srgbRed: 0.95, green: 0.96, blue: 0.975, alpha: 1),
            ending: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1)
        )!.draw(in: innerTile, angle: 90)
        NSColor(srgbRed: 0.82, green: 0.84, blue: 0.88, alpha: 0.55).setStroke()
        tile.lineWidth = 4
        tile.stroke()

        // 2. Coral Origami Kite Pointer (symmetrical across top-left -> bottom-right diagonal)
        let tip = CGPoint(x: 234, y: 790)       // Top-left sharp tip
        let rightWing = CGPoint(x: 804, y: 578) // Upper-right wing
        let notch = CGPoint(x: 546, y: 478)     // Inner center fold
        let bottomWing = CGPoint(x: 446, y: 220)// Bottom-left wing

        let silhouette = NSBezierPath()
        silhouette.move(to: tip)
        silhouette.line(to: rightWing)
        silhouette.line(to: notch)
        silhouette.line(to: bottomWing)
        silhouette.close()
        silhouette.lineJoinStyle = .round

        // Realistic soft colored shadow under the origami kite
        ctx.saveGState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(srgbRed: 0.72, green: 0.16, blue: 0.22, alpha: 0.30)
        shadow.shadowOffset = NSSize(width: 10, height: -26)
        shadow.shadowBlurRadius = 46
        shadow.set()
        NSColor(srgbRed: 0.95, green: 0.33, blue: 0.28, alpha: 1).setFill()
        silhouette.fill()
        ctx.restoreGState()

        // Subtle dark underside paper fold peeking right at the notch
        let underFold = NSBezierPath()
        underFold.move(to: rightWing)
        underFold.line(to: CGPoint(x: notch.x + 14, y: notch.y - 16))
        underFold.line(to: bottomWing)
        underFold.line(to: notch)
        underFold.close()
        NSColor(srgbRed: 0.66, green: 0.11, blue: 0.22, alpha: 0.85).setFill()
        underFold.fill()

        // Upper-right lit facet (warm sunset peach-coral)
        let upperFacet = NSBezierPath()
        upperFacet.move(to: tip)
        upperFacet.line(to: rightWing)
        upperFacet.line(to: notch)
        upperFacet.close()
        upperFacet.lineJoinStyle = .round
        NSGradient(
            starting: NSColor(srgbRed: 1.00, green: 0.43, blue: 0.30, alpha: 1),
            ending: NSColor(srgbRed: 1.00, green: 0.67, blue: 0.48, alpha: 1)
        )!.draw(in: upperFacet, angle: -20)

        // Lower-left shaded facet (vibrant coral -> vermilion-rose)
        let lowerFacet = NSBezierPath()
        lowerFacet.move(to: tip)
        lowerFacet.line(to: notch)
        lowerFacet.line(to: bottomWing)
        lowerFacet.close()
        lowerFacet.lineJoinStyle = .round
        NSGradient(
            starting: NSColor(srgbRed: 0.91, green: 0.15, blue: 0.34, alpha: 1),
            ending: NSColor(srgbRed: 1.00, green: 0.36, blue: 0.27, alpha: 1)
        )!.draw(in: lowerFacet, angle: 78)

        // Crisp paper-fold center ridge highlight & subtle crease shadow
        let ridge = NSBezierPath()
        ridge.move(to: tip)
        ridge.line(to: notch)
        ridge.lineWidth = 6
        ridge.lineCapStyle = .round
        NSColor.white.withAlphaComponent(0.38).setStroke()
        ridge.stroke()

        let ridgeShadow = NSBezierPath()
        ridgeShadow.move(to: CGPoint(x: tip.x + 4, y: tip.y - 6))
        ridgeShadow.line(to: CGPoint(x: notch.x - 4, y: notch.y - 4))
        ridgeShadow.lineWidth = 4
        NSColor(srgbRed: 0.62, green: 0.08, blue: 0.18, alpha: 0.22).setStroke()
        ridgeShadow.stroke()

        // Delicate specular edge on the outer leading edges
        let leadingEdge = NSBezierPath()
        leadingEdge.move(to: rightWing)
        leadingEdge.line(to: tip)
        leadingEdge.line(to: bottomWing)
        leadingEdge.lineWidth = 5
        leadingEdge.lineJoinStyle = .round
        leadingEdge.lineCapStyle = .round
        NSColor.white.withAlphaComponent(0.28).setStroke()
        leadingEdge.stroke()

        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name))
    }
}
