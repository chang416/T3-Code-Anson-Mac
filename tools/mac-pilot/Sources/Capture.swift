import Foundation
import AppKit
import CoreGraphics
import ScreenCaptureKit
import Vision
import ImageIO
import UniformTypeIdentifiers
import CoreText
import CoreImage

struct Shot {
    let image: CGImage
    let rect: CGRect        // logical (points) global rect the image covers
    let engine: String
    let attempts: [String]
}

func displays() -> [(CGDirectDisplayID, CGRect)] {
    var ids = [CGDirectDisplayID](repeating: 0, count: 16)
    var n: UInt32 = 0
    CGGetActiveDisplayList(16, &ids, &n)
    return (0..<Int(n)).map { (ids[$0], CGDisplayBounds(ids[$0])) }
}

func displayScale(for rect: CGRect) -> CGFloat {
    let ds = displays()
    let d = ds.max(by: { $0.1.intersection(rect).width * $0.1.intersection(rect).height < $1.1.intersection(rect).width * $1.1.intersection(rect).height }) ?? (CGMainDisplayID(), CGDisplayBounds(CGMainDisplayID()))
    if let mode = CGDisplayCopyDisplayMode(d.0), d.1.width > 0 { return CGFloat(mode.pixelWidth) / d.1.width }
    return 2
}

func loadImage(_ path: String) -> CGImage? {
    // read bytes eagerly: the temp file is deleted right after, and CGImageSource decodes lazily
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
          let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
}

private func captureCLI(rect: CGRect, windowID: CGWindowID?, timeout: Double) throws -> CGImage {
    let path = tmpFile("png")
    var args = ["-x", "-t", "png"]
    if let w = windowID { args += ["-o", "-l", "\(w)"] }
    else { args += ["-R", "\(ri(rect.minX)),\(ri(rect.minY)),\(ri(rect.width)),\(ri(rect.height))"] }
    args.append(path)
    let r = runProc("/usr/sbin/screencapture", args, timeout: timeout)
    defer { try? FileManager.default.removeItem(atPath: path) }
    if r.timedOut { throw Fail("screencapture timed out after \(timeout)s") }
    guard r.status == 0, let img = loadImage(path) else {
        throw Fail("screencapture exit \(r.status): \(r.err.trimmingCharacters(in: .whitespacesAndNewlines))")
    }
    return img
}

private func captureSCK(rect: CGRect, windowID: CGWindowID?, timeout: Double) throws -> CGImage {
    let sem = DispatchSemaphore(value: 0)
    var result: CGImage?
    var err: Error?
    let scale = displayScale(for: rect)
    Task.detached {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: windowID == nil)
            let cfg = SCStreamConfiguration()
            cfg.showsCursor = false
            let filter: SCContentFilter
            if let wid = windowID {
                guard let w = content.windows.first(where: { $0.windowID == wid }) else { throw Fail("SCK: window \(wid) not in shareable content") }
                filter = SCContentFilter(desktopIndependentWindow: w)
                cfg.width = Int(w.frame.width * scale); cfg.height = Int(w.frame.height * scale)
            } else {
                guard let d = content.displays.first(where: { CGDisplayBounds($0.displayID).intersects(rect) }) ?? content.displays.first else {
                    throw Fail("SCK: no display")
                }
                let db = CGDisplayBounds(d.displayID)
                filter = SCContentFilter(display: d, excludingWindows: [])
                cfg.sourceRect = CGRect(x: rect.minX - db.minX, y: rect.minY - db.minY, width: rect.width, height: rect.height)
                cfg.width = Int(rect.width * scale); cfg.height = Int(rect.height * scale)
            }
            result = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        } catch { err = error }
        sem.signal()
    }
    if sem.wait(timeout: .now() + timeout) == .timedOut { throw Fail("ScreenCaptureKit timed out after \(timeout)s (bridge stalled) — abandoned") }
    if let e = err { throw (e as? Fail) ?? Fail("ScreenCaptureKit: \(e.localizedDescription)") }
    guard let img = result else { throw Fail("ScreenCaptureKit returned no image") }
    return img
}

