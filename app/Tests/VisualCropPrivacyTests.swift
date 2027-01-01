import AppKit
import Testing
@testable import Hansom

struct VisualCropPrivacyTests {
    @Test func retriesOnlyWhenAnAXElementVanishedAndOnlyOnce() async throws {
        var attempts = 0
        let result = try await VisualCrop.retryVanishedElement {
            attempts += 1
            if attempts == 1 { throw VisualCrop.Vanished.element }
            return attempts
        }
        #expect(result == 2)
        attempts = 0
        await #expect(throws: Refused.self) {
            try await VisualCrop.retryVanishedElement {
                attempts += 1
                throw VisualCrop.Vanished.element
            }
        }
        #expect(attempts == 2)
        attempts = 0
        await #expect(throws: Refused.self) {
            try await VisualCrop.retryVanishedElement {
                attempts += 1
                throw Refused("Missing protection metadata")
            }
        }
        #expect(attempts == 1)
    }

    /// Starts a fresh Brave process with an isolated profile and a local, synthetic page.
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["HANSOM_TEST_BRAVE_CROP"] == "1"))
    func densePageMasksAVisiblePasswordAfterTwentyThousandOffscreenRows() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApp.finishLaunching()
        let name = "Hansom dense fixture \(UUID())"
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let page = folder.appendingPathComponent("fixture.html")
        // The password is last in DOM order but fixed inside the red image on screen.
        let svg = "<svg xmlns='http://www.w3.org/2000/svg' width='320' height='240'><rect width='320' height='240' fill='red'/></svg>"
        let rows = (0..<20_000).map { "<div>Ordinary row \($0)</div>" }.joined()
        let html = """
        <title>\(name)</title><body style="margin:36px"><img alt="Owned red rectangle" width="320" height="240"
        src="data:image/svg+xml;base64,\(Data(svg.utf8).base64EncodedString())">
        \(rows)<input type="password" value="fixture" style="position:fixed;left:116px;top:96px;width:60px;height:30px;background:white">
        """
        try html.write(to: page, atomically: true, encoding: .utf8)
        let browser = Process()
        browser.executableURL = URL(fileURLWithPath: "/Applications/Brave Browser.app/Contents/MacOS/Brave Browser")
        browser.arguments = ["--user-data-dir=" + folder.appendingPathComponent("Profile").path, "--no-first-run", "--no-default-browser-check",
                             "--disable-background-networking", "--disable-sync", "--disable-extensions", "--disable-component-update",
                             "--use-mock-keychain", "--password-store=basic", "--host-resolver-rules=MAP * ~NOTFOUND",
                             "--force-renderer-accessibility=complete", "--window-position=128,90", "--window-size=640,480", "--app=" + page.absoluteString]
        browser.standardOutput = FileHandle.nullDevice
        browser.standardError = FileHandle.nullDevice
        try browser.run()
        defer { if browser.isRunning { browser.terminate(); browser.waitUntilExit() } }
        let pid = browser.processIdentifier
        let app = AXNode(pid: pid)
        var window: AXNode?
        for _ in 0..<100 where window == nil {
            try await Task.sleep(nanoseconds: 100_000_000)
            window = app.allWindows.first { $0.title.contains(name) }
        }
        let root = try #require(window)
        let own = try #require(Behind.window(root))
        _ = NSRunningApplication(processIdentifier: pid)?.activate(options: [])
        _ = AXUIElementPerformAction(root.element, kAXRaiseAction as CFString)
        var web: AXNode?
        for _ in 0..<50 where web == nil {
            var pending = [root]
            while let node = pending.popLast() {
                if node.role == "AXWebArea" { web = node; break }
                pending += node.children
            }
            if web == nil { try await Task.sleep(nanoseconds: 100_000_000) }
        }
        let viewport = try #require(web?.frame)
        let password = CGPoint(x: viewport.minX + 130, y: viewport.minY + 108)
        for _ in 0..<80 {
            if app.element(at: password)?.isSecure == true { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        try #require(app.element(at: password)?.isSecure == true)
        let anchor = CGPoint(x: viewport.minX + 50, y: viewport.minY + 50)
        let selected = try #require(app.element(at: anchor))
        #expect(selected.role == "AXImage")
        let rect = try #require(selected.frame)
        #expect(rect.size == CGSize(width: 320, height: 240))
        let place = PointedItem.Location(pid: pid, window: own.id, windowFrame: own.frame, objectFrame: rect)
        let crop = try await VisualCrop.capture(window: root, place: place, at: anchor, rect: rect, ignoringPanels: [])
        let bitmap = try #require(NSBitmapImageRep(data: crop.jpeg))
        let scale = Double(bitmap.pixelsWide) / rect.width
        func color(_ x: Double, _ y: Double) throws -> NSColor {
            try #require(bitmap.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB))
        }
        let field = try color(90, 72), image = try color(20, 20)
        #expect(max(field.redComponent, field.greenComponent, field.blueComponent) < 0.06)
        #expect(image.redComponent > 0.85 && max(image.greenComponent, image.blueComponent) < 0.25)
    }
}
