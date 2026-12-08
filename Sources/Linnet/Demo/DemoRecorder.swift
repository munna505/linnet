import AppKit
import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import QuartzCore
import ScreenCaptureKit

/// Records Linnet's own windows (and nothing else: no desktop, other apps, or real cursor) with
/// ScreenCaptureKit, frames the window on a gradient with a soft shadow, draws the demo cursor,
/// click ripples and key labels on top, and writes a constant 60 fps H.264 MP4.
/// `still(_:)` also saves PNG screenshots (without cursor) next to the video.
final class DemoRecorder: NSObject, SCStreamOutput, SCStreamDelegate {
    private let output: URL
    private var stream: SCStream?
    private let captureQueue = DispatchQueue(label: "demo.capture", qos: .userInteractive)
    private let renderQueue = DispatchQueue(label: "demo.render", qos: .userInteractive)
    private let lock = NSLock()
    private var latest: CVPixelBuffer?
    private var timer: DispatchSourceTimer?

    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private let ci = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         .outputColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
    private let fps: Int32 = 60
    private var t0: CFTimeInterval = 0
    private var lastFrame: Int64 = -1
    private var stopping = false
    private var fadeOutStart: CFTimeInterval?
    private var pendingStills: [String] = []

    // Geometry (pixels).
    private var scale: CGFloat = 2          // capture px per window point
    private var capW = 0, capH = 0          // captured window size
    private var padX: CGFloat = 0, padTop: CGFloat = 0, padBottom: CGFloat = 0
    private var canvas = CGRect.zero        // full-res canvas
    private var outScale: CGFloat = 1
    private var outW = 0, outH = 0

    private var background: CIImage?
    private var shadow: CIImage?
    private var cursorImage: CIImage?
    private var cursorHotspot = CGPoint.zero
    private var ringImage: CIImage?
    private var keyImages: [String: CIImage] = [:]

    /// Close/minimize/zoom button frames in window points; drawn by the recorder (see DemoDirector).
    var trafficLights: [CGRect] = []
    private var lightsImage: CIImage?

    init(output: URL) { self.output = output }

    // MARK: start / stop

    @MainActor
    func start(window: NSWindow) async throws {
        // The preflight check can say "no" even when ScreenCaptureKit is allowed, so only use it to
        // trigger the system prompt; the real answer is whether SCShareableContent succeeds.
        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
        guard let screen = window.screen else { throw DemoError("window has no screen") }
        let content: SCShareableContent
        do {
            content = try await withThrowingTaskGroup(of: SCShareableContent.self) { group in
                group.addTask { try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) }
                group.addTask {
                    try await Task.sleep(nanoseconds: 15_000_000_000)
                    throw DemoError("timed out asking for screen content")
                }
                let first = try await group.next()!
                group.cancelAll()
                return first
            }
        } catch {
            throw DemoError("Screen capture unavailable (\(error.localizedDescription)). Allow \"Linnet Demo\" in System Settings › Privacy & Security › Screen & System Audio Recording, then run again.")
        }
        guard let me = content.applications.first(where: { $0.processID == getpid() }) else { throw DemoError("own app not shareable") }
        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else { throw DemoError("display not found") }

        // Capture only this app's windows, cropped to the main window.
        let filter = SCContentFilter(display: display, including: [me], exceptingWindows: [])
        let wf = window.frame, sf = screen.frame
        let src = CGRect(x: wf.minX - sf.minX, y: sf.maxY - wf.maxY, width: wf.width, height: wf.height)
        scale = screen.backingScaleFactor
        capW = Int(src.width * scale); capH = Int(src.height * scale)

