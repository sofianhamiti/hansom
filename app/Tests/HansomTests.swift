import Carbon
import AppKit
import SwiftUI
import Testing
@testable import Hansom

// MARK: what the harness gets

@Test func picturesAndPointsGoBothWays() {
    let m = Mapping(area: CGRect(x: -100, y: 50, width: 1600, height: 1000), scale: 2)
    #expect((m.width, m.height) == (1280, 800))
    let p = m.toGlobal(640, 400)
    #expect(m.toPixel(p)! == (640, 400))
    #expect(m.toGlobal(5000, -3) == m.toGlobal(1279, 0))  // never outside the picture
    #expect(m.toPixel(CGPoint(x: -101, y: 60)) == nil)
    #expect(m.toPixels(CGRect(x: 1400, y: 950, width: 300, height: 300))! == (1200, 720, 79, 79))  // cut off at the edges
}

private func entry(_ role: String, _ title: String, x: Int = 0, y: Int, layer: String = "", enabled: Bool = true) -> Entry {
    Entry(element: Element(role: role, x: x, y: y, w: 10, h: 10, title: title, layer: layer, enabled: enabled),
          node: AXNode(pid: 0), seen: Snapshot(role: role, names: [title], frame: .zero, enabled: enabled))
}

@Test func openMenusComeFirstAndTheLimitCutsTheRest() {
    let behind = (0..<200).map { entry("AXButton", "b\($0)", y: $0 * 10) }
    let list = Reading.ordered(behind + [entry("AXStaticText", "text", y: 0), entry("AXMenuItem", "Delete", y: 900, layer: "menu"),
                                         entry("AXButton", "off", y: 0, enabled: false)])
    #expect(list.count == 150)
    #expect(list[0].element.title == "Delete")
    #expect(list.map(\.element.n) == Array(1...150))
    #expect(!list.contains { ["text", "off"].contains($0.element.title) })
    let few = Reading.ordered([entry("AXStaticText", "text", y: 0), entry("AXButton", "off", y: 0, enabled: false), entry("AXButton", "right", x: 50, y: 13), entry("AXButton", "left", y: 15)])
    #expect(few.map(\.element.title) == ["left", "right", "off", "text"])
}

@Test func anElementTellsOnlyWhatItHas() {
    var e = Element(role: "AXButton", x: 1, y: 2, w: 3, h: 4, title: "Buy")
    e.n = 7
    #expect(e.json as NSDictionary == ["n": 7, "role": "AXButton", "x": 1, "y": 2, "w": 3, "h": 4, "title": "Buy"])
    e.enabled = false
    #expect(e.json["enabled"] as? Bool == false)
}

@Test func offscreenWordsBecomeLines() {
    #expect(Offscreen.lines([(0, 50, "Price"), (100, 30, "£5"), (134, 20, "new"), (0, 40, "Next")]) == ["Price | £5 new", "Next"])
    let long = (0..<1000).map { (x: 0.0, w: 10.0, text: "line \($0)") }
    let o = Offscreen(above: long, below: long)
    #expect(o.above.last == "line 999" && o.below.first == "line 0" && o.above.count < 1000)
}

@Test func aMovedOrRenamedControlIsAnotherOne() {
    let a = Snapshot(role: "AXButton", names: ["OK"], frame: CGRect(x: 10, y: 10, width: 50, height: 20), enabled: true)
    var b = a
    b.frame.origin.x = 10.8
    b.enabled = false
    #expect(a.still(b))
    b.frame.origin.x = 12
    #expect(!a.still(b))
    #expect(a.still(b, alone: true))  // the only one with its name: the page moved it
    b = a
    b.names = ["Delete"]
    #expect(!a.still(b) && !a.still(b, alone: true))
}

@Test func aPictureChangesOnlyWhereItChanges() {
    var pixels = [UInt8](repeating: 100, count: 1280 * 800 * 4)
    let a = Grid(pixels, width: 1280, height: 800, bytesPerRow: 1280 * 4)
    for y in 400..<420 { for x in 600..<620 { pixels[(y * 1280 + x) * 4 + 1] = 200 } }
    let b = Grid(pixels, width: 1280, height: 800, bytesPerRow: 1280 * 4)
    #expect(!a.differs(from: a) && b.differs(from: a))
    #expect(b.differs(from: a, near: (640, 400), width: 1280, height: 800))
    #expect(!b.differs(from: a, near: (100, 100), width: 1280, height: 800))
}

