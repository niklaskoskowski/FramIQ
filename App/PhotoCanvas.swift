import CoreImage
import Engine
import MetalKit
import SwiftUI

/// What part of the photo is visible. Shared by all photos in a comparison.
struct Viewport: Equatable {
    enum Scale: Equatable { case fit, actualPixels, times(Double) }
    var scale = Scale.fit
    /// Center in 0…1 image coordinates, origin top left.
    var center = CGPoint(x: 0.5, y: 0.5)
    var isZoomed: Bool { scale != .fit }
}

/// Draws a photo with Metal, so full resolution edits stay fluid.
struct PhotoCanvas: NSViewRepresentable {
    let image: CIImage?
    /// Width of the original, so 100 % is right even while a smaller preview is shown.
    let pixelWidth: Double
    @Binding var viewport: Viewport
    /// Covered spots, drawn as circles.
    var spots: [RetouchSpot] = []
    /// Clicks report the place in 0…1 image coordinates instead of zooming.
    var onPick: ((CGPoint) -> Void)?
    /// Size of the brush relative to the long edge. Dragging paints instead of moving the photo.
    var brush: Double?
    var onPaint: ((CGPoint, _ phase: CanvasView.PaintPhase) -> Void)?

    func makeNSView(context: Context) -> CanvasView { CanvasView() }
    func updateNSView(_ view: CanvasView, context: Context) {
        view.image = image
        view.pixelWidth = pixelWidth
        view.viewport = viewport
        view.onChange = { viewport = $0 }
        view.spots = spots
        if (view.onPick == nil) != (onPick == nil) { view.window?.invalidateCursorRects(for: view) }
        view.onPick = onPick
        view.brush = brush
        view.onPaint = onPaint
        view.needsDisplay = true
    }
}

final class CanvasView: MTKView, MTKViewDelegate {
    var image: CIImage?
    var pixelWidth = 0.0
    var viewport = Viewport()
    var onChange: (Viewport) -> Void = { _ in }
    var spots: [RetouchSpot] = []
    var onPick: ((CGPoint) -> Void)?
    enum PaintPhase { case began, moved, ended }
    var brush: Double? { didSet { if (brush == nil) != (oldValue == nil) { updateTrackingAreas() }; drawBrush() } }
    var onPaint: ((CGPoint, PaintPhase) -> Void)?
    private var mouse: CGPoint?
    private let brushOutline = CAShapeLayer()
    private var hasDragged = false
    private var start: CGPoint?
    private let circles = CAShapeLayer()
    private let queue: (any MTLCommandQueue)?