        let cfg = SCStreamConfiguration()
        cfg.sourceRect = src
        cfg.width = capW
        cfg.height = capH
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.colorSpaceName = CGColorSpace.sRGB
        cfg.showsCursor = false
        cfg.backgroundColor = .clear
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: fps)
        cfg.queueDepth = 6

        setUpGeometry(window: window)
        try setUpWriter()
        buildAssets()

        let s = SCStream(filter: filter, configuration: cfg, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: captureQueue)
        try await s.startCapture()
        stream = s

        // Wait for the first frame, then start the clock.
        let deadline = Date().addingTimeInterval(5)
        while currentFrame() == nil && Date() < deadline { try? await Task.sleep(nanoseconds: 20_000_000) }
        guard currentFrame() != nil else { throw DemoError("no frames from ScreenCaptureKit") }
        t0 = CACurrentMediaTime()
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: renderQueue)
        t.schedule(deadline: .now(), repeating: .nanoseconds(Int(1_000_000_000 / fps)), leeway: .milliseconds(1))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    /// Fades out, stops capture and finishes the file.
    func stop() async {
        guard !stopping, writer != nil else { return }
        renderQueue.sync { fadeOutStart = CACurrentMediaTime() }
        try? await Task.sleep(nanoseconds: 700_000_000)
        renderQueue.sync { stopping = true; timer?.cancel(); timer = nil }
        try? await stream?.stopCapture()
        stream = nil
        input?.markAsFinished()
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            writer?.finishWriting { c.resume() }
        }
        if let err = writer?.error {
            FileHandle.standardError.write("DEMO: writer error \(err)\n".data(using: .utf8)!)
        } else {
            FileHandle.standardError.write("DEMO: wrote \(output.path)\n".data(using: .utf8)!)
        }
    }

    /// Saves a PNG of the next frame (window on its background, no cursor) as `<name>.png`.
    func still(_ name: String) {
        renderQueue.async { self.pendingStills.append(name) }
    }

    // MARK: SCStream

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sb.isValid,
              let atts = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = atts.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let pb = sb.imageBuffer else { return }
        lock.lock(); latest = pb; lock.unlock()
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        FileHandle.standardError.write("DEMO: capture stopped: \(error.localizedDescription)\n".data(using: .utf8)!)
    }

    private func currentFrame() -> CVPixelBuffer? {
        lock.lock(); defer { lock.unlock() }
        return latest
    }

    // MARK: setup

    private func setUpGeometry(window: NSWindow) {
        padX = 72 * scale
        padTop = 64 * scale
        padBottom = 92 * scale   // room for the key label under the window
        canvas = CGRect(x: 0, y: 0, width: CGFloat(capW) + 2 * padX, height: CGFloat(capH) + padTop + padBottom)
        let targetW: CGFloat = 1920
        outScale = min(1, targetW / canvas.width)
        outW = Int((canvas.width * outScale / 2).rounded()) * 2
        outH = Int((canvas.height * outScale / 2).rounded()) * 2
    }

    private func setUpWriter() throws {
        try? FileManager.default.removeItem(at: output)
        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        let w = try AVAssetWriter(outputURL: output, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: outW,
            AVVideoHeightKey: outH,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 12_000_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: Int(fps),
                AVVideoMaxKeyFrameIntervalKey: Int(fps) * 2,
            ],
        ]
        let inp = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        inp.expectsMediaDataInRealTime = true
        let ad = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: inp, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: outW,
            kCVPixelBufferHeightKey as String: outH,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        ])
        w.add(inp)
        guard w.startWriting() else { throw w.error ?? DemoError("can't start writer") }
        w.startSession(atSourceTime: .zero)
        writer = w; input = inp; adaptor = ad
    }

    private func buildAssets() {
        // Soft "mesh" of glows around the window: Linnet's coral and amber, a warm red, and a cool
        // teal for contrast, on a deep night-blue (dark) or warm cream (light) base. No purple.
        let dark = Demo.appearance == "dark"
        let W = canvas.width, H = canvas.height
        let base = dark ? CIColor(red: 0.05, green: 0.07, blue: 0.10) : CIColor(red: 1.0, green: 0.96, blue: 0.92)
        var bg = CIImage(color: base).cropped(to: canvas)
        // (x, y, radius) as fractions of the canvas width/height; colour; strength in dark/light.
        let glows: [(CGFloat, CGFloat, CGFloat, CIColor, CGFloat, CGFloat)] = [
            (0.08, 0.92, 0.55, CIColor(red: 0.88, green: 0.54, blue: 0.42), 0.95, 0.70),  // coral, top-left
            (0.95, 0.05, 0.55, CIColor(red: 0.95, green: 0.72, blue: 0.50), 0.85, 0.75),  // amber, bottom-right
            (0.45, -0.05, 0.42, CIColor(red: 0.86, green: 0.36, blue: 0.22), 0.70, 0.45), // warm red, bottom
            (0.97, 0.95, 0.48, CIColor(red: 0.10, green: 0.47, blue: 0.52), 0.80, 0.40),  // teal, top-right
            (0.02, 0.10, 0.35, CIColor(red: 0.13, green: 0.38, blue: 0.45), 0.55, 0.30),  // teal, bottom-left
        ]
        for (x, y, r, c, aDark, aLight) in glows {
            let a = dark ? aDark : aLight
            let g = CIFilter.radialGradient()
            g.center = CGPoint(x: W * x, y: H * y)
            g.radius0 = 0
            g.radius1 = Float(W * r)
            g.color0 = CIColor(red: c.red, green: c.green, blue: c.blue, alpha: a)
            g.color1 = CIColor(red: c.red, green: c.green, blue: c.blue, alpha: 0)
            bg = g.outputImage!.cropped(to: canvas).composited(over: bg)
        }
        // Blend the glows into one smooth field, then add a gentle vignette to frame the window.
        bg = bg.clampedToExtent().applyingGaussianBlur(sigma: Double(W * 0.04)).cropped(to: canvas)
        let v = CIFilter.radialGradient()
        v.center = CGPoint(x: W / 2, y: H / 2)
        v.radius0 = Float(min(W, H) * 0.45)
        v.radius1 = Float(max(W, H) * 0.75)
        v.color0 = CIColor(red: 0, green: 0, blue: 0, alpha: 0)
        v.color1 = CIColor(red: 0, green: 0, blue: 0, alpha: dark ? 0.35 : 0.08)
        bg = v.outputImage!.cropped(to: canvas).composited(over: bg)
        background = bg

        // Cursor: the system arrow, drawn large and crisp.
        let arrow = NSCursor.arrow
        let size = arrow.image.size
        let px = scale * 1.35
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * px), pixelsHigh: Int(size.height * px),
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        arrow.image.draw(in: NSRect(x: 0, y: 0, width: size.width * px, height: size.height * px))
        NSGraphicsContext.restoreGraphicsState()
        if let cg = rep.cgImage { cursorImage = CIImage(cgImage: cg) }
        // Hotspot is measured from the top-left; CI is bottom-left.
        cursorHotspot = CGPoint(x: arrow.hotSpot.x * px, y: (size.height - arrow.hotSpot.y) * px)

        // Click ripple ring.
        let ringPx = 160
        let ring = NSImage(size: NSSize(width: ringPx, height: ringPx), flipped: false) { rect in
            let path = NSBezierPath(ovalIn: rect.insetBy(dx: 6, dy: 6))
            path.lineWidth = 6
            NSColor(srgbRed: 0.95, green: 0.6, blue: 0.4, alpha: 1).setStroke()
            path.stroke()
            NSColor(srgbRed: 0.95, green: 0.6, blue: 0.4, alpha: 0.18).setFill()
            path.fill()
            return true
        }
        if let cg = ring.cgImage(forProposedRect: nil, context: nil, hints: nil) { ringImage = CIImage(cgImage: cg) }

        // Traffic lights, drawn in place of the hidden real buttons.
        if !trafficLights.isEmpty {
            let colors = [NSColor(srgbRed: 1, green: 0.373, blue: 0.341, alpha: 1),
                          NSColor(srgbRed: 0.996, green: 0.737, blue: 0.180, alpha: 1),
                          NSColor(srgbRed: 0.157, green: 0.784, blue: 0.251, alpha: 1)]
            let size = NSSize(width: CGFloat(capW) / scale, height: CGFloat(capH) / scale)
            let img = NSImage(size: size, flipped: false) { _ in
                for (i, r) in self.trafficLights.enumerated() where i < colors.count {
                    let d: CGFloat = 12
                    let c = NSRect(x: r.midX - d / 2, y: r.midY - d / 2, width: d, height: d)
                    colors[i].setFill()
                    NSBezierPath(ovalIn: c).fill()
                    NSColor(white: 0, alpha: 0.12).setStroke()
                    let edge = NSBezierPath(ovalIn: c.insetBy(dx: 0.25, dy: 0.25))
                    edge.lineWidth = 0.5
                    edge.stroke()
                }
                return true
            }
            var rect = NSRect(origin: .zero, size: size)
            let hints: [NSImageRep.HintKey: Any] = [.ctm: NSAffineTransform(transform: AffineTransform(scale: scale))]
            if let cg = img.cgImage(forProposedRect: &rect, context: nil, hints: hints) {
                let ci = CIImage(cgImage: cg)
                let s = CGFloat(capW) / ci.extent.width
                lightsImage = ci.transformed(by: CGAffineTransform(scaleX: s, y: s))
            }
        }
    }

    private func keyImage(_ text: String) -> CIImage? {
        if let k = keyImages[text] { return k }
        let font = NSFont.systemFont(ofSize: 26 * scale / 2 * 1.4, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let ts = (text as NSString).size(withAttributes: attrs)
        let h = ts.height + 22 * scale / 2 * 1.4
        let w = max(h * 1.6, ts.width + 44 * scale / 2 * 1.4)
        let img = NSImage(size: NSSize(width: w, height: h), flipped: false) { rect in
            NSColor(white: 0.08, alpha: 0.82).setFill()
            NSBezierPath(roundedRect: rect, xRadius: h / 2.6, yRadius: h / 2.6).fill()
            NSColor(white: 1, alpha: 0.14).setStroke()
            let border = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: h / 2.6, yRadius: h / 2.6)
            border.lineWidth = 2
            border.stroke()
            (text as NSString).draw(at: NSPoint(x: (w - ts.width) / 2, y: (h - ts.height) / 2), withAttributes: attrs)
            return true
        }
        guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let ci = CIImage(cgImage: cg)
        keyImages[text] = ci
        return ci
    }

    // MARK: render

    private func tick() {
        guard !stopping, let input, let adaptor, input.isReadyForMoreMediaData, let pb = currentFrame() else { return }
        let now = CACurrentMediaTime()
        let frame = Int64(((now - t0) * Double(fps)).rounded())
        guard frame > lastFrame else { return }

        let win = CIImage(cvPixelBuffer: pb)
        if shadow == nil { shadow = makeShadow(from: win) }
        let base = compose(window: win)

        if !pendingStills.isEmpty {
            let names = pendingStills; pendingStills = []
            for n in names { saveStill(base, name: n) }
        }

        var img = drawOverlays(on: base, at: now)
        // Fade in from the background at the start, out at the end.
        var alpha = min(1, (now - t0) / 0.45)
        if let f = fadeOutStart { alpha = min(alpha, max(0, 1 - (now - f) / 0.6)) }
        if alpha < 1, let bg = background {
            img = img.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: alpha)])
                .composited(over: bg)
        }

        let out = img.transformed(by: CGAffineTransform(scaleX: outScale, y: outScale))
        guard let pool = adaptor.pixelBufferPool else { return }
        var outPB: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &outPB)
        guard let outPB else { return }
        ci.render(out, to: outPB, bounds: CGRect(x: 0, y: 0, width: outW, height: outH), colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        if adaptor.append(outPB, withPresentationTime: CMTime(value: frame, timescale: fps)) { lastFrame = frame }
    }

    private func makeShadow(from win: CIImage) -> CIImage {
        // The window's own alpha (rounded corners included), blurred and offset downward.
        let black = win.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0.55),
        ])
        return black.clampedToExtent().cropped(to: win.extent)
            .applyingGaussianBlur(sigma: Double(22 * scale))
            .transformed(by: CGAffineTransform(translationX: padX, y: padBottom - 18 * scale))
            .cropped(to: canvas)
    }

    private func compose(window win: CIImage) -> CIImage {
        var w = win
        if let lights = lightsImage { w = lights.composited(over: win).cropped(to: win.extent) }
        let placed = w.transformed(by: CGAffineTransform(translationX: padX, y: padBottom))
        var img = background ?? CIImage(color: .black).cropped(to: canvas)
        if let shadow { img = shadow.composited(over: img) }
        return placed.composited(over: img).cropped(to: canvas)
    }

    /// Window point (bottom-left origin) → canvas pixel.
    private func toCanvas(_ p: CGPoint) -> CGPoint {
        CGPoint(x: padX + p.x * scale, y: padBottom + p.y * scale)
    }

    private func drawOverlays(on base: CIImage, at t: CFTimeInterval) -> CIImage {
        var img = base
        let st = DemoOverlay.shared.state(at: t)
        if let ring = ringImage {
            for (p, prog) in st.ripples {
                let c = toCanvas(p)
                let d = CGFloat(12 + 46 * prog) * scale
                let s = d / ring.extent.width
                let a = CGFloat(1 - prog) * 0.9
                let r = ring.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: a)])
                    .transformed(by: CGAffineTransform(scaleX: s, y: s))
                    .transformed(by: CGAffineTransform(translationX: c.x - d / 2, y: c.y - d / 2))
                img = r.composited(over: img)
            }
        }
        if let p = st.cursor, let cur = cursorImage {
            let c = toCanvas(p)
            let s: CGFloat = st.pressed ? 0.86 : 1
            let placed = cur
                .transformed(by: CGAffineTransform(translationX: -cursorHotspot.x, y: -cursorHotspot.y))
                .transformed(by: CGAffineTransform(scaleX: s, y: s))
                .transformed(by: CGAffineTransform(translationX: c.x, y: c.y))
            img = placed.composited(over: img)
        }
        if let (text, a) = st.key, let k = keyImage(text) {
            let x = canvas.midX - k.extent.width / 2
            let y = (padBottom - k.extent.height) / 2
            let rise = CGFloat(1 - a) * 10 * scale
            let placed = k.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(a))])
                .transformed(by: CGAffineTransform(translationX: x, y: y - rise))
            img = placed.composited(over: img)
        }
        return img.cropped(to: canvas)
    }

    private func saveStill(_ img: CIImage, name: String) {
        let url = output.deletingLastPathComponent().appendingPathComponent(name + ".png")
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let data = ci.pngRepresentation(of: img, format: .RGBA8, colorSpace: cs) else { return }
        try? data.write(to: url)
    }
}
