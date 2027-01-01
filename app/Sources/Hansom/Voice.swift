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
    /// The words so far.
    @Published var heard = ""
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

    private var engine: AVAudioEngine?
    private let starting = DispatchQueue(label: "microphone", qos: .userInteractive)
    private var sound: Sound?
    private var installing: Task<Void, Never>?, loop: Task<Void, Never>?
    /// Only while it listens: it takes 0.2 s to load.
    private var loaded: Task<AsrManager, Error>?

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
        let sound = Sound()
        (self.sound, loaded, heard, listening) = (sound, load(), "", true)
        // The microphone takes a moment to start, and the bar must not wait for it.
        starting.async { [weak self] in
            let engine = AVAudioEngine()
            var failed: String?
            if let device = Self.chosen { try? engine.inputNode.auAudioUnit.setDeviceID(device) }
            let format = engine.inputNode.outputFormat(forBus: 0)
            if format.sampleRate > 0, format.channelCount > 0 {
                engine.inputNode.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in
                    let loud = sound.add(buffer)
                    DispatchQueue.main.async { if self?.engine === engine { self?.level.now = loud } }
                }
                do { try engine.start() } catch { failed = "The microphone did not start. Try again." }
            } else { failed = "No microphone was found. Connect one, then try again." }
            DispatchQueue.main.async {
                guard let self, self.sound === sound, self.loop != nil, failed == nil else {  // it was called off meanwhile
                    engine.stop()
                    if let self, let failed, self.sound === sound {
                        self.cancel()
                        self.problem = failed
                    }
                    return
                }
                (self.engine, self.hears) = (engine, true)
            }
        }
        loop = Task { @MainActor [weak self] in
            while !Task.isCancelled, let self, self.listening {
                if let text = await self.read(sound), !Task.isCancelled { self.heard = text }
                if case .failure = await self.loaded?.result, self.sound === sound {
                    self.cancel()
                    (self.fix, self.problem) = (.page(.voice), "Voice input stopped working. In Settings, remove it and download it again.")
                }
                if sound.seconds > 120 { self.full() }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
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

    /// The whole of it as text; nil when it was called off meanwhile.
    @MainActor func finish() async -> String? {
        guard let sound else { return nil }
        quiet()
        let text = await read(sound) ?? heard
        guard self.sound === sound else { return nil }
        cancel()
        return text
    }

    func cancel() {
        quiet()
        (sound, loaded, heard, listening) = (nil, nil, "", false)
    }

    /// The microphone goes off at once.
    private func quiet() {
        loop?.cancel()
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        (engine, loop, level.now) = (nil, nil, 0)
        if hears { hears = false }
    }

    @MainActor private func read(_ sound: Sound) async -> String? {
        guard let m = try? await loaded?.value, let samples = sound.samples() else { return nil }
        return try? await Self.text(samples, m)
    }

    static func text(_ samples: [Float], _ m: AsrManager) async throws -> String {
        var state = TdtDecoderState.make(decoderLayers: await m.decoderLayerCount)
        return try await m.transcribe(samples, decoderState: &state).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What the microphone gave so far.
    final class Sound: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [Float] = [], rate = 48000.0

        var seconds: Double { lock.withLock { Double(all.count) / rate } }

        /// Gives how loud it is, 0 to 1.
        func add(_ b: AVAudioPCMBuffer) -> Float {
            guard let from = b.floatChannelData?[0], b.frameLength > 0 else { return 0 }
            let new = Array(UnsafeBufferPointer(start: from, count: Int(b.frameLength)))
            lock.withLock {
                all.append(contentsOf: new)
                rate = b.format.sampleRate
            }
            let power = new.reduce(0) { $0 + $1 * $1 } / Float(new.count)
            return max(0, min(1, (10 * log10(power + 1e-9) + 50) / 40))  // from a quiet room to a loud voice
        }

        /// With a little silence after it: the last word needs that. Nil when it is too short for a word.
        func samples() -> [Float]? {
            let (now, hertz) = lock.withLock { (all, rate) }
            guard Double(now.count) > hertz * 0.3 else { return nil }
            return (try? AudioConverter(sampleRate: 16000).resample(now, from: hertz)).map { $0 + [Float](repeating: 0, count: 8000) }
        }
    }
}
