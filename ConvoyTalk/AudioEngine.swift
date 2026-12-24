import AVFoundation

/// Microphone capture, playback of other people's voices, and beeps.
///
/// The microphone runs the whole time you're in the group (that, plus the
/// "call", is what keeps iOS from freezing the app when the phone is locked).
/// Audio is only sent while you're holding the talk button.
final class AudioEngine {
    static let sampleRate: Double = 16_000
    /// 20 ms of audio per packet.
    static let frameSamples = 320

    enum Beep { case talkStart, talkEnd, someoneStarted, someoneStopped }

    /// Called on the audio thread with one encoded 20 ms frame while transmitting.
    var onFrame: (@Sendable (Data, UInt32) -> Void)?
    /// Called on the main thread when the engine had to restart or failed.
    var onError: (@Sendable (String) -> Void)?

    private let engine = AVAudioEngine()
    private let wireFormat = AVAudioFormat(commonFormat: .pcmFormatInt16,
                                           sampleRate: AudioEngine.sampleRate,
                                           channels: 1, interleaved: true)!
    private let playFormat = AVAudioFormat(standardFormatWithSampleRate: AudioEngine.sampleRate,
                                           channels: 1)!
    private var players: [AVAudioPlayerNode] = []
    private let beepPlayer = AVAudioPlayerNode()
    private var converter: AVAudioConverter?

    private let lock = NSLock()
    private var transmitting = false
    private var pending: [Int16] = []
    private var seq: UInt32 = 0
    private var playerForPeer: [UUID: Int] = [:]
    private var lastFrameAt: [UUID: Date] = [:]
    private var prebuffer: [UUID: [AVAudioPCMBuffer]] = [:]
    private var observers: [NSObjectProtocol] = []

    private(set) var isRunning = false

    /// Frames to hold at the start of each burst so small network delays don't cause gaps.
    private let prebufferFrames = 3

