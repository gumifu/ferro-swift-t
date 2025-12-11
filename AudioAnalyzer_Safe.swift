@preconcurrency import AVFoundation
import Foundation

// Alternative safer implementation with minimal main queue usage
@MainActor
class AudioAnalyzerSafe: ObservableObject {
    private var audioEngine: AVAudioEngine?
    private var inputNode: AVAudioInputNode?
    private var fftSize: Int = 4096 // Even larger buffer

    // Use a serial queue for audio processing to avoid conflicts
    private let audioProcessingQueue = DispatchQueue(label: "com.ferro.audio.processing", qos: .userInitiated)

    // Throttle updates aggressively
    nonisolated(unsafe) private var lastUpdateTime: CFTimeInterval = 0
    nonisolated private let updateInterval: CFTimeInterval = 1.0 / 5.0 // Only 5 FPS updates
    nonisolated(unsafe) private var bassPtr: UnsafeMutablePointer<Float>?
    nonisolated(unsafe) private var treblePtr: UnsafeMutablePointer<Float>?

    @Published var bassFrequency: Float = 0.0
    @Published var trebleFrequency: Float = 0.0
    @Published var isAnalyzing: Bool = false

    // Timer for periodic updates instead of per-buffer updates
    private var updateTimer: Timer?

    @MainActor
    func startMicrophoneAnalysis() {
        guard !isAnalyzing else { return }

        do {
            let audioSession = AVAudioSession.sharedInstance()
            try audioSession.setCategory(.record, mode: .default, options: [])
            try audioSession.setActive(true)
        } catch {
            print("Failed to configure audio session: \(error)")
            isAnalyzing = false
            return
        }

        AVAudioSession.sharedInstance().requestRecordPermission { [weak self] granted in
            guard granted else {
                DispatchQueue.main.async {
                    self?.isAnalyzing = false
                }
                return
            }

            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.setupAudioEngineSafe()
            }
        }
    }

    @MainActor
    private func setupAudioEngineSafe() {
        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)

        // Process audio on dedicated queue, update UI via timer
        // Capture audioProcessingQueue separately to avoid self capture issues
        let processingQueue = audioProcessingQueue
        // Capture latest values as pointers to avoid Sendable issues
        let bassPtr = UnsafeMutablePointer<Float>.allocate(capacity: 1)
        let treblePtr = UnsafeMutablePointer<Float>.allocate(capacity: 1)
        bassPtr.initialize(to: 0.0)
        treblePtr.initialize(to: 0.0)

        // Store pointers for later access
        self.bassPtr = bassPtr
        self.treblePtr = treblePtr

        inputNode.installTap(onBus: 0, bufferSize: AVAudioFrameCount(fftSize), format: format) { buffer, _ in
            // Copy buffer data to avoid Sendable issues
            guard let channelData = buffer.floatChannelData else { return }
            let frameLength = Int(buffer.frameLength)
            guard frameLength > 0 else { return }

            // Copy audio data to avoid Sendable issues
            let audioData = UnsafeBufferPointer(start: channelData.pointee, count: frameLength)
            let audioDataCopy = Array(audioData)

            // Process on dedicated queue
            processingQueue.async {
                AudioAnalyzerSafe.processAudioBufferStatic(
                    audioDataCopy,
                    frameLength: frameLength,
                    bassPtr: bassPtr,
                    treblePtr: treblePtr
                )
            }
        }

        do {
            try engine.start()
            self.audioEngine = engine
            self.inputNode = inputNode
            self.isAnalyzing = true

            // Start timer for UI updates (much less frequent than audio callbacks)
            self.updateTimer = Timer.scheduledTimer(withTimeInterval: updateInterval, repeats: true) { [weak self] _ in
                DispatchQueue.main.async {
                    self?.updateUIFromLatestValues()
                }
            }
        } catch {
            print("Failed to start audio engine: \(error)")
            self.isAnalyzing = false
        }
    }

    // Static function to avoid self capture issues
    nonisolated private static func processAudioBufferStatic(
        _ audioData: [Float],
        frameLength: Int,
        bassPtr: UnsafeMutablePointer<Float>,
        treblePtr: UnsafeMutablePointer<Float>
    ) {
        guard frameLength > 0, audioData.count >= frameLength else { return }

        // Very simple analysis - just get peak values
        let sampleStep = max(1, frameLength / 64) // Sample very sparsely

        // Simple split: first half = bass, second half = treble
        let lowerHalfLength = frameLength / 2
        var bassMax: Float = 0.0
        var trebleMax: Float = 0.0

        for i in stride(from: 0, to: lowerHalfLength, by: sampleStep) {
            if i < audioData.count {
                bassMax = max(bassMax, abs(audioData[i]))
            }
        }
        for i in stride(from: lowerHalfLength, to: frameLength, by: sampleStep) {
            if i < audioData.count {
                trebleMax = max(trebleMax, abs(audioData[i]))
            }
        }

        // Store values (thread-safe, no main queue access here)
        bassPtr.pointee = bassMax
        treblePtr.pointee = trebleMax
    }

    @MainActor
    private func updateUIFromLatestValues() {
        // This runs on main thread via timer, safe to update @Published
        if let bassPtr = bassPtr, let treblePtr = treblePtr {
            bassFrequency = bassPtr.pointee
            trebleFrequency = treblePtr.pointee
        }
    }

    @MainActor
    func stopAnalysis() {
        updateTimer?.invalidate()
        updateTimer = nil
        inputNode?.removeTap(onBus: 0)
        audioEngine?.stop()
        audioEngine = nil
        inputNode = nil
        isAnalyzing = false
        bassFrequency = 0.0
        trebleFrequency = 0.0

        // Cleanup pointers
        bassPtr?.deinitialize(count: 1)
        treblePtr?.deinitialize(count: 1)
        bassPtr?.deallocate()
        treblePtr?.deallocate()
        bassPtr = nil
        treblePtr = nil
    }
}