@Test func passwordsAreCoveredInThePicture() throws {
    let map = Mapping(area: CGRect(x: 0, y: 0, width: 400, height: 200), scale: 1)
    let jpeg = Picture(gray: true, map: map).jpeg(hiding: [CGRect(x: 100, y: 20, width: 80, height: 30)])
    let image = try #require(NSBitmapImageRep(data: jpeg))
    #expect(image.colorAt(x: 140, y: 35)!.brightnessComponent < 0.1)
    #expect(image.colorAt(x: 140, y: 165)!.brightnessComponent > 0.7)  // not upside down
}

@Test func thePictureHoldsAllWindowsOfTheApp() {
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    #expect(Eyes.area([CGRect(x: 100, y: 100, width: 200, height: 100), CGRect(x: 250, y: 50, width: 100, height: 100)], in: screen) == CGRect(x: 92, y: 42, width: 266, height: 166))
    #expect(Eyes.area([CGRect(x: -500, y: 0, width: 400, height: 300)], in: screen) == nil)
}

// MARK: keys, typing, opening

@Test func keysFollowTheLayout() {
    // A French keyboard: "q" at code 0, "a" at 12, digits with Shift; the number pad has "1" at 83.
    let t = Keys.table { code, shift in [0: "q", 12: "a", 83: "1"][code] ?? (code == 18 ? (shift == 2 ? "1" : "&") : nil) }
    #expect(t["a"]?.code == 12 && t["q"]?.code == 0)
    #expect(t["1"]?.code == 18 && t["1"]?.flags == .maskShift)
    #expect(Keys.name("rightoption") == "option" && Keys.name("L") == "l" && Keys.name("nokey") == nil)
}