private typealias CGWLCreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
private let cgCreateImage: CGWLCreateImage? = {
    guard let h = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW),
          let s = dlsym(h, "CGWindowListCreateImage") else { return nil }
    return unsafeBitCast(s, to: CGWLCreateImage.self)
}()

private func captureCG(rect: CGRect, windowID: CGWindowID?) throws -> CGImage {
    guard let f = cgCreateImage else { throw Fail("CGWindowListCreateImage unavailable on this macOS") }
    let img: CGImage?
    if let w = windowID { img = f(.null, 8 /*includingWindow*/, w, 1 | 8 /*ignoreFraming|bestResolution*/)?.takeRetainedValue() }
    else { img = f(rect, 1 /*onScreenOnly*/, 0, 8)?.takeRetainedValue() }
    guard let i = img, i.width > 1 else { throw Fail("CGWindowListCreateImage returned nothing") }
    return i
}

/// Capture with a fallback chain. Each engine is isolated by a timeout so a stalled bridge can't hang the server.
func capture(rect: CGRect, windowID: CGWindowID? = nil, engine: String = "auto") throws -> Shot {
    guard CGPreflightScreenCaptureAccess() else {
        let host = responsibleApp()?.name ?? "the app that launched mac-pilot"
        throw Fail("Screen Recording permission is not granted to '\(host)'",
                   hint: "System Settings > Privacy & Security > Screen & System Audio Recording: enable '\(host)'. Open with: open \"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture\"")
    }
    let order: [String]
    switch engine.lowercased() {
    case "cli", "screencapture": order = ["cli", "sck", "cg"]
    case "sck", "screencapturekit": order = ["sck", "cli", "cg"]
    case "cg", "legacy": order = ["cg", "cli", "sck"]
    default: order = ["cli", "sck", "cg"]
    }
    var attempts: [String] = []
    for e in order {
        // window capture first; if that fails for this engine also try the rect
        let variants: [CGWindowID?] = windowID != nil ? [windowID, nil] : [nil]
        for wid in variants {
            let tag = e + (wid != nil ? "(window)" : "(rect)")
            do {
                let img: CGImage
                switch e {
                case "cli": img = try captureCLI(rect: rect, windowID: wid, timeout: 8)
                case "sck": img = try captureSCK(rect: rect, windowID: wid, timeout: 6)
                default: img = try captureCG(rect: rect, windowID: wid)
                }
                if img.width < 2 || img.height < 2 { throw Fail("empty image") }
                attempts.append(tag + " ✓")
                return Shot(image: img, rect: rect, engine: tag, attempts: attempts)
            } catch {
                attempts.append(tag + " ✗ " + ((error as? Fail)?.reason ?? error.localizedDescription))
            }
        }
    }
    throw Fail("all capture engines failed", extra: ["attempts": attempts])
}

// MARK: - Grid render

