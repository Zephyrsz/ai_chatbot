import AVFoundation

final class VoiceAudio {
    private var engine: AVAudioEngine?
    private let player = AVAudioPlayerNode()
    private let playbackFormat = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
    private var generation = 0
    private var tapInstalled = false
    private(set) var queued = 0

    func start(echoCancellation: Bool, frame: @escaping (Data, Double) -> Void) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: echoCancellation ? .voiceChat : .default,
                                options: [.defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true)
        let engine = AVAudioEngine()
        self.engine = engine
        do {
            try configure(engine, echoCancellation: echoCancellation, frame: frame)
        } catch {
            stop()
            throw error
        }
    }

    private func configure(_ engine: AVAudioEngine, echoCancellation: Bool,
                           frame: @escaping (Data, Double) -> Void) throws {
        let input = engine.inputNode
        if echoCancellation { try input.setVoiceProcessingEnabled(true) }
        guard input.inputFormat(forBus: 0).sampleRate > 0,
              input.inputFormat(forBus: 0).channelCount > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000,
                                         channels: 1, interleaved: true) else {
            throw VoiceError.message("麦克风音频格式不可用。")
        }
        let capture = PCMFramer(target: target, frame: frame)
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: playbackFormat)
        input.installTap(onBus: 0, bufferSize: 960, format: nil) { buffer, _ in
            capture.consume(buffer)
        }
        tapInstalled = true
        try engine.start()
        player.play()
    }

    func play(_ data: Data, completion: @escaping () -> Void) {
        let count = data.count / 2
        guard engine?.isRunning == true, count > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: playbackFormat, frameCapacity: AVAudioFrameCount(count)),
              let channel = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(count)
        data.withUnsafeBytes { samples in
            for index in 0..<count {
                let value = samples.loadUnaligned(fromByteOffset: index * 2, as: Int16.self)
                channel[index] = Float(Int16(littleEndian: value)) / 32768
            }
        }
        queued += 1
        let current = generation
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.generation == current else { return }
                self.queued -= 1
                completion()
            }
        }
    }

    func flush() {
        generation += 1
        queued = 0
        player.stop()
        if engine?.isRunning == true { player.play() }
    }

    func stop() {
        flush()
        guard let engine else { return }
        player.stop()
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        engine.stop()
        if player.engine != nil { engine.detach(player) }
        self.engine = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

private final class PCMFramer {
    private var converter: AVAudioConverter?
    let target: AVAudioFormat
    let frame: (Data, Double) -> Void
    var pending = Data()

    init(target: AVAudioFormat, frame: @escaping (Data, Double) -> Void) {
        self.target = target
        self.frame = frame
    }

    func consume(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0, buffer.format.sampleRate > 0 else { return }
        // The active route determines the actual format delivered by the tap.
        if converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: target)
        }
        guard let converter else { return }
        let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * 16_000 / buffer.format.sampleRate)) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
        var supplied = false
        let result = converter.convert(to: output, error: nil) { _, status in
            if supplied {
                status.pointee = .noDataNow
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        guard result != .error, let samples = output.int16ChannelData?[0] else { return }
        pending.append(Data(bytes: samples, count: Int(output.frameLength) * 2))
        while pending.count >= 640 {
            let chunk = Data(pending.prefix(640))
            pending.removeFirst(640)
            let level = chunk.withUnsafeBytes { samples in
                let sum = (0..<320).reduce(0.0) { sum, index in
                    let value = Double(samples.loadUnaligned(fromByteOffset: index * 2, as: Int16.self)) / 32768
                    return sum + value * value
                }
                return min(1, sqrt(sum / 320) * 6)
            }
            frame(chunk, level)
        }
    }
}
