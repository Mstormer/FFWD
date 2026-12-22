import AppKit
import ScreenCaptureKit
// The Library panel's Subtitles page (File › Search Online Subtitles…) beside a parked, muted, paused player, against a
// stand-in OpenSubtitles server (no network, no real key). Pictures of the page; keys as a user
// would press them; the downloaded file turned on in the player.
//   subspagetest out-dir clip        run with CFFIXED_USER_HOME=<scratch>; the clip is copied there (the .srt is saved beside it)
guard let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"], !home.isEmpty else { print("subspagetest: run with CFFIXED_USER_HOME=<scratch folder>"); exit(2) }
NSApplication.shared.setActivationPolicy(.prohibited)
PlayerView.startMuted = true
Library.testFile = FileManager.default.temporaryDirectory.appendingPathComponent("libtest-\(getpid()).json")   // never the owner's
let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
let clip = URL(fileURLWithPath: home).appendingPathComponent("Night.Ferry.2019.1080p.mp4")
try? FileManager.default.removeItem(at: clip)
for f in (try? FileManager.default.contentsOfDirectory(atPath: home)) ?? [] where f.hasSuffix(".srt") { try? FileManager.default.removeItem(atPath: home + "/" + f) }
try! FileManager.default.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[2]), to: clip)
var failed = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok   " : "FAIL ", what); if !ok { failed += 1 } }
func all<T: NSView>(_ t: T.Type, in v: NSView) -> [T] { ((v as? T).map { [$0] } ?? []) + v.subviews.flatMap { all(t, in: $0) } }
func until(_ s: Double, _ f: () -> Bool) -> Bool { var w = 0.0; while !f() && w < s { spin(0.05); w += 0.05 }; return f() }

final class Stub: URLProtocol {
    static var seen: [URLRequest] = []
    override class func canInit(with r: URLRequest) -> Bool { true }
    override class func canonicalRequest(for r: URLRequest) -> URLRequest { r }
    override func startLoading() {
        var r = request
        if r.httpBody == nil, let st = r.httpBodyStream { st.open(); var d = Data(); var b = [UInt8](repeating: 0, count: 4096); while st.hasBytesAvailable { let n = st.read(&b, maxLength: 4096); if n <= 0 { break }; d.append(b, count: n) }; r.httpBody = d }
        Stub.seen.append(r)
        let path = request.url!.path, body: String
        if path.hasSuffix("/subtitles") {
            body = #"{"data":[{"attributes":{"language":"en","download_count":18342,"release":"Night.Ferry.2019.1080p.BluRay.x264-GROUP","files":[{"file_id":11}]}},{"attributes":{"language":"en","download_count":2210,"release":"Night.Ferry.2019.1080p.WEB-DL.DD5.1.H264","moviehash_match":true,"files":[{"file_id":22}]}},{"attributes":{"language":"en","download_count":904,"release":"Night Ferry (2019) 720p","hearing_impaired":true,"files":[{"file_id":33}]}}]}"#
        } else if path.hasSuffix("/download") { body = #"{"link":"https://dl.example/x.srt","remaining":3}"# }
        else { body = "1\n00:00:00,000 --> 00:00:09,000\nThe last ferry leaves at midnight\n" }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8)); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
let cfg = URLSessionConfiguration.ephemeral; cfg.protocolClasses = [Stub.self]
OpenSubtitles.session = URLSession(configuration: cfg)
OpenSubtitles.keyOverride = "KEY"
OpenSubtitles.language = "en"

var drawerWindow: NSWindow?
Library.drawerHook = { w in w.alphaValue = 0; w.ignoresMouseEvents = true; drawerWindow = w }
Library.windowHook = { w in w.alphaValue = 0; w.ignoresMouseEvents = true }
Library.alwaysFits = true
PlayerSize.width = 1100
UserDefaults.standard.set(false, forKey: "autoplayOnOpen")
let wc = PlayerWindowController(url: clip)
let win = wc.window!
let obs = adopt(win)
_ = until(20) { wc.view.backend != nil }
spin(1.0)
func shot(_ name: String) {
    spin(0.6)
    guard let d = drawerWindow, d.isVisible, let v = d.contentView else { print("no drawer for", name); return }
    v.layoutSubtreeIfNeeded()
    if let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) { v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent(name + ".png")); print("wrote", name) }
}
let lib = Library.shared
lib.move(to: .right, in: wc); lib.close(); spin(0.5)