func encode(_ img: CGImage, format: String, quality: Double = 0.82) -> Data? {
    let data = NSMutableData()
    let type = (format == "png" ? UTType.png : UTType.jpeg).identifier as CFString
    guard let dst = CGImageDestinationCreateWithData(data, type, 1, nil) else { return nil }
    CGImageDestinationAddImage(dst, img, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    guard CGImageDestinationFinalize(dst) else { return nil }
    return data as Data
}

struct Rendered { let data: Data; let mime: String; let width: Int; let height: Int; let pxPerPt: Double; let step: Int; let path: String }

func renderGrid(_ shot: Shot, maxWidth: Int, grid: Bool, format: String) throws -> Rendered {
    let img = shot.image
    let lr = shot.rect
    let W0 = min(img.width, maxWidth)
    let W = max(64, W0)
    let H = max(1, Int((Double(img.height) * Double(W) / Double(img.width)).rounded()))
    let pxPerPt = Double(W) / Double(max(1, lr.width))
    guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw Fail("could not create drawing context")
    }
    ctx.interpolationQuality = .high
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: W, height: H))
    var step = 0
    if grid {
        // flip to top-left coordinates
        ctx.translateBy(x: 0, y: CGFloat(H)); ctx.scaleBy(x: 1, y: -1)
        let span = Double(max(lr.width, lr.height))
        step = [25, 50, 100, 200, 250, 500, 1000].first(where: { span / Double($0) <= 14 }) ?? 1000
        let fontSize = CGFloat(max(10, min(13, Double(W) / 100)))
        let font = CTFontCreateWithName("Menlo-Bold" as CFString, fontSize, nil)
        func label(_ s: String, _ x: CGFloat, _ y: CGFloat) {
            let attr = NSAttributedString(string: s, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0.85, green: 0, blue: 0.35, alpha: 1)])
            let line = CTLineCreateWithAttributedString(attr)
            let b = CTLineGetBoundsWithOptions(line, [])
            let bx = min(max(0, x), CGFloat(W) - b.width - 4), by = min(max(0, y), CGFloat(H) - fontSize - 4)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.85))
            ctx.fill(CGRect(x: bx, y: by, width: b.width + 4, height: fontSize + 3))
            ctx.saveGState()
            ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            ctx.textPosition = CGPoint(x: bx + 2, y: by + fontSize)
            CTLineDraw(line, ctx)
            ctx.restoreGState()
        }
        ctx.setLineWidth(1)
        let s = Double(step)
        var gx = (Double(lr.minX) / s).rounded(.up) * s
        while gx <= Double(lr.maxX) {
            let px = CGFloat((gx - Double(lr.minX)) * pxPerPt)
            let major = Int(gx) % (step * 2) == 0
            ctx.setStrokeColor(CGColor(red: 1, green: 0, blue: 0.4, alpha: major ? 0.6 : 0.35))
            ctx.stroke(CGRect(x: px, y: 0, width: 0, height: CGFloat(H)))
            gx += s
        }
        var gy = (Double(lr.minY) / s).rounded(.up) * s
        while gy <= Double(lr.maxY) {
            let py = CGFloat((gy - Double(lr.minY)) * pxPerPt)
            let major = Int(gy) % (step * 2) == 0
            ctx.setStrokeColor(CGColor(red: 1, green: 0, blue: 0.4, alpha: major ? 0.6 : 0.35))
            ctx.stroke(CGRect(x: 0, y: py, width: CGFloat(W), height: 0))
            gy += s
        }
        gx = (Double(lr.minX) / s).rounded(.up) * s
        while gx <= Double(lr.maxX) { label("\(Int(gx))", CGFloat((gx - Double(lr.minX)) * pxPerPt) + 2, 1); gx += s }
        gy = (Double(lr.minY) / s).rounded(.up) * s
        while gy <= Double(lr.maxY) { label("\(Int(gy))", 1, CGFloat((gy - Double(lr.minY)) * pxPerPt) + 2); gy += s }
    }
    guard let out = ctx.makeImage(), let data = encode(out, format: format) else { throw Fail("could not encode image") }
    let path = tmpFile(format == "png" ? "png" : "jpg")
    try? data.write(to: URL(fileURLWithPath: path))
    return Rendered(data: data, mime: format == "png" ? "image/png" : "image/jpeg", width: W, height: H, pxPerPt: pxPerPt, step: step, path: path)
}

// MARK: - OCR

struct OCRItem { let text: String; let rect: CGRect; let conf: Float; let obs: VNRecognizedText }

