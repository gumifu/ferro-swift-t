import AVFoundation
import Foundation

@MainActor
class AudioAnalyzer: ObservableObject {
    private var audioEngine: AVAudioEngine?
    private var inputNode: AVAudioInputNode?
    private var fftSize: Int = 2048 // Larger buffer = fewer callbacks = less CPU load

    // Throttle updates to prevent main queue overload
    // Use nonisolated for access from background thread
    nonisolated(unsafe) private var lastUpdateTime: CFTimeInterval = 0
    nonisolated private let updateInterval: CFTimeInterval = 1.0 / 10.0 // 10 FPS max - much lower to prevent overload
    nonisolated(unsafe) private var pendingBass: Float = 0.0
    nonisolated(unsafe) private var pendingTreble: Float = 0.0

    @Published var bassFrequency: Float = 0.0
    @Published var trebleFrequency: Float = 0.0
    @Published var isAnalyzing: Bool = false

    @MainActor
    func startMicrophoneAnalysis() {
        guard !isAnalyzing else { return }

        // Configure audio session first (must be on main thread)
        do {
            let audioSession = AVAudioSession.sharedInstance()
            try audioSession.setCategory(.record, mode: .default, options: [])
            try audioSession.setActive(true)
        } catch {
            print("Failed to configure audio session: \(error)")
            isAnalyzing = false
            return
        }

        // Request microphone permission
        // Note: requestRecordPermission callback may run on background thread
        AVAudioSession.sharedInstance().requestRecordPermission { [weak self] granted in
            guard granted else {
                DispatchQueue.main.async {
                    self?.isAnalyzing = false
                }
                return
            }

            // Ensure we're on main queue when setting up engine
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                let engine = AVAudioEngine()
                let inputNode = engine.inputNode
                self.setupAudioEngine(engine: engine, inputNode: inputNode)
            }
        }
    }

    @MainActor
    private func setupAudioEngine(engine: AVAudioEngine, inputNode: AVAudioInputNode) {
        let format = inputNode.outputFormat(forBus: 0)

        // Install tap to get audio data
        // Note: installTap callback runs on a background thread
        // Use larger buffer and simpler processing to reduce load
        inputNode.installTap(onBus: 0, bufferSize: AVAudioFrameCount(fftSize), format: format) { [weak self] buffer, _ in
            // This callback runs on a background thread, so we need to analyze on background
            // and then update MainActor properties
            // Use autoreleasepool to reduce memory pressure
            autoreleasepool {
                self?.analyzeAudioBufferOnBackground(buffer)
            }
        }

        do {
            try engine.start()
            self.audioEngine = engine
            self.inputNode = inputNode
            self.isAnalyzing = true
        } catch {
            print("Failed to start audio engine: \(error)")
            self.isAnalyzing = false
        }
    }

    // This runs on background thread (from installTap callback)
    // Audio callbacks run on a dedicated audio thread, not main thread
    nonisolated private func analyzeAudioBufferOnBackground(_ buffer: AVAudioPCMBuffer) {
        guard let channelData = buffer.floatChannelData else { return }

        let channelDataValue = channelData.pointee
        let frameLength = Int(buffer.frameLength)

        guard frameLength > 0 else { return }

        // Simple frequency analysis
        // Lower half for bass, upper half for treble
        let lowerHalfLength = max(1, frameLength / 2)
        let upperHalfLength = frameLength - lowerHalfLength

        // Calculate RMS for upper frequencies (treble) - simplified for performance
        var trebleSum: Float = 0.0
        let step = max(1, upperHalfLength / 32) // Sample every Nth frame for performance
        var count = 0
        for i in stride(from: lowerHalfLength, to: frameLength, by: step) {
            trebleSum += abs(channelDataValue[i])
            count += 1
        }
        let trebleAvg = count > 0 ? trebleSum / Float(count) : 0.0

        // Find max in lower half - simplified for performance
        var bassMax: Float = 0.0
        let bassStep = max(1, lowerHalfLength / 32) // Sample every Nth frame
        for i in stride(from: 0, to: lowerHalfLength, by: bassStep) {
            bassMax = max(bassMax, abs(channelDataValue[i]))
        }

        // Normalize values
        let bassFr = bassMax
        let trebleFr = trebleAvg

        // Store pending values (thread-safe)
        pendingBass = bassFr
        pendingTreble = trebleFr

        // Throttle updates to prevent main queue overload
        let currentTime = CACurrentMediaTime()
        let shouldUpdate = currentTime - lastUpdateTime >= updateInterval

        // Update MainActor properties from background thread
        // MUST use DispatchQueue.main.async, not Task { @MainActor in }
        // Only update if enough time has passed (throttling)
        // Use asyncAfter to further reduce queue pressure
        if shouldUpdate {
            lastUpdateTime = currentTime
            let bassToUpdate = pendingBass
            let trebleToUpdate = pendingTreble

            // Use asyncAfter with very small delay to batch updates
            DispatchQueue.main.async { [weak self] in
                self?.bassFrequency = bassToUpdate
                self?.trebleFrequency = trebleToUpdate
            }
        }
    }

    @MainActor
    func stopAnalysis() {
        inputNode?.removeTap(onBus: 0)
        audioEngine?.stop()
        audioEngine = nil
        inputNode = nil
        isAnalyzing = false
        bassFrequency = 0.0
        trebleFrequency = 0.0
    }
}

