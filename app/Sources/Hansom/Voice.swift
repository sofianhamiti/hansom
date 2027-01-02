import AVFoundation
import FluidAudio

/// Speaking instead of typing: Parakeet v3 on this Mac, downloaded once when
/// the user asks for it. What it hears is never kept and never leaves the Mac.
/// Main thread only.
class Voice: ObservableObject {
    enum Model: Equatable { case none, loading(Double), ready, problem(String) }

    /// How loud it is now, apart from the rest because it changes all the time.
    final class Level: ObservableObject { @Published var now: Float = 0 }

    @Published var model = Model.none
    @Published var listening = false
    /// The microphone is really on, a moment later.
    @Published var hears = false
    /// The microphone is off and its final words are being read.
    @Published var transcribing = false
    /// Why it cannot listen, for the bar.
    @Published var problem: String?
    var fix: Worker.Fix?
    /// The user said no to the microphone. Only System Settings can change that.
    @Published var refused = Voice.isRefused
    static var isRefused: Bool { [.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .audio)) }
    let level = Level()
    /// Two minutes are enough for a task.
    var full: () -> Void = {}

    private let home: URL
    private var folder: URL { home.appendingPathComponent("parakeet-tdt-0.6b-v3") }

    private let starting = DispatchQueue(label: "microphone", qos: .userInteractive)
    /// The startup queue owns the device, including its tap and teardown.
    private var stopMicrophone: (() -> Void)?
    private struct Recording {
        let sound: Sound
        let decode: ([Float]) async throws -> String

        // Resample away from the main thread, including at the two-minute limit.
        func text() async throws -> String {
            guard let samples = try sound.samples() else { return "" }
            try Task.checkCancellation()
            return try await decode(samples)
        }
    }
    private var recording: Recording?
    private var installing: Task<Void, Never>?, finalDecode: Task<Void, Never>?

    init(home: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Hansom/Voice")) {
        self.home = home
        if AsrModels.modelsExist(at: folder) { model = .ready }
    }

    // MARK: the model

    func install() {
        model = .loading(0)
        installing = Task { @MainActor in
            refused = await !AVCaptureDevice.requestAccess(for: .audio)  // now, not in the middle of the first sentence
            do {
                try await AsrModels.download(to: folder) { p in
                    DispatchQueue.main.async { if case .loading = self.model { self.model = .loading(min(p.fractionCompleted, 0.99)) } }
                }
                _ = try await self.load().value  // macOS prepares it once, which takes a while
                guard !Task.isCancelled else { return }
                self.model = .ready
            } catch {
                guard !Task.isCancelled else { return }
                self.model = .problem(AsrModels.modelsExist(at: folder) ? "Voice input was downloaded, but this Mac could not set it up. Try again." : "The download did not finish. Check your internet connection.")
            }
        }
    }

    func remove() {
        cancel()
        installing?.cancel()
        model = .none
        try? FileManager.default.removeItem(at: home)
    }

    func load() -> Task<AsrManager, Error> {
        Task { [folder] in
            let m = AsrManager()
            try await m.loadModels(try await AsrModels.load(from: folder))
            return m
        }
    }

    // MARK: listening

    func listen() {
        guard model == .ready, !listening else { return }
        (problem, fix) = (nil, nil)
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined: return AVCaptureDevice.requestAccess(for: .audio) { _ in }  // macOS asks; the next time it listens
        default: return (fix, problem) = (.allow("Microphone"), "Hansom is not allowed to use the microphone.")
        }
        let sound = Sound(), loaded = load()
        record(sound) { samples in
            let decoder = try await loaded.value
            try Task.checkCancellation()
            return try await Self.text(samples, decoder)
        }
        // The microphone takes a moment to start, and the bar must not wait for it.
        startMicrophone(for: sound) { [weak self] in
            let engine = AVAudioEngine()
            if let device = Self.chosen { try? engine.inputNode.auAudioUnit.setDeviceID(device) }
            let format = engine.inputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { return nil }
            engine.inputNode.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in
                let loud = sound.add(buffer)
                DispatchQueue.main.async {
                    guard let self, self.recording?.sound === sound, !self.transcribing else { return }
                    if !self.hears { self.hears = true }
                    self.level.now = loud
                    if sound.seconds >= 120 { self.full() }
                }
            }
            return (engine.start, {
                engine.inputNode.removeTap(onBus: 0)
                engine.stop()
            })
        }
        Task { @MainActor in
            if case .failure = await loaded.result, recording?.sound === sound, !transcribing {
                cancel()
                (fix, problem) = (.page(.voice), "Voice input stopped working. In Settings, remove it and download it again.")
            }
        }
    }

    func startMicrophone(for sound: Sound, prepare: @escaping () -> (start: () throws -> Void, stop: () -> Void)?) {
        starting.async { [self] in
            guard !sound.isStopped else { return }
            let failure: String
            if let device = prepare() {
                stopMicrophone = device.stop
                // Release can arrive while the driver is finding or configuring the device.
                guard !sound.isStopped else { return }
                do { return try device.start() } catch { failure = "The microphone did not start. Try again." }
            } else { failure = "No microphone was found. Connect one, then try again." }
            DispatchQueue.main.async { [self] in
                guard recording?.sound === sound, !transcribing else { return }
                cancel()
                problem = failure
            }
        }
    }

    /// Capture now. The decoder sees one complete recording when it ends.
    func record(_ sound: Sound, decode: @escaping ([Float]) async throws -> String) {
        recording = Recording(sound: sound, decode: decode)
        (problem, fix) = (nil, nil)
        listening = true
    }

    static var microphones: [AVCaptureDevice] { AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified).devices }

    /// The microphone of the settings, when it is connected.
    private static var chosen: AudioDeviceID? {
        guard let uid = UserDefaults.standard.stringArray(forKey: "microphone")?.first else { return nil }
        var name = uid as CFString, id = AudioDeviceID(0), size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var what = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let error = withUnsafeMutablePointer(to: &name) {
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &what, UInt32(MemoryLayout<CFString>.size), $0, &size, &id)
        }
        return error == noErr && id != 0 ? id : nil
    }

    /// Stop synchronously so a second release or Send can only update what the bar does with this result.
    @MainActor func finish(_ done: @escaping @MainActor (String) async -> Void) {
        guard let recording, !transcribing else { return }
        transcribing = true
        quiet()
        finalDecode = Task { @MainActor in
            guard self.recording?.sound === recording.sound else { return }
            let text: String
            do {
                text = try await recording.text()
            } catch {
                guard self.recording?.sound === recording.sound else { return }
                problem = "Hansom could not transcribe the recording. Try speaking again."
                text = ""
            }
            guard self.recording?.sound === recording.sound else { return }
            finalDecode = nil
            cancel()
            await done(text)
        }
    }

    func cancel() {
        finalDecode?.cancel()
        finalDecode = nil
        quiet()
        recording = nil
        transcribing = false
        listening = false
    }

    private func quiet() {
        if let sound = recording?.sound {
            sound.stop()
            starting.async { [self] in
                stopMicrophone?()
                stopMicrophone = nil
            }
        }
        level.now = 0
        if hears { hears = false }
    }

    static func text(_ samples: [Float], _ m: AsrManager) async throws -> String {
        var state = TdtDecoderState.make(decoderLayers: await m.decoderLayerCount)
        return try await m.transcribe(samples, decoderState: &state).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What the microphone gave so far.
    final class Sound: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [Float] = [], rate = 48000.0

        private var stopped = false
        var isStopped: Bool { lock.withLock { stopped } }
        func stop() { lock.withLock { stopped = true } }

        var seconds: Double { lock.withLock { Double(all.count) / rate } }

        /// Gives how loud it is, 0 to 1.
        func add(_ b: AVAudioPCMBuffer) -> Float {
            guard let from = b.floatChannelData?[0], b.frameLength > 0 else { return 0 }
            let new = Array(UnsafeBufferPointer(start: from, count: Int(b.frameLength)))
            lock.withLock {
                guard !stopped else { return }
                let remaining = max(0, Int(b.format.sampleRate * 120) - all.count)
                all.append(contentsOf: new.prefix(remaining))
                rate = b.format.sampleRate
            }
            let power = new.reduce(0) { $0 + $1 * $1 } / Float(new.count)
            return max(0, min(1, (10 * log10(power + 1e-9) + 50) / 40))  // from a quiet room to a loud voice
        }

        /// With a little silence after it: the last word needs that. Nil when it is too short for a word.
        func samples() throws -> [Float]? {
            let (now, hertz) = lock.withLock { (all, rate) }
            guard Double(now.count) > hertz * 0.3 else { return nil }
            return try AudioConverter(sampleRate: 16000).resample(now, from: hertz) + [Float](repeating: 0, count: 8000)
        }
    }
}