@Test func shortcutsOfTheMacAreNeverPressed() {
    for keys in [["control", "cmd", "q"], ["cmd", "option", "escape"], ["cmd", "space"], ["cmd", "tab"], ["cmd", "shift", "4"], ["cmd", "shift", "control", "3"], ["fn", "cmd", "space"]] {
        #expect(Keys.isSystem(keys))
    }
    for keys in [["cmd", "q"], ["cmd", "l"], ["shift", "tab"], ["cmd", "shift", "t"], ["cmd", "delete"]] { #expect(!Keys.isSystem(keys)) }
}

@Test func aFieldShowsTheTextInItsOwnWay() {
    #expect(Hands.shows("550000", before: "", now: "£550,000"))
    #expect(!Hands.shows("Seattle", before: "Seattle", now: "Seattle"))
    #expect(!Hands.shows("Seattle", before: "", now: "Sea"))
    #expect(Hands.shows("x", before: "", now: nil))
    #expect(Hands.shows("03", before: "3", now: "3", number: true) && !Hands.shows("2", before: "1", now: "12", number: true))
    #expect(Hands.lines(400) == -10 && Hands.lines(-10) == 1 && Hands.lines(5) == -1 && Hands.lines(0) == 0)
}

@Test func onlyPlainAddressesFoldersAndAppsOpen() throws {
    #expect(try Opener.find("https://example.com/a?b=c") == .link(URL(string: "https://example.com/a?b=c")!))
    #expect(try Opener.find("mailto:a@b.com?subject=Hi") == .link(URL(string: "mailto:a@b.com?subject=Hi")!))
    for bad in ["file:///etc/passwd", "javascript:alert(1)", "https://user:pw@example.com", "mailto:a@b.com?attach=/etc/passwd", "https://", "~/.Trash", "/etc/hosts", "no such app"] {
        #expect(throws: Refused.self) { try Opener.find(bad) }
    }
    #expect(try Opener.find("calculator") == .app(URL(fileURLWithPath: "/System/Applications/Calculator.app/")))
    guard case .folder(let folder) = try Opener.find("downloads") else { throw Refused("not a folder") }
    #expect(folder.path == NSHomeDirectory() + "/Downloads")
}

@Test func passwordAppsAreOffLimits() {
    for name in ["/System/Applications/Passwords", "/Applications/1Password 7", "/Applications/Bitwarden", "/System/Library/CoreServices/Applications/Keychain Access"] {
        #expect(Access.never(URL(fileURLWithPath: name + ".app")))
    }
    #expect(!Access.never(URL(fileURLWithPath: "/System/Applications/Calculator.app")))
}

@Test func onlyWhatTheUserAllowsIsUsed() throws {
    let name = "hansom.test.\(UUID())", store = try #require(UserDefaults(suiteName: name))
    defer { store.removePersistentDomain(forName: name) }
    let calculator = URL(fileURLWithPath: "/System/Applications/Calculator.app"), passwords = URL(fileURLWithPath: "/System/Applications/Passwords.app")
    let finder = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"), settings = Settings(store: store)
    #expect(!settings.access.allows(calculator) && settings.access.allows(finder))
    settings.access.every = true
    #expect(settings.access.allows(calculator) && !settings.access.allows(passwords))
    settings.access.set(Access.id(calculator), false)
    #expect(!Access(store).allows(calculator) && Access(store).allows(finder))
    // Each of the two ways keeps its own switches.
    settings.access.every = false
    #expect(!Access(store).allows(calculator) && Access(store).allows(finder))
    settings.access.set(Access.id(calculator), true)
    settings.access.set("com.apple.Passwords", true)
    #expect(Access(store).allows(calculator) && !Access(store).allows(passwords))
    settings.access.every = true
    #expect(!Access(store).allows(calculator))
    #expect(Access(store).names.contains("\"Finder\"") && !Access(store).names.contains("Calculator") && !Access(store).names.contains("Passwords"))
    let apps = Access.apps()
    #expect(["Finder", "Safari", "Calculator"].allSatisfy { name in apps.contains { $0.name == name } } && Set(apps.map(\.id)).count == apps.count)
    #expect(apps.first { $0.name == "Safari" }?.note != nil && apps.first { $0.name == "Terminal" }?.note != nil && apps.first { $0.name == "Calculator" }?.note == nil)
}

// MARK: the user takes over

@Test func whatCountsAsTheUsersHand() {
    var r = UserInput.Rule()
    func act(_ type: CGEventType, _ time: Double, key: Int64 = 0, flags: CGEventFlags = [], x: Double = 0) -> UserInput.Act? { r.act(type, key: key, flags: flags, to: CGPoint(x: x, y: 0), at: time) }
    #expect(act(.mouseMoved, 1) == nil && act(.mouseMoved, 1.1, x: 3) == nil && act(.mouseMoved, 1.2, x: 6) == .moved)
    #expect(act(.mouseMoved, 2) == nil)  // a bump
    #expect(act(.mouseMoved, 2.05, x: 2) == nil && act(.mouseMoved, 2.1) == nil && act(.mouseMoved, 2.15, x: 2) == nil)  // it trembles
    #expect((0..<9).map { act(.mouseMoved, 30 + Double($0) / 10, x: Double($0)) }.last == .moved)  // slow
    #expect(act(.mouseMoved, 40) == nil && act(.mouseMoved, 40.1) == nil)
    r.jumped()  // Hansom clicked elsewhere, and the pointer trembles on there
    #expect(act(.mouseMoved, 40.2, x: 400) == nil && act(.mouseMoved, 40.3, x: 401) == nil && act(.mouseMoved, 40.35, x: 400) == nil)
    #expect(act(.flagsChanged, 3) == nil)  // Karabiner: nothing changed
    #expect(act(.flagsChanged, 4, flags: .maskShift) == .acted)
    #expect(act(.keyDown, 4, key: 0) == .typed && act(.keyDown, 4, key: 9, flags: .maskCommand) == .typed && act(.keyDown, 4, key: 48, flags: .maskCommand) == .acted && act(.keyDown, 4, key: 48, flags: .maskControl) == .typed && act(.scrollWheel, 4) == .acted)
    #expect(act(.keyDown, 5, key: 53) == .escaped && act(.keyDown, 5.5, key: 53) == .escapedTwice)
    #expect(act(.leftMouseDown, 6) == .clicked)
}

@Test func stepsReadAsPlainWords() {
    func words(_ action: String, _ name: String? = nil, text: String? = nil, keys: [String] = []) -> String {
        var j = Job(ticket: 0, action: action, pid: 0, text: text)
        j.keys = keys
        return Worker.words(action, name, j)
    }
    #expect(words("press", "Search") == "Pressing “Search”" && words("click") == "Clicking")
    #expect(words("keys", keys: ["cmd", "f"]) == "Pressing Command+F")
    #expect(words("type", "Password", text: "my secret") == "Typing")
    #expect(words("open", text: "https://www.example.com/x") == "Opening www.example.com" && words("open", text: "Safari") == "Opening Safari")
}

// MARK: the harness and the bar

@MainActor private func wait(_ met: () -> Bool) async throws {
    for _ in 0..<300 where !met() { try await Task.sleep(for: .milliseconds(10)) }
    #expect(met())
}

/// A stand-in harness: messages cross the pipe whole, a stop drops what was sent before it, and its end is noticed.
@MainActor @Test func theHarnessStopsAndStartsAgain() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let script = folder.appendingPathComponent("harness.py")
    try """
    #!/usr/bin/python3
    import sys, json
    for line in sys.stdin.buffer:
        m = json.loads(line)
        if m["type"] == "frame": print(json.dumps({"type": "say", "text": "got %d" % len(sys.stdin.buffer.read(m["bytes"]))}), flush=True)
        if m["type"] == "stop": print(json.dumps({"type": "say", "text": "late"}) + chr(10) + json.dumps({"type": "stopped"}), flush=True)
        if m["type"] == "die": sys.exit()
    """.write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    setenv("HANSOM_HARNESS", script.path, 1)
    defer {
        unsetenv("HANSOM_HARNESS")
        try? FileManager.default.removeItem(at: folder)
    }
    let worker = Worker(setup: Setup(), harness: Harness(logs: folder)), harness = worker.harness
    var lines: [String] = []
    harness.trace = { lines.append($0) }
    try harness.start()
    worker.phase = .working
    harness.send(["type": "frame", "bytes": 300_000], bytes: Data(repeating: 10, count: 300_000))
    try await wait { worker.doing == "got 300000" }
    worker.pause(moved: true)
    #expect(worker.phase == .paused(goesOn: 3))
    try await wait { lines.last == #"< {"type": "stopped"}"# }
    #expect(worker.doing == "got 300000")  // "late" was from before the stop
    harness.send(["type": "die"])
    try await wait { !harness.running && !worker.busy }
    guard case .problem = worker.phase else { throw Refused("no problem shown") }
    try harness.start()
    worker.phase = .working
    harness.got(["type": "end", "ok": true, "text": "42"])
    #expect(worker.phase == .answer("42"))
    harness.stop()
}

@Test func answersKeepTheirLinks() {
    let a = Answer.styled("# Found\n- **one** at [here](https://example.com)\n- two")
    #expect(a.string == "Found\n•  one at here\n•  two")
    #expect(a.attribute(.link, at: 17, effectiveRange: nil) as? URL == URL(string: "https://example.com"))
    let links = Answer.Links(), v = NSTextView()
    #expect(!links.textView(v, clickedOnLink: URL(string: "https://example.com")!, at: 0))  // left to macOS, which opens it
    #expect(links.textView(v, clickedOnLink: URL(string: "file:///etc/passwd")!, at: 0))
}

@Test func newVoiceShortcutSharesOpenAndKeepsEarlierChoices() throws {
    let name = "hansom.shortcuts.\(UUID())"
    let store = try #require(UserDefaults(suiteName: name))
    defer { store.removePersistentDomain(forName: name) }
    let fresh = Settings(store: store)
    #expect(fresh.shortcut != nil && fresh.talk == fresh.shortcut)
    #expect(Settings(store: store).talk == fresh.talk)
    fresh.talk = nil
    #expect(Settings(store: store).talk == nil)
    store.removeObject(forKey: "talk")
    #expect(Settings(store: store).talk == Shortcut(key: kVK_RightOption, modifiers: 0))
}

@Test func settingsAreKeptAndTheKeyIsNotAmongThem() throws {
    let name = "hansom.test.\(UUID())", store = try #require(UserDefaults(suiteName: name))
    let host = "https://\(UUID()).example/v1"
    let a = Settings(store: store)
    defer {
        a.setKey("", for: host)
        store.removePersistentDomain(forName: name)
    }
    #expect(a.forHarness["model"] as? String == "us.openai.gpt-6.1-sol" && a.forHarness["address"] as? String == "" && a.shortcut?.text == "⌥ Space" && a.appearance == nil)
    a.works = true
    (a.provider, a.otherAddress, a.model, a.sites, a.shortcut, a.look) = (.other, host, "some-model", ["chatgpt", "google"], nil, "dark")
    #expect(!a.works)
    a.setKey(" secret-key ", for: host)
    let b = Settings(store: store)
    #expect(b.key == "secret-key" && b.model == "some-model" && b.sites == ["chatgpt", "google"] && b.appearance?.name == .darkAqua && b.shortcut == nil)
    #expect(!store.persistentDomain(forName: name)!.description.contains("secret-key"))
    var told: [String] = []
    a.changed = { if a.forHarness["address"] as? String != host { told.append(a.forHarness["key"] as? String ?? "") } }
    a.otherAddress = "https://elsewhere.example/v1"
    #expect(told == [""])  // never the old key with a new address
    a.changed = {}
    #expect(a.key.isEmpty)  // a key is for one address only
    a.otherAddress = host
}

@Test func onlyLogsThatAreTooOldGo() throws {
    let fm = FileManager.default, folder = fm.temporaryDirectory.appendingPathComponent("hansom-\(UUID())"), runs = folder.appendingPathComponent("runs")
    try fm.createDirectory(at: runs, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: folder) }
    for (name, days) in [("new.jsonl", 29.0), ("old.jsonl", 31.0), ("other.txt", 99.0)] {
        fm.createFile(atPath: runs.appendingPathComponent(name).path, contents: nil, attributes: [.modificationDate: Date() - days * 86400])
    }
    func old(_ days: Int) -> [String] { Harness.old(days, in: folder).map(\.lastPathComponent).sorted() }
    #expect(old(30) == ["old.jsonl"] && old(0) == ["new.jsonl", "old.jsonl"] && old(-1).isEmpty)
    let name = "hansom.test.\(UUID())", store = try #require(UserDefaults(suiteName: name))
    defer { store.removePersistentDomain(forName: name) }
    #expect(Harness.keep(store) == 30)
    store.set(-1, forKey: "keep logs")
    #expect(Settings(store: store).keepLogs == -1)
}

