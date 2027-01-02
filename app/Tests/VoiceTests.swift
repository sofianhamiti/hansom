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
    let manager = try await voice.load().value
    let samples = try #require(try sound.samples())
    #expect(try await Voice.text(samples, manager) == "Open the calculator.")
}

@Test func recordingStopsAtTheLimitAndIgnoresLateInput() throws {
    let sound = Voice.Sound()
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
    let second = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16000))
    second.frameLength = 16000
    second.floatChannelData![0].initialize(repeating: 0, count: 16000)
    for _ in 0..<121 { _ = sound.add(second) }
    #expect(sound.seconds == 120)

    let released = Voice.Sound()
    _ = released.add(second)
    released.stop()
    _ = released.add(second)
    #expect(released.seconds == 1)
    #expect(try released.samples()?.count == 24000)
}

@MainActor @Test(arguments: [true, false])
func releaseStopsTheDeviceDuringSetupOrStart(duringSetup: Bool) async {
    let voice = Voice(), sound = Voice.Sound()
    let started = DispatchSemaphore(value: 0), stopped = DispatchSemaphore(value: 0)
    voice.record(sound) { _ in "" }
    voice.startMicrophone(for: sound) {
        func release() { DispatchQueue.main.sync { voice.finish { _ in } } }
        if duringSetup { release() }
        return (start: {
            started.signal()
            if !duringSetup { release() }
        }, stop: { stopped.signal() })
    }
    let closed = await Task.detached { stopped.wait(timeout: .now() + 3) == .success }.value
    #expect(closed && sound.isStopped)
    #expect((started.wait(timeout: .now()) == .success) == !duringSetup)
}
