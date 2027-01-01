import AppKit
import CoreImage
import ScreenCaptureKit

/// The app's clock, in seconds: also the one ScreenCaptureKit stamps its pictures with.
func now() -> Double { CACurrentMediaTime() }

/// 256 x 160 brightness samples of a picture, to tell cheaply whether it
/// changed. A coarser grid missed a few typed letters.
struct Grid {
    static let columns = 256, rows = 160
    var cells: [UInt8] = []

    /// From 32-bit BGRA pixels, at the middle of each cell.
    init(_ bytes: UnsafeRawPointer, width: Int, height: Int, bytesPerRow: Int) {
        let p = bytes.assumingMemoryBound(to: UInt8.self)
        cells = [UInt8](repeating: 0, count: Self.columns * Self.rows)
        for r in 0..<Self.rows {
            let row = p + (r * height + height / 2) / Self.rows * bytesPerRow
            for c in 0..<Self.columns {
                let o = (c * width + width / 2) / Self.columns * 4
                let blue = Int(row[o]) * 29
                let green = Int(row[o + 1]) * 150
                let red = Int(row[o + 2]) * 77
                cells[r * Self.columns + c] = UInt8((blue + green + red) >> 8)
            }
        }
    }

    init() {}

    /// Anywhere, or only within 48 pixels of a point of a picture of that size.
    func differs(from other: Grid, near p: (x: Double, y: Double)? = nil, width: Int = 1, height: Int = 1) -> Bool {
        guard cells.count == other.cells.count, !cells.isEmpty else { return cells.count != other.cells.count }
        func range(_ v: Double, _ size: Int, _ count: Int) -> ClosedRange<Int> {
            let at = { (v: Double) in min(count - 1, max(0, Int(v / Double(size) * Double(count)))) }
            return at(v - 48)...at(v + 48)
        }
        let rows = p.map { range($0.y, height, Self.rows) } ?? 0...Self.rows - 1
        let columns = p.map { range($0.x, width, Self.columns) } ?? 0...Self.columns - 1
        return rows.contains { r in
            columns.contains { c in abs(Int(cells[r * Self.columns + c]) - Int(other.cells[r * Self.columns + c])) > 6 }
        }
    }
}

struct Picture {
    var image: CGImage?
    /// The app shows no window.
    var gray = false
    var map: Mapping
    var grid = Grid()
    var captured = now()

    /// As JPEG, with a plain box over every password field (global points).
    func jpeg(hiding secrets: [CGRect]) -> Data {
        let c = CGContext(data: nil, width: map.width, height: map.height, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let all = CGRect(x: 0, y: 0, width: map.width, height: map.height)
        c.setFillColor(gray: gray ? 0.85 : 0, alpha: 1)
        c.fill(all)
        if let image { c.draw(image, in: all) }
        c.setFillColor(gray: 0, alpha: 1)
        let sx = Double(map.width) / map.area.width, sy = Double(map.height) / map.area.height
        for s in secrets {
            c.fill(CGRect(x: (s.minX - map.area.minX) * sx, y: (map.area.maxY - s.maxY) * sy, width: s.width * sx, height: s.height * sy).insetBy(dx: -2, dy: -2))
        }
        return c.makeImage().flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .jpeg, properties: [.compressionFactor: 0.7]) } ?? Data()
    }
}

/// Watches the windows of one app, never anything else: a picture each time
/// they change, at most four a second.
final class Eyes: NSObject, SCStreamOutput, SCStreamDelegate {
    private let pid: pid_t, seen: (Picture) -> Void
    /// The user pressed "Stop sharing" in the menu bar.
    private let refused: () -> Void
    private let queue = DispatchQueue(label: "hansom.eyes")
    private let context = CIContext(options: [.cacheIntermediates: false])
    // All below only on `queue`.
    private var stopped = false, busy = false
    private var place: (filter: SCContentFilter, frame: CGRect, scale: Double, away: UInt32?)?
    private var stream: SCStream?, map: Mapping?, last: Grid?
    /// When an app without a window (Finder with none open) is shown as a gray
    /// picture, so that the work can go on, for example with cmd+n.
    private var grayAt: Double, retryAt = 0.0

    init(pid: pid_t, grayAt: Double, seen: @escaping (Picture) -> Void, refused: @escaping () -> Void) {
        (self.pid, self.grayAt, self.seen, self.refused) = (pid, grayAt, seen, refused)
        super.init()
        look()
    }

    func stop() {
        queue.async { [self] in
            stopped = true
            close()
        }
    }

    /// A new stream delivers the current window even when an input left its pixels unchanged.
    func refresh() {
        queue.async { [self] in
            guard !stopped else { return }
            close()
            grayAt = now()
            look()
        }
    }