@Test func onlyShortcutsThatAreFreeAreTaken() {
    #expect(Shortcut(key: 0, modifiers: cmdKey).problem != nil)
    #expect(Shortcut(key: kVK_Space, modifiers: optionKey).problem == nil)
    #expect(Shortcut(key: kVK_RightOption, modifiers: 0).problem == nil && Shortcut(key: kVK_Option, modifiers: 0).problem != nil)
}

@Test func theModelFollowsTheRegion() throws {
    let name = "hansom.test.\(UUID())", store = try #require(UserDefaults(suiteName: name))
    defer { store.removePersistentDomain(forName: name) }
    let a = Settings(store: store)
    a.region = "eu-west-2"
    #expect(a.model == "global.openai.gpt-6.1-sol" && Settings(store: store).model == a.model)
    a.region = "us-west-2"
    #expect(a.model == "us.openai.gpt-6.1-sol")
    a.model = "my-own"
    a.region = "eu-west-2"
    #expect(a.model == "my-own")
}

@Test func awsProfilesAreReadByName() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try "[default]\nregion = x\n[profile work]\nsso_start_url = y\n[sso-session z]\nsso_region = x\n[profile a b]\n[profile hansom]\nlogin_session = y\n".write(to: folder.appendingPathComponent("config"), atomically: true, encoding: .utf8)
    try "[work]\n[old]\naws_access_key_id = x\n".write(to: folder.appendingPathComponent("credentials"), atomically: true, encoding: .utf8)
    #expect(Settings.profiles(folder) == ["": [], "a b": [], "work": ["sso", "login"], "hansom": ["login"], "old": []])
}

