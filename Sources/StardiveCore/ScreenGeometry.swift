import CoreGraphics

/// Maps between screenshot pixels (what the model sees) and global screen points (what CGEvent takes).
public struct ScreenGeometry: Sendable, Equatable {
    public let display: CGRect
    public let imageWidth: Int
    public let imageHeight: Int

    public init(display: CGRect, maxImageWidth: Int = 1280) {
        self.display = display
        let width = min(Int(display.width.rounded()), maxImageWidth)
        imageWidth = max(width, 1)
        imageHeight = max(Int((display.height * CGFloat(imageWidth) / display.width).rounded()), 1)
    }

    /// Screenshot pixels per screen point.
    public var scale: Double { Double(imageWidth) / Double(display.width) }

    public func screenPoint(x: Double, y: Double) -> CGPoint {
        let px = min(max(x, 0), Double(imageWidth - 1))
        let py = min(max(y, 0), Double(imageHeight - 1))
        return CGPoint(
            x: min(display.minX + px / scale, display.maxX - 1),
            y: min(display.minY + py / scale, display.maxY - 1)
        )
    }

    /// Unclamped mapping for drawings; nil outside the image, whose far edges count as inside.
    public func drawingPoint(x: Double, y: Double) -> CGPoint? {
        guard x >= 0, y >= 0, x <= Double(imageWidth), y <= Double(imageHeight) else { return nil }
        return CGPoint(x: display.minX + x / scale, y: display.minY + y / scale)
    }

    public func contains(x: Double, y: Double) -> Bool {
        x >= 0 && y >= 0 && x < Double(imageWidth) && y < Double(imageHeight)
    }
}