func meanLuminance(_ img: CGImage) -> Double {
    let n = 32
    var px = [UInt8](repeating: 0, count: n * n * 4)
    guard let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 1 }
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: n, height: n))
    var sum = 0.0
    for i in 0..<(n * n) { sum += 0.2126 * Double(px[i*4]) + 0.7152 * Double(px[i*4+1]) + 0.0722 * Double(px[i*4+2]) }
    return sum / Double(n * n) / 255
}

private let ocrCIContext = CIContext(options: [.useSoftwareRenderer: false])

func invert(_ img: CGImage) -> CGImage? {
    let ci = CIImage(cgImage: img).applyingFilter("CIColorInvert")
    return ocrCIContext.createCGImage(ci, from: ci.extent)
}

private func recognize(_ img: CGImage, _ lr: CGRect, languages: [String]?, fast: Bool) throws -> [OCRItem] {
    let req = VNRecognizeTextRequest()
    req.recognitionLevel = fast ? .fast : .accurate
    req.usesLanguageCorrection = !fast
    let want = languages ?? ["zh-Hant", "en-US", "zh-Hans", "ja-JP"]
    if let sup = try? req.supportedRecognitionLanguages() {
        let l = want.filter { sup.contains($0) }
        if !l.isEmpty { req.recognitionLanguages = l }
    }
    do { try VNImageRequestHandler(cgImage: img, options: [:]).perform([req]) } catch { throw Fail("Vision OCR failed: \(error.localizedDescription)") }
    return (req.results ?? []).compactMap { o in
        guard let c = o.topCandidates(1).first else { return nil }
        let bb = o.boundingBox
        let r = CGRect(x: lr.minX + bb.minX * lr.width, y: lr.minY + (1 - bb.maxY) * lr.height, width: bb.width * lr.width, height: bb.height * lr.height)
        return OCRItem(text: c.string, rect: r, conf: c.confidence, obs: c)
    }
}

/// On-device OCR. Dark UIs are also recognised on an inverted copy (Vision reads dark-on-light far better) and merged.
func runOCR(_ shot: Shot, languages: [String]? = nil, fast: Bool = false) throws -> [OCRItem] {
    var items = try recognize(shot.image, shot.rect, languages: languages, fast: fast)
    if meanLuminance(shot.image) < 0.5, let inv = invert(shot.image) {
        let extra = try recognize(inv, shot.rect, languages: languages, fast: fast)
        for e in extra {
            let overlapping = items.indices.filter { i in
                let x = items[i].rect.intersection(e.rect)
                return !x.isNull && x.width * x.height > 0.4 * min(e.rect.width * e.rect.height, items[i].rect.width * items[i].rect.height)
            }
            if overlapping.isEmpty { items.append(e) }
            else if overlapping.count == 1, e.conf >= items[overlapping[0]].conf { items[overlapping[0]] = e }
        }
    }
    return items.sorted { abs($0.rect.minY - $1.rect.minY) > 6 ? $0.rect.minY < $1.rect.minY : $0.rect.minX < $1.rect.minX }
}

/// Locate a substring inside OCR results and return a precise logical rect for just that substring.
func ocrFind(_ items: [OCRItem], _ text: String, shotRect lr: CGRect) -> [(OCRItem, CGRect, Int)] {
    var out: [(OCRItem, CGRect, Int)] = []
    let n = norm(text)
    for it in items {
        let sc = matchScore(it.text, text)
        guard sc > 0 else { continue }
        var r = it.rect
        if sc < 3, let range = it.text.range(of: text, options: [.caseInsensitive]) ?? it.text.range(of: n, options: [.caseInsensitive]),
           let box = try? it.obs.boundingBox(for: range) {
            let bb = box.boundingBox
            r = CGRect(x: lr.minX + bb.minX * lr.width, y: lr.minY + (1 - bb.maxY) * lr.height, width: bb.width * lr.width, height: bb.height * lr.height)
        }
        out.append((it, r, sc))
    }
    return out.sorted { $0.2 > $1.2 }
}