@Test func onlyBrowsersAreBrowsers() {
    #expect(Settings.browsers().contains { $0.id == "com.apple.Safari" })
    #expect(!Opener.isBrowser(URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")))
}

@Test func onlyWindowsThatShowAreRead() {
    let screens = [CGRect(x: 0, y: 0, width: 1700, height: 1000), CGRect(x: 1700, y: 0, width: 1000, height: 1000)], front = CGRect(x: 0, y: 30, width: 1700, height: 970)
    let off = CGRect(x: -1107, y: 40, width: 1708, height: 900), aside = CGRect(x: 1600, y: 40, width: 500, height: 500)
    #expect(Reading.seen([front, off, aside, nil, CGRect(x: 1650, y: 50, width: 100, height: 100)], on: screens) == [true, false, true, true, false])
    #expect(Reading.seen([off, front], on: screens) == [true, true])
}

@Test func textInPieces() {
    let text = "Dear Ann, thank you for the kind words  and the pictures from the lake house. 🏡 See you at 8.\n\nRui  "
    let all = Hands.pieces(text, of: 20)
    #expect(String(decoding: all.joined(), as: UTF16.self) == text)
    #expect(all.allSatisfy { $0.count <= 20 && $0.first != 32 })
    #expect(Hands.pieces("\nmilk", of: 20).map { String(decoding: $0, as: UTF16.self) } == ["\n", "milk"])
    #expect(Hands.pieces("2027", of: 1).count == 4)
    #expect(Hands.pieces("total" + String(repeating: " ", count: 45) + "12", of: 20).count == 4)  // a wide gap goes in few pieces
}