    init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange,
                                            object: engine, queue: .main) { [weak self] _ in
            self?.restartAfterChange()
        })
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification,
                                            object: nil, queue: .main) { [weak self] note in
            guard let self,
                  let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw),
                  type == .ended, self.isRunning else { return }
            self.restartAfterChange()
        })
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    /// Sets up the audio session for two-way voice. Works with truck Bluetooth and CarPlay.
    static func configureSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .voiceChat,
                                options: [.allowBluetooth, .defaultToSpeaker])
        try? session.setPreferredIOBufferDuration(0.02)
    }

    func start() throws {
        guard !isRunning else { return }
        let input = engine.inputNode
        // Echo cancellation and noise suppression, so the truck speaker doesn't feed back.
        try? input.setVoiceProcessingEnabled(true)

        if players.isEmpty {
            for _ in 0..<3 {
                let player = AVAudioPlayerNode()
                engine.attach(player)
                engine.connect(player, to: engine.mainMixerNode, format: playFormat)
                players.append(player)
            }
            engine.attach(beepPlayer)
            engine.connect(beepPlayer, to: engine.mainMixerNode, format: playFormat)
        }

        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw NSError(domain: "ConvoyTalk", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "The microphone isn't available. Check Settings > Convoy Talk > Microphone."
            ])
        }
        converter = AVAudioConverter(from: inputFormat, to: wireFormat)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            self?.handleInput(buffer)
        }

        engine.prepare()
        try engine.start()
        players.forEach { $0.play() }
        beepPlayer.play()
        isRunning = true
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        engine.inputNode.removeTap(onBus: 0)
        players.forEach { $0.stop() }
        beepPlayer.stop()
        engine.stop()
        lock.lock()
        transmitting = false
        pending.removeAll()
        prebuffer.removeAll()
        lastFrameAt.removeAll()
        playerForPeer.removeAll()
        lock.unlock()
    }

    func setTransmitting(_ on: Bool) {
        lock.lock()
        if on && !transmitting {
            pending.removeAll()
            converter?.reset()
        }
        transmitting = on
        lock.unlock()
    }

    // MARK: - Sending

    private func handleInput(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let sending = transmitting
        lock.unlock()
        guard sending, let converter else { return }

        let ratio = wireFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: wireFormat, frameCapacity: capacity) else { return }

        var fed = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if fed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            fed = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, let channel = output.int16ChannelData else { return }

        let count = Int(output.frameLength)
        var frames: [(Data, UInt32)] = []
        lock.lock()
        pending.append(contentsOf: UnsafeBufferPointer(start: channel[0], count: count))
        while pending.count >= Self.frameSamples {
            let frame = Array(pending[0..<Self.frameSamples])
            pending.removeFirst(Self.frameSamples)
            let data = frame.withUnsafeBufferPointer { Data(buffer: $0) }
            seq &+= 1
            frames.append((data, seq))
        }
        lock.unlock()
        for (data, number) in frames { onFrame?(data, number) }
    }

    // MARK: - Receiving

    /// Plays 20 ms of someone's voice. Safe to call from any thread.
    func play(from peer: UUID, pcm: Data) {
        guard isRunning else { return }
        let count = pcm.count / 2
        guard count > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: playFormat, frameCapacity: AVAudioFrameCount(count)),
              let destination = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(count)
        pcm.withUnsafeBytes { raw in
            for i in 0..<count {
                let sample = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))
                destination[i] = Float(sample) / 32768
            }
        }

        let now = Date()
        var toSchedule: [AVAudioPCMBuffer] = []
        lock.lock()
        let startsBurst = lastFrameAt[peer].map { now.timeIntervalSince($0) > 0.3 } ?? true
        lastFrameAt[peer] = now
        let index: Int
        if let existing = playerForPeer[peer] {
            index = existing
        } else {
            index = playerForPeer.count % players.count
            playerForPeer[peer] = index
        }
        if startsBurst {
            prebuffer[peer] = [buffer]
        } else if var held = prebuffer[peer] {
            held.append(buffer)
            if held.count >= prebufferFrames {
                toSchedule = held
                prebuffer[peer] = nil
            } else {
                prebuffer[peer] = held
            }
        } else {
            toSchedule = [buffer]
        }
        lock.unlock()

        guard index < players.count else { return }
        for item in toSchedule { players[index].scheduleBuffer(item, completionHandler: nil) }
    }

    /// Plays any very short burst that never filled the prebuffer. Call about once a second.
    func flushStale() {
        guard isRunning else { return }
        let now = Date()
        var flush: [(Int, [AVAudioPCMBuffer])] = []
        lock.lock()
        for (peer, held) in prebuffer {
            if let last = lastFrameAt[peer], now.timeIntervalSince(last) > 0.15,
               let index = playerForPeer[peer] {
                flush.append((index, held))
                prebuffer[peer] = nil
            }
        }
        lock.unlock()
        for (index, held) in flush where index < players.count {
            held.forEach { players[index].scheduleBuffer($0, completionHandler: nil) }
        }
    }

    // MARK: - Beeps

    func playBeep(_ beep: Beep) {
        guard isRunning else { return }
        let tones: [(Double, Double)]
        switch beep {
        case .talkStart: tones = [(880, 0.05)]
        case .talkEnd: tones = [(660, 0.05)]
        case .someoneStarted: tones = [(1200, 0.06)]
        case .someoneStopped: tones = [(1000, 0.05), (700, 0.07)]
        }
        for (frequency, duration) in tones {
            if let buffer = tone(frequency: frequency, duration: duration) {
                beepPlayer.scheduleBuffer(buffer, completionHandler: nil)
            }
        }
    }

    private func tone(frequency: Double, duration: Double) -> AVAudioPCMBuffer? {
        let count = AVAudioFrameCount(Self.sampleRate * duration)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: playFormat, frameCapacity: count),
              let samples = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = count
        let fade = 80.0
        for i in 0..<Int(count) {
            let t = Double(i) / Self.sampleRate
            let envelope = min(1, Double(i) / fade, Double(Int(count) - i) / fade)
            samples[i] = Float(sin(2 * .pi * frequency * t) * 0.25 * envelope)
        }
        return buffer
    }

    // MARK: - Recovery

    private func restartAfterChange() {
        guard isRunning else { return }
        stop()
        do {
            try start()
        } catch {
            onError?("Audio stopped: \(error.localizedDescription)")
        }
    }
}
