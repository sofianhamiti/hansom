import AVFoundation
import Testing
@testable import Hansom

/// Only where a copy of the speech model is: HANSOM_VOICE=its folder.
@Test(.enabled(if: ProcessInfo.processInfo.environment["HANSOM_VOICE"] != nil))
func speechBecomesText() async throws {
    let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HANSOM_VOICE"]!)
    let voice = Voice(home: folder), file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).aiff")
    #expect(voice.model == .ready && Voice(home: folder.appendingPathComponent("no")).model == .none)
    defer { try? FileManager.default.removeItem(at: file) }
    try Process.run(URL(fileURLWithPath: "/usr/bin/say"), arguments: ["-o", file.path, "Open the calculator."]).waitUntilExit()
    let audio = try AVAudioFile(forReading: file), sound = Voice.Sound()
    while audio.framePosition < audio.length {  // in pieces, as a microphone gives them
        let piece = try #require(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 2048))
        try audio.read(into: piece)
        _ = sound.add(piece)
    }
    let text = try await Voice.text(try #require(sound.samples()), voice.load().value)
    #expect(text == "Open the calculator.")
}