@Test func filesThatCanRunAreNotOpened() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    func made(_ name: String, runs: Bool = false) throws -> URL {
        let f = folder.appendingPathComponent(name)
        try Data("echo".utf8).write(to: f)
        if runs { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.path) }
        return f
    }
    let script = try made("a.command", runs: true), link = folder.appendingPathComponent("looks harmless.txt")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: script)
    for f in try [script, link, made("b.SH"), made("c.terminal"), made("d.pkg"), made("e.fileloc"), made("plain", runs: true)] { #expect(throws: Refused.self) { try Opener.mayOpen(f, named: "") } }
    #expect(throws: Refused.self) { try Opener.mayOpen(nil, named: "g.command") }
    for f in try [made("h.txt"), made("i.pdf", runs: true), made("j.zip"), folder] { try Opener.mayOpen(f, named: "") }
    try Opener.mayOpen(nil, named: "something without a name")
    #expect(throws: Refused.self) { try Opener.mayOpen(made("k.txt", runs: true), named: "", strict: true) }
    let app = folder.appendingPathComponent("Bill.app")  // whatever it says it is
    try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
    try Data("<plist><dict><key>CFBundleIdentifier</key><string>com.apple.finder</string></dict></plist>".utf8).write(to: app.appendingPathComponent("Contents/Info.plist"))
    #expect(throws: Refused.self) { try Opener.mayOpen(app, named: "") }
    for name in ["setup.pkg", "run (1).command", "Open run(1).SH"] { #expect(Hands.opensProgram(name), "\(name)") }
    for name in ["", "bill.pdf", "deploy.sh.txt", "deploy.sh is broken", "Show run.command in Finder", "59 B • Done"] { #expect(!Hands.opensProgram(name), "\(name)") }
    #expect(Opener.namesTerminal("Terminal (default)") && !Opener.namesTerminal("TextEdit"))
}

@Test func keepNothingIsOnOnlyForNewUsers() throws {
    let name = "hansom.test.\(UUID())", store = try #require(UserDefaults(suiteName: name)), old = try #require(UserDefaults(suiteName: name + "2")), chose = try #require(UserDefaults(suiteName: name + "3"))
    defer { [name, name + "2", name + "3"].forEach { UserDefaults.standard.removePersistentDomain(forName: $0) } }
    let new = Settings(store: store)
    #expect(new.keepsNothing)
    new.pick(.anthropic)
    #expect(new.missing == "Paste your API key first.")
    new.pick(.other)
    #expect(new.missing == "Add the address first.")
    store.set(new.connection, forKey: "works")
    #expect(Settings(store: store).keepsNothing)
    old.set("a connection", forKey: "works")
    #expect(!Settings(store: old).keepsNothing)
    chose.set("OpenRouter", forKey: "provider")  // in an older version, and never connected
    #expect(!Settings(store: chose).keepsNothing)
}

private func logs(_ names: String...) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hansom.test.\(UUID())")
    try FileManager.default.createDirectory(at: folder.appendingPathComponent("runs"), withIntermediateDirectories: true)
    for name in names { try Data().write(to: folder.appendingPathComponent("runs/\(name)")) }
    return folder
}

@MainActor @Test func usageKeepsVotesAndGoesWithTheLogs() throws {
    let folder = try logs("old", "new"), usage = Usage(folder), settings = Settings(store: UserDefaults(suiteName: "hansom.test.\(UUID())")!)
    func task(_ log: String) throws -> Usage.Task {
        try #require(Usage.Task(at: Date(), settings: settings).with(["text": "Compare flats", "tokens": [1000, 50, 400, 0], "steps": 10, "sites": ["a.example", "b.example"], "log": log]))
    }
    var new = try task("new"), old = try task("old")
    #expect(Usage.Task(at: Date(), settings: settings).with([:]) == nil)  // the harness never saw it
    (old.took, new.took, new.end, new.at) = (30, 30, .finished, Date() + 1)
    #expect(new.saved == 100 && old.saved == -30)
    [old, new].forEach(usage.add)
    new.good = false
    usage.add(new)
    #expect(usage.all().map(\.good) == [false, nil] && usage.all()[0].saved == -30)
    let model = UsageView.Model(usage)
    (model.span, model.search) = (.week, "another request")
    model.load(new)
    #expect(model.span == .week && model.search.isEmpty && model.open == "all\(new.id)")
    old.at = Date() - 40 * 86_400
    usage.add(old)
    model.load(old)
    #expect(model.span == .all && model.open == "all\(old.id)")
    try FileManager.default.removeItem(at: folder.appendingPathComponent("runs/old"))
    #expect(usage.all().map(\.id) == [new.id])
    usage.add(old)  // a vote or a late reply does not bring it back
    let damaged = try FileHandle(forWritingTo: usage.file)
    try damaged.seekToEnd()
    try damaged.write(contentsOf: Data("{\"text\": \"half a li\n".utf8))
    usage.clean()
    #expect(try String(contentsOf: usage.file, encoding: .utf8).split(separator: "\n").count == 1)
    #expect(try FileManager.default.attributesOfItem(atPath: usage.file.path)[.posixPermissions] as? Int == 0o600)
    try FileManager.default.removeItem(at: folder.appendingPathComponent("runs/new"))
    usage.clean()
    #expect(!FileManager.default.fileExists(atPath: usage.file.path))
}

@Test func theModelsWeOfferHaveAPrice() throws {
    let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../Resources/prices.json")
    let prices = try JSONDecoder().decode([String: [String: [Double]]].self, from: Data(contentsOf: file))
    for (provider, name) in [(Settings.Provider.bedrock, "amazon-bedrock"), (.openai, "openai"), (.anthropic, "anthropic"), (.openrouter, "openrouter")] {
        for model in Settings.offers(provider) { #expect(prices[name]?[model]?.count == 4, "\(model)") }
    }
}

@MainActor @Test func aStoppedTaskGetsItsOwnNumbers() throws {
    let folder = try logs("log"), settings = Settings(store: UserDefaults(suiteName: "hansom.test.\(UUID())")!)
    let worker = Worker(setup: Setup(settings: settings), harness: Harness(logs: folder))
    func used(_ text: String) -> [String: Any] { ["type": "stopped", "used": ["text": text, "tokens": [1, 1, 0, 0], "log": "log"] as [String: Any]] }
    worker.late = [(Usage.Task(at: Date() - 2, settings: settings), 1), (Usage.Task(at: Date() - 1, settings: settings), 2)]  // two quick stops, before the harness answered one
    worker.harness.got(used("first"))
    worker.harness.got(used("second"))
    #expect(Usage(folder).all().map(\.text) == ["second", "first"] && worker.late.isEmpty)
    worker.record = Usage.Task(at: Date(), settings: settings)
    worker.harness.got(used("third"))
    worker.ask("Something else", in: .current)  // to another provider: what was under way is kept, as stopped
    #expect(Usage(folder).all().first?.text == "third" && worker.record == nil)
}