    init() {
        let device = MTLCreateSystemDefaultDevice()
        queue = device?.makeCommandQueue()
        super.init(frame: .zero, device: device)
        delegate = self
        framebufferOnly = false
        isPaused = true
        enableSetNeedsDisplay = true
        colorPixelFormat = .bgra8Unorm
        colorspace = CGColorSpace(name: CGColorSpace.displayP3)
        for outline in [circles, brushOutline] {
            outline.fillColor = nil
            outline.strokeColor = NSColor.white.cgColor
            outline.lineWidth = 1.5
            outline.shadowOpacity = 0.8
            outline.shadowRadius = 1
            outline.shadowOffset = .zero
            layer?.addSublayer(outline)
        }
    }
    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }

    private var fitScale: Double {
        guard let size = image?.extent.size, size.width > 0, size.height > 0 else { return 1 }
        return min(drawableSize.width / size.width, drawableSize.height / size.height)
    }
    /// Screen pixels per pixel of the image on hand.
    private var scale: Double {
        guard let width = image?.extent.width, width > 0 else { return 1 }
        return switch viewport.scale {
        case .fit: fitScale
        case .actualPixels: max(pixelWidth, width) / width
        case .times(let factor): fitScale * factor
        }
    }

    /// Where the image lies in the view, in screen pixels with the origin at the bottom left.
    private var frameOfImage: CGRect {
        guard let image else { return .zero }
        let scale = scale, size = CGSize(width: image.extent.width * scale, height: image.extent.height * scale)
        func offset(_ available: Double, _ length: Double, _ center: Double) -> Double {
            length <= available ? (available - length) / 2 : min(0, max(available - length, available / 2 - length * center))
        }
        return CGRect(x: offset(drawableSize.width, size.width, viewport.center.x).rounded(), y: offset(drawableSize.height, size.height, 1 - viewport.center.y).rounded(),
                      width: size.width, height: size.height)
    }

    private func drawCircles() {
        let frame = frameOfImage, backing = window?.backingScaleFactor ?? 2, path = CGMutablePath()
        for spot in spots {
            let radius = max(spot.radius * max(frame.width, frame.height) * 1.3 / backing, 5)
            path.addEllipse(in: CGRect(x: (frame.minX + spot.x * frame.width) / backing - radius, y: (frame.minY + (1 - spot.y) * frame.height) / backing - radius, width: radius * 2, height: radius * 2))
        }
        circles.path = path
    }

    private func drawBrush() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let brush, let mouse, image != nil {
            let radius = brush * max(frameOfImage.width, frameOfImage.height) / (window?.backingScaleFactor ?? 2)
            brushOutline.path = CGPath(ellipseIn: CGRect(x: mouse.x - radius, y: mouse.y - radius, width: radius * 2, height: radius * 2), transform: nil)
        } else { brushOutline.path = nil }
        CATransaction.commit()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        if brush != nil { addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)) }
    }
    override func mouseMoved(with event: NSEvent) { mouse = convert(event.locationInWindow, from: nil); drawBrush() }
    override func mouseExited(with event: NSEvent) { mouse = nil; drawBrush() }

    /// Place in 0…1 image coordinates. May lie outside, so strokes can run over the edge.
    private func place(of event: NSEvent) -> CGPoint {
        let frame = frameOfImage, point = convertToBacking(convert(event.locationInWindow, from: nil))
        return CGPoint(x: (point.x - frame.minX) / max(frame.width, 1), y: 1 - (point.y - frame.minY) / max(frame.height, 1))
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { needsDisplay = true }

    func draw(in view: MTKView) {
        guard let drawable = currentDrawable, let buffer = queue?.makeCommandBuffer() else { return }
        let bounds = CGRect(origin: .zero, size: drawableSize)
        let background = CIColor(color: NSColor.underPageBackgroundColor) ?? .gray
        var output = CIImage(color: background).cropped(to: bounds)
        if let image {
            let scale = scale, frame = frameOfImage
            let sampled = scale > 1.5 ? image.samplingNearest() : image.samplingLinear()
            output = sampled.transformed(by: CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: frame.minX, ty: frame.minY), highQualityDownsample: true)
                .composited(over: output).cropped(to: bounds)
        }
        drawCircles()
        let destination = CIRenderDestination(width: Int(bounds.width), height: Int(bounds.height), pixelFormat: colorPixelFormat,
                                              commandBuffer: buffer, mtlTextureProvider: { drawable.texture })
        destination.colorSpace = colorspace
        destination.isFlipped = true
        _ = try? Renderer.context.startTask(toRender: output, from: bounds, to: destination, at: .zero)
        buffer.present(drawable)
        buffer.commit()
    }

    // MARK: Input

    private func change(_ body: (inout Viewport) -> Void) {
        body(&viewport)
        viewport.center.x = min(max(viewport.center.x, 0), 1)
        viewport.center.y = min(max(viewport.center.y, 0), 1)
        needsDisplay = true
        drawBrush()
        onChange(viewport)
    }

    private func pan(_ dx: Double, _ dy: Double) {
        guard viewport.isZoomed, let size = image?.extent.size else { return }
        let backing = window?.backingScaleFactor ?? 2, factor = backing / scale
        change { $0.center.x -= dx * factor / size.width; $0.center.y -= dy * factor / size.height }
    }

    override func scrollWheel(with event: NSEvent) { pan(event.scrollingDeltaX, event.scrollingDeltaY) }
    override func mouseDragged(with event: NSEvent) {
        // A click is rarely perfectly still.
        if let start, hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 3 { hasDragged = true }
        if let onPaint { mouseMoved(with: event); onPaint(place(of: event), .moved) } else { pan(event.deltaX, event.deltaY) }
    }

    override func mouseUp(with event: NSEvent) {
        if let onPaint { onPaint(place(of: event), .ended); return }
        let place = place(of: event)
        if let onPick, !hasDragged, (0...1).contains(place.x), (0...1).contains(place.y) { onPick(place) }
    }

    override func resetCursorRects() { if onPick != nil { addCursorRect(bounds, cursor: .crosshair) } }

    override func magnify(with event: NSEvent) {
        let factor = scale / fitScale * (1 + event.magnification)
        change { $0.scale = factor <= 1.01 ? .fit : .times(min(factor, 16)) }
    }

    override func mouseDown(with event: NSEvent) {
        hasDragged = false
        start = event.locationInWindow
        if let onPaint { onPaint(place(of: event), .began); return }
        guard onPick == nil, event.clickCount == 2, let size = image?.extent.size else { return }
        if viewport.isZoomed { change { $0 = Viewport() }; return }
        let point = convertToBacking(convert(event.locationInWindow, from: nil)), scale = fitScale
        let x = (point.x - (drawableSize.width - size.width * scale) / 2) / (size.width * scale)
        let y = 1 - (point.y - (drawableSize.height - size.height * scale) / 2) / (size.height * scale)
        change { $0 = Viewport(scale: .actualPixels, center: CGPoint(x: x, y: y)) }
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}
