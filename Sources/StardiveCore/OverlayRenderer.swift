import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Draws annotations into a y-down context whose (0, 0) is the global screen point `origin`.
public enum OverlayRenderer {
    public static func draw(_ drawings: [Drawing], in ctx: CGContext, origin: CGPoint) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.translateBy(x: -origin.x, y: -origin.y)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        for d in drawings {
            ctx.setStrokeColor(d.color.cgColor)
            ctx.setLineWidth(d.lineWidth)
            switch d.shape {
            case .rect(let r):
                fillThenStroke(CGPath(rect: r, transform: nil), d, ctx)
            case .ellipse(let r):
                fillThenStroke(CGPath(ellipseIn: r, transform: nil), d, ctx)
            case .line(let a, let b):
                ctx.strokeLineSegments(between: [a, b])
            case .arrow(let a, let b):
                arrow(from: a, to: b, d, ctx)
            case .text(let text, let at, let size, let background, let tail):
                let box = CGRect(origin: at, size: measure(text, size: size, maxWidth: .greatestFiniteMagnitude))
                label(text, in: box, tail: tail, size: size, color: d.color, background: background, ctx)
            }
        }
    }

    /// The overlay for `display` alone, as an image `scale` pixels per point.
    public static func image(_ drawings: [Drawing], display: CGRect, scale: Double = 1) throws -> CGImage {
        let (w, h) = (Int(display.width * scale), Int(display.height * scale))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw DesktopError("cannot allocate image") }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: scale, y: -scale)
        draw(drawings, in: ctx, origin: display.origin)
        guard let image = ctx.makeImage() else { throw DesktopError("cannot render overlay") }
        return image
    }

    public static func png(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw DesktopError("cannot encode png")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw DesktopError("cannot encode png") }
        return data as Data
    }

    private static func fillThenStroke(_ path: CGPath, _ d: Drawing, _ ctx: CGContext) {
        if let fill = d.fill {
            ctx.setFillColor(fill.cgColor)
            ctx.addPath(path)
            ctx.fillPath()
        }
        ctx.addPath(path)
        ctx.strokePath()
    }

    private static func arrow(from a: CGPoint, to b: CGPoint, _ d: Drawing, _ ctx: CGContext) {
        let (dx, dy) = (b.x - a.x, b.y - a.y)
        let length = max(hypot(dx, dy), 0.001)
        let (ux, uy) = (dx / length, dy / length)
        let head = min(max(14, d.lineWidth * 4), length)
        let base = CGPoint(x: b.x - ux * head, y: b.y - uy * head)
        ctx.strokeLineSegments(between: [a, base])
        let half = head * 0.55
        ctx.setFillColor(d.color.cgColor)
        ctx.move(to: b)
        ctx.addLine(to: CGPoint(x: base.x - uy * half, y: base.y + ux * half))
        ctx.addLine(to: CGPoint(x: base.x + uy * half, y: base.y - ux * half))
        ctx.closePath()
        ctx.fillPath()
    }

    /// Where a reply goes on screen, and the area it paints including its tail.
    public static func layout(_ bubble: Bubble, pointer: CGPoint, screens: [CGRect]) -> (box: CGRect, bounds: CGRect) {
        let style = bubble.style
        let size = measure(bubble.text, size: style.size, maxWidth: style.size * 20)
        let box = BubbleLayout.frame(size, placement: bubble.placement, pointer: pointer, screens: screens)
        let tip = bubble.tail.map { CGRect(origin: $0, size: .zero) } ?? box
        return (box, box.union(tip).insetBy(dx: -4, dy: -4))
    }

    public static func draw(_ bubble: Bubble, box: CGRect, in ctx: CGContext, origin: CGPoint) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.translateBy(x: -origin.x, y: -origin.y)
        let style = bubble.style
        label(bubble.text, in: box, tail: bubble.tail, size: style.size, color: style.color, background: style.background, border: style.border, ctx)
    }

    /// The padded box `text` needs, wrapped at `maxWidth` points of text.
    public static func measure(_ text: String, size: Double, maxWidth: CGFloat) -> CGSize {
        let fit = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter(text, size: size, color: .white), CFRange(), nil,
            CGSize(width: maxWidth, height: .greatestFiniteMagnitude), nil)
        let pad = padding(size)
        return CGSize(width: ceil(fit.width) + 2 * pad.width, height: ceil(fit.height) + 2 * pad.height)
    }

    private static func padding(_ size: Double) -> CGSize { CGSize(width: size * 0.55, height: size * 0.38) }

    private static func framesetter(_ text: String, size: Double, color: RGBA) -> CTFramesetter {
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil)
            ?? CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.cgColor,
        ]
        return CTFramesetterCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    }

    private static func label(_ text: String, in box: CGRect, tail: CGPoint?, size: Double, color: RGBA, background: RGBA?,
                              border: RGBA? = nil, _ ctx: CGContext) {
        let radius = size * 0.45
        var shape = CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil)
        if let tail, !box.contains(tail) {
            shape = shape.union(wedge(from: box, inset: radius, to: tail, width: max(size * 0.8, 8)))
        }
        if let background {
            ctx.setFillColor(background.cgColor)
            ctx.addPath(shape)
            ctx.fillPath()
            ctx.setStrokeColor((border ?? (background.isDark ? RGBA(1, 1, 1, 0.35) : RGBA(0, 0, 0, 0.25))).cgColor)
            ctx.setLineWidth(border == nil ? 1 : 1.5)
            ctx.addPath(shape)
            ctx.strokePath()
        } else if let tail, !box.contains(tail) {
            ctx.setFillColor(color.cgColor)
            ctx.addPath(wedge(from: box, inset: radius, to: tail, width: max(size * 0.3, 3)))
            ctx.fillPath()
        }

        ctx.saveGState()
        if background == nil {
            ctx.setShadow(offset: .zero, blur: max(size * 0.2, 3), color: (color.isDark ? RGBA(1, 1, 1, 0.9) : RGBA(0, 0, 0, 0.9)).cgColor)
        }
        let pad = padding(size)
        let textRect = box.insetBy(dx: pad.width, dy: pad.height)
        ctx.textMatrix = .identity
        ctx.translateBy(x: textRect.minX, y: textRect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        let path = CGPath(rect: CGRect(x: 0, y: 0, width: textRect.width + 1, height: textRect.height + 1), transform: nil)
        CTFrameDraw(CTFramesetterCreateFrame(framesetter(text, size: size, color: color), CFRange(), path, nil), ctx)
        ctx.restoreGState()
    }

    /// A wedge from inside `box`, clear of its rounded corners, out to `tip`.
    private static func wedge(from box: CGRect, inset: CGFloat, to tip: CGPoint, width: CGFloat) -> CGPath {
        let core = box.insetBy(dx: inset, dy: inset)
        let inner = core.isNull ? CGRect(x: box.midX, y: box.midY, width: 0, height: 0) : core
        let base = CGPoint(x: min(max(tip.x, inner.minX), inner.maxX), y: min(max(tip.y, inner.minY), inner.maxY))
        let length = max(hypot(tip.x - base.x, tip.y - base.y), 0.001)
        let (nx, ny) = (-(tip.y - base.y) / length * width / 2, (tip.x - base.x) / length * width / 2)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: base.x + nx, y: base.y + ny))
        path.addLine(to: tip)
        path.addLine(to: CGPoint(x: base.x - nx, y: base.y - ny))
        path.closeSubpath()
        return path
    }
}