// ⇧⌘D: the panel opens on the Subtitles page and searches
wc.view.searchOnline()
check(until(5) { lib.isOpen && lib.page == .subtitles }, "Search Online Subtitles opens the panel on its Subtitles page")
let tables = all(LibraryTable.self, in: lib.panel).filter { $0.tableColumns.first?.identifier.rawValue == "rel" }
let t = tables.first!
check(until(5) { t.numberOfRows == 3 }, "it searched at once and lists the three hits (\(t.numberOfRows))")
let q = Stub.seen.first { $0.url!.path.hasSuffix("/subtitles") }?.url?.query ?? ""
check(q.contains("query=night+ferry+2019+1080p") && q.contains("moviehash=") && q.contains("languages=en"), "with the words from the file name, its hash and the language (\(q))")
let title = all(NSTextField.self, in: lib.panel).first { $0.stringValue == "Subtitles" && !$0.isHidden }
check(title != nil, "the panel is titled Subtitles")
check(all(NSSearchField.self, in: lib.panel).filter { !$0.isHidden }.count == 1, "one search field shows (the Library's is hidden)")
shot("1-subtitles-right")
lib.move(to: .bottom, in: wc); spin(0.4); shot("1b-subtitles-bottom"); lib.move(to: .right, in: wc); spin(0.4)

// keys: ↓ from the field to the list, Return downloads and turns it on
let dw = lib.panel.window!
lib.focusSearch()
check(lib.typing, "the caret is in its search field")
func key(_ code: UInt16, _ ch: String) -> NSEvent { NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: dw.windowNumber, context: nil, characters: ch, charactersIgnoringModifiers: ch, isARepeat: false, keyCode: code)! }
_ = lib.panel.performKeyEquivalent(with: key(125, String(UnicodeScalar(NSDownArrowFunctionKey)!)))
check(dw.firstResponder === t && t.selectedRow == 0, "↓ goes to the first hit")
check(lib.page == .subtitles, "still on the Subtitles page")
_ = lib.panel.performKeyEquivalent(with: key(36, "\r"))
let srt = clip.deletingLastPathComponent().appendingPathComponent("Night.Ferry.2019.1080p.en.srt")
check(until(5) { FileManager.default.fileExists(atPath: srt.path) }, "Return downloads it beside the video as .en.srt")
check(until(3) { wc.view.captionChoiceForTest != nil }, "and the player turns it on")
check((Stub.seen.last { $0.url!.path.hasSuffix("/download") }?.httpBody).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["file_id"] as? Int == 22, "the exact match (first row) was the one downloaded")
check(lib.isOpen && lib.page == .subtitles, "the page stays open to try another")
shot("2-after-download")

// ⌘L: the Library; ⇧⌘D again: Subtitles, then closes
lib.toggle(); spin(0.4)
check(lib.isOpen && lib.page == .library && all(NSTextField.self, in: lib.panel).contains { $0.stringValue == "Library" && !$0.isHidden }, "⌘L turns the panel to the Library")
shot("3-library")
wc.view.searchOnline(); spin(0.4)
check(lib.page == .subtitles && t.numberOfRows == 3, "⇧⌘D turns it back, results kept for the same video")
wc.view.searchOnline(); spin(0.6)
check(!lib.isOpen, "⇧⌘D again closes it")
lib.toggle(); spin(0.4)
check(lib.isOpen && lib.page == .library, "⌘L after that opens the Library, not Subtitles")
lib.close(); spin(0.4)

_ = obs
try? FileManager.default.removeItem(at: clip); try? FileManager.default.removeItem(at: srt)
print(failed == 0 ? "ALL OK" : "\(failed) FAILED")
exit(failed == 0 ? 0 : 1)
