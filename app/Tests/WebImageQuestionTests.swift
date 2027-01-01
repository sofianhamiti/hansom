import AppKit
import Testing
@testable import Hansom

struct WebImageQuestionTests {
    private func jpeg() throws -> Data {
        let context = try #require(CGContext(data: nil, width: 60, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for (x, y, color) in [(0, 20, CGColor(red: 1, green: 0, blue: 0, alpha: 1)), (30, 20, CGColor(red: 0, green: 1, blue: 0, alpha: 1)),
                              (0, 0, CGColor(red: 0, green: 0, blue: 1, alpha: 1)), (30, 0, CGColor(red: 1, green: 1, blue: 1, alpha: 1))] {
            context.setFillColor(color)
            context.fill(CGRect(x: x, y: y, width: 30, height: 20))
        }
        let image = try #require(context.makeImage())
        return try #require(NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [:]))
    }

    @Test func onlyTheExactSiteCounts() throws {
        let site = try #require(ImageDestination.chatGPT.chatURL)
        #expect(WebImageQuestion.sameSite(try #require(URL(string: "https://chatgpt.com/?model=auto")), site))
        for other in ["http://chatgpt.com/", "https://chatgpt.com.example.org/", "https://auth.openai.com/", "https://chatgpt.com:8443/", "https://chatgpt.com@example.org/"] {
            #expect(!WebImageQuestion.sameSite(try #require(URL(string: other)), site), "\(other)")
        }
    }

    @Test func aDraftBesideTheQuestionIsNotTheQuestion() {
        #expect(WebImageQuestion.words("Is this  real?\n\nAnd old?") == WebImageQuestion.words("Is this real?\nAnd old?\n"))
        #expect(WebImageQuestion.words("my own words Is this real?") != WebImageQuestion.words("Is this real?"))
    }

    @Test func refusedBeforeTheClipboardAndTheBrowser() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let count = board.changeCount, url = try #require(ImageDestination.claude.chatURL), picture = try jpeg()
        for (data, question) in [(picture, " \n"), (Data(), "What is this?")] {
            await #expect(throws: Refused.self) {
                try await WebImageQuestion.prepare(jpeg: data, question: question, name: "Claude", url: url, from: getpid(), clipboard: board)
            }
        }
        await #expect(throws: Refused.self) { try await WebImageQuestion.prepare(jpeg: picture, question: "What is this?", site: .hansom, from: getpid()) }
        #expect(board.changeCount == count)
    }

    // MARK: an offline page in a browser of its own, only when asked: HANSOM_WEB_BROWSER=pid

    private static let browser = ProcessInfo.processInfo.environment["HANSOM_WEB_BROWSER"].flatMap { pid_t($0) }
    private static let front = ProcessInfo.processInfo.environment["HANSOM_WEB_FRONT"] == "1"

    /// A message box as the common editors make one. "draft", "login", "nofiles"; "shown" has the picture in it already.
    private static let html = #"""
    <!doctype html><meta charset=utf-8><title>Offline chat</title>
    <style>form{width:600px;margin-top:280px;padding:12px;border:1px solid}#c{min-height:24px}#c p{margin:0}.placeholder::before{content:"Ask anything";float:left;height:0}img{width:56px;height:56px}</style>
    <form><div id=t></div><div id=c contenteditable=true role=textbox aria-label=Message><p class=placeholder><br></p></div><button type=button>Add files</button></form>
    <script>
    const q = "QUERY", c = document.getElementById("c"), t = document.getElementById("t")
    // The title tells what came in, word for word, and whether anything was sent.
    const got = { text: [], files: 0, size: "", corners: "", sent: 0 }, tell = () => { document.title = JSON.stringify(got) }
    const look = async f => {
      const i = await createImageBitmap(f), v = document.createElement("canvas"), d = v.getContext("2d")
      v.width = i.width; v.height = i.height; d.drawImage(i, 0, 0)
      const at = (x, y) => [...d.getImageData(x, y, 1, 1).data].slice(0, 3).map(n => n > 127 ? 1 : 0).join("")
      got.files++; got.size = f.type + " " + i.width + "x" + i.height
      got.corners = [at(5, 5), at(i.width - 6, 5), at(5, i.height - 6), at(i.width - 6, i.height - 6)].join(" "); tell()
    }
    document.forms[0].addEventListener("submit", e => { e.preventDefault(); got.sent++; tell() })
    c.addEventListener("keydown", e => { if (e.key == "Enter") { e.preventDefault(); got.sent++; tell() } })
    const add = url => { t.innerHTML = '<img alt=""><button type=button aria-label="Remove file">x</button>'; t.firstChild.src = url }
    if (q == "draft") c.innerHTML = "<p>my own words</p>"
    if (q == "login") document.forms[0].innerHTML = "<input type=email autofocus><input type=password>"
    if (q == "shown") add("data:image/gif;base64,R0lGODlhAQABAAAAACH5BAEKAAEALAAAAAABAAEAAAICTAEAOw==")
    c.addEventListener("paste", e => {
      e.preventDefault()
      const f = e.clipboardData.files[0], text = e.clipboardData.getData("text/plain")
      if (f) { look(f); if (q != "nofiles") add(URL.createObjectURL(f)); return }
      got.text.push(encodeURIComponent(text)); tell()  // a title folds double spaces
      c.innerHTML = ""
      for (const line of text.split("\n")) { const p = document.createElement("p"); p.textContent = line; if (!line) p.append(document.createElement("br")); c.append(p) }
    })
    tell()
    c.focus()
    </script>
    """#

    private func page(_ query: String) throws -> URL {
        // A file for each: macOS can drop what follows a "?", and the temporary folder has two names.
        let folder = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let file = folder.appending(path: "hansom-offline-\(query).html")
        try Self.html.replacingOccurrences(of: "QUERY", with: query).write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    /// Reads only, in a hidden browser: nothing shows on screen.
    @Test(.enabled(if: browser != nil && !front)) func tellsAHintFromADraftAndFindsThePicture() async throws {
        let pid = try #require(Self.browser), app = try #require(NSRunningApplication(processIdentifier: pid)), program = try #require(app.bundleURL)
        try #require(app.isHidden, "start the browser hidden: open -g -j")
        let root = AXNode(pid: app.processIdentifier)
        _ = root.set("AXEnhancedUserInterface", kCFBooleanTrue)
        for (query, boxes, blank, pictures) in [("new", 1, true, 0), ("draft", 1, false, 0), ("shown", 1, true, 2), ("login", 0, false, 0)] {
            let url = try page(query), how = NSWorkspace.OpenConfiguration()
            (how.activates, how.hides) = (false, true)
            _ = try await NSWorkspace.shared.open([url], withApplicationAt: program, configuration: how)
            var shown: AXNode?
            for _ in 0..<40 where shown == nil {
                try await Task.sleep(for: .milliseconds(200))
                shown = root.allWindows.flatMap(WebImageQuestion.pages).first { ($0.attr(kAXURLAttribute) as? URL).map { WebImageQuestion.sameSite($0, url) } == true }
            }
            try #require(!app.isActive, "the browser came to the front")
            let tab = try #require(shown, "\(query) is not among \(root.allWindows.flatMap(WebImageQuestion.pages).map { $0.attr(kAXURLAttribute) as? URL })")
            let found = WebImageQuestion.boxes(in: tab)
            #expect(found.count == boxes, "\(query)")
            guard let box = found.first else { continue }
            #expect(WebImageQuestion.isBlank(box) == blank && WebImageQuestion.pictures(near: box, in: tab) == pictures, "\(query)")
        }
    }

    private struct Got: Decodable { var text: [String], files: Int, size: String, corners: String, sent: Int }

    /// Takes the screen and the clipboard for about a minute, and only an empty clipboard. Starts with the keyboard in a panel like the bar's.
    @Test(.enabled(if: browser != nil && front)) @MainActor func fillsThePageInFront() async throws {
        let browser = try #require(Self.browser), board = NSPasteboard.general, root = AXNode(pid: browser)
        try #require(board.types?.isEmpty != false, "the clipboard is in use")
        defer { board.clearContents() }
        UserDefaults.standard.register(defaults: ["everyApp": true])
        NSApplication.shared.setActivationPolicy(.accessory)
        let bar = NSPanel(contentRect: CGRect(x: 40, y: 40, width: 260, height: 60), styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        bar.isReleasedWhenClosed = false
        defer { bar.close() }
        let only = ProcessInfo.processInfo.environment["HANSOM_WEB_ONLY"]  // one page of the four
        let question = "What does this “chart” mean?\n\nCompare  2+2 & é", picture = try jpeg()
        for (query, ready, texts, files) in [("new", true, [question], 1), ("draft", false, [], 0), ("nofiles", false, [question], 1), ("login", false, [], 0)] where only == nil || only == query {
            bar.makeKeyAndOrderFront(nil)
            print(query, "bar has the keyboard:", bar.isKeyWindow)
            let url = try page(query)
            Keys.readLayout()
            let run = { try await WebImageQuestion.prepare(jpeg: picture, question: question, name: "the page", url: url, from: browser) }
            if ready { #expect(try await run() == "Check the picture and question in the page, then press Return to send.", "\(query)") } else {
                let error = await #expect(throws: Refused.self, "\(query)") { try await run() }
                print(query, error?.why ?? "")
            }
            try await Task.sleep(for: .milliseconds(500))
            // From the title of the window: Chrome lists its pages no longer, as the helper took that back.
            let title = try #require(root.node(kAXFocusedWindowAttribute)?.title, "\(query)"), end = try #require(title.lastIndex(of: "}"), "\(query) \(title)")
            let got = try JSONDecoder().decode(Got.self, from: Data(title[...end].utf8))
            #expect(got.text.map(\.removingPercentEncoding) == texts && got.files == files && got.sent == 0, "\(query) \(got)")
            print(query, got)
            if files == 1 { #expect(got.size == "image/png 60x40" && got.corners == "100 010 001 111", "\(query) \(got)") }
        }
    }
}