    /// Called four times a second: the windows may have opened, moved or gone.
    func look() {
        queue.async { [self] in
            guard !stopped, !busy, now() >= retryAt else { return }
            var windows = Self.windows(pid), away: Behind.Window?
            if windows.isEmpty, Behind.isBehind(pid) {
                away = Behind.window(pid)
                windows = away.map { [$0.frame] } ?? []
            }
            if let place, place.away != away?.id {
                self.place = nil
                close()
            }
            if let place, let area = away?.frame ?? Self.area(windows, in: place.frame) {
                if area != map?.area { open(area, place) }
            } else if let first = windows.first {
                find(first, away: away?.id)
            } else {
                if stream != nil { grayAt = now() + 1 }  // it may only be on its way to another Space
                close()
                guard now() >= grayAt else { return }
                grayAt = .infinity
                let screen = CGMainDisplayID()
                seen(Picture(gray: true, map: Mapping(area: CGDisplayBounds(screen), scale: Self.scale(screen))))
            }
        }
    }

    /// The display a window is on, and the filter that shows only this app there.
    /// Or the one window on a desktop that the user is not on.
    private func find(_ window: CGRect, away: UInt32?) {
        busy = true
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { [weak self] content, _ in
            self?.queue.async {
                guard let self, !self.stopped else { return }
                self.busy = false
                guard let content, let app = content.applications.first(where: { $0.processID == self.pid }),
                      let display = content.displays.first(where: { $0.frame.contains(CGPoint(x: window.midX, y: window.midY)) }) ?? content.displays.first
                else { return }  // the next look tries again
                let one = away.flatMap { id in content.windows.first { $0.windowID == id } }
                if away != nil, one == nil { return }
                self.place = (one.map { SCContentFilter(desktopIndependentWindow: $0) } ?? SCContentFilter(display: display, including: [app], exceptingWindows: []),
                              CGDisplayBounds(display.displayID), Self.scale(display.displayID), away)
                self.close()
                self.look()
            }
        }
    }

    /// A new stream for each new area: it always begins with a whole picture
    /// of it, and no picture is ever read with the measures of another.
    private func open(_ area: CGRect, _ place: (filter: SCContentFilter, frame: CGRect, scale: Double, away: UInt32?)) {
        let m = Mapping(area: area, scale: place.scale), c = SCStreamConfiguration()
        (c.width, c.height) = (m.width, m.height)
        if place.away == nil { c.sourceRect = area.offsetBy(dx: -place.frame.minX, dy: -place.frame.minY) } else { c.ignoreShadowsSingleWindow = true }
        c.minimumFrameInterval = CMTime(value: 1, timescale: 4)
        c.pixelFormat = kCVPixelFormatType_32BGRA
        let s = SCStream(filter: place.filter, configuration: c, delegate: self)
        close()
        guard (try? s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)) != nil else { return retryAt = now() + 1 }
        (stream, map) = (s, m)
        s.startCapture { [weak self] error in if let error { self?.ended(s, error) } }
    }

    private func close() {
        stream?.stopCapture { _ in }
        (stream, map, last) = (nil, nil, nil)
    }

    func stream(_ s: SCStream, didStopWithError error: Error) { ended(s, error) }

    private func ended(_ s: SCStream, _ error: Error) {
        queue.async { [self] in
            guard s === stream, !stopped else { return }
            (stream, map, last) = (nil, nil, nil)
            retryAt = now() + 1
            if (error as? SCStreamError)?.code == .userStopped { refused() }
        }
    }

    func stream(_ s: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard s === stream, let map, let pixels = sb.imageBuffer,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              info[.status] as? Int == SCFrameStatus.complete.rawValue else { return }
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        let grid = CVPixelBufferGetBaseAddress(pixels).map {
            Grid($0, width: CVPixelBufferGetWidth(pixels), height: CVPixelBufferGetHeight(pixels), bytesPerRow: CVPixelBufferGetBytesPerRow(pixels))
        }
        CVPixelBufferUnlockBaseAddress(pixels, .readOnly)
        guard let grid, last.map({ grid.differs(from: $0) }) ?? true else { return }
        let image = CIImage(cvPixelBuffer: pixels)
        guard let copy = context.createCGImage(image, from: image.extent) else { return }
        last = grid
        // When it was on the screen: the harness compares it with when a key or click was posted.
        let shown = (info[.displayTime] as? NSNumber).map { CMClockMakeHostTimeFromSystemUnits($0.uint64Value).seconds }
        seen(Picture(image: copy, map: map, grid: grid, captured: min(shown ?? now(), now())))
    }

    // MARK: windows

    /// The app's normal windows on screen, front to back, in global points.
    static func windows(_ pid: pid_t) -> [CGRect] {
        list().filter { $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0[kCGWindowLayer as String] as? Int == 0 }
            .compactMap(bounds).filter { $0.width >= 8 && $0.height >= 8 }
    }

    static func list() -> [[String: Any]] {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    }

    static func bounds(_ w: [String: Any]) -> CGRect? {
        (w[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }
    }

    /// What the picture shows: all windows on the display and 8 points around them.
    static func area(_ windows: [CGRect], in display: CGRect) -> CGRect? {
        let all = windows.reduce(CGRect.null) { $0.union($1) }
        let r = all.isNull ? .null : all.insetBy(dx: -8, dy: -8).integral.intersection(display)
        return r.width >= 16 && r.height >= 16 ? r : nil
    }

    private static func scale(_ id: CGDirectDisplayID) -> Double {
        CGDisplayCopyDisplayMode(id).map { Double($0.pixelWidth) / Double(max(1, $0.width)) } ?? 1
    }
}
