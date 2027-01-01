import AppKit
import Testing
@testable import Hansom

struct LensSearchTests {
    @Test func multipartPreservesEveryCropByte() throws {
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0x00, 0x0A, 0x0D, 0x7F, 0x80, 0xFF, 0xD9])
        let body = LensSearch.multipart(jpeg, boundary: "test-boundary")
        let start = try #require(body.range(of: Data("\r\n\r\n".utf8))?.upperBound)
        let end = try #require(body.range(of: Data("\r\n--test-boundary".utf8), in: start..<body.endIndex)?.lowerBound)
        #expect(body[start..<end] == jpeg)
        #expect(String(decoding: body[..<start], as: UTF8.self).contains("name=\"encoded_image\"; filename=\"point.jpg\""))
    }

    @Test func aCancelledSearchStopsBeforeResolvingTheBrowser() async {
        let search = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await LensSearch.open(jpeg: Data(), from: getpid())
        }
        do {
            try await search.value
            Issue.record("A cancelled click opened a search.")
        } catch {
            #expect(error is CancellationError)
        }
    }

    @Test func onlyVisualResultRedirectsCanOpenInTheBrowser() {
        func result(_ location: String, status: Int = 303, origin: URL = LensSearch.endpoint) -> URL? {
            LensSearch.resultURL(HTTPURLResponse(url: origin, statusCode: status, httpVersion: "HTTP/1.1",
                                                 headerFields: ["Location": location])!)
        }
        let search = "https://www.google.com/search?vsrid=fixture&udm=26"
        #expect(result(search)?.absoluteString == search)
        #expect(result("https://lens.google.com/search?p=fixture", status: 302) != nil)
        for status in [200, 301, 307, 308, 429] { #expect(result(search, status: status) == nil) }
        #expect(result(search, origin: URL(string: "https://example.org/")!) == nil)
        for bad in ["https://lens.google.com/", "https://lens.google.com/v3/upload?vsrid=fixture",
                    "https://www.google.com/imghp", "https://www.google.com/search?q=fixture",
                    "https://www.google.com/search?vsrid=", "https://lens.google.com/search?vsrid=fixture",
                    "http://www.google.com/search?vsrid=fixture", "https://www.google.com.evil.example/search?vsrid=fixture",
                    "https://www.google.com@other.example/search?vsrid=fixture", "https://user@www.google.com/search?vsrid=fixture",
                    "https://www.google.com:8000/search?vsrid=fixture", "https://www.google.com/search?vsrid=fixture#other",
                    "//www.google.com/search?vsrid=fixture", "/search?vsrid=fixture"] {
            #expect(result(bad) == nil)
        }
    }

    /// Opt in to send this generated geometric figure to Google. The test never reads a screenshot.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HANSOM_TEST_LIVE_LENS"] == "1"))
    func googleReturnsAVisualSearchForTheFixture() async throws {
        let context = try #require(CGContext(data: nil, width: 360, height: 240, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor.white)
        context.fill(CGRect(x: 0, y: 0, width: 360, height: 240))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fillEllipse(in: CGRect(x: 80, y: 40, width: 150, height: 150))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 175, y: 100, width: 90, height: 90))
        let crop = try #require(context.makeImage()?.cropping(to: CGRect(x: 65, y: 30, width: 240, height: 180)))
        let jpeg = try #require(NSBitmapImageRep(cgImage: crop).representation(using: .jpeg, properties: [:]))
        let url = try await LensSearch.upload(jpeg)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        #expect(query?.first(where: { $0.name == "vsdim" })?.value == "\(crop.width),\(crop.height)")
    }
}

struct ImageDestinationTests {
    @Test func copyUsesOnlyThePreviewAndSurvivesACancelledCopy() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let context = try #require(CGContext(data: nil, width: 6, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 6, height: 4))
        let source = try #require(context.makeImage())
        let jpeg = try #require(NSBitmapImageRep(cgImage: source).representation(using: .jpeg, properties: [:]))
        try ImageDestination.copy(jpeg: jpeg, to: board)
        let png = try #require(board.data(forType: .png))
        let decoded = try #require(NSBitmapImageRep(data: png))
        #expect(png.starts(with: [0x89, 0x50, 0x4e, 0x47]) && decoded.pixelsWide == 6 && decoded.pixelsHigh == 4)
        #expect(!((board.types ?? []).contains(Insert.mark)))
        let count = board.changeCount
        #expect(throws: Refused.self) { try ImageDestination.copy(jpeg: Data(), to: board) }
        #expect(board.changeCount == count)
    }
}
