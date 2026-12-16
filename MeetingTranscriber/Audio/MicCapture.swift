@preconcurrency import AVFoundation
import AudioToolbox
import CoreAudio

/// Records the selected (or default) microphone and delivers 16 kHz mono Int16 chunks.
///
/// Uses Core Audio (`AudioDeviceCreateIOProcIDWithBlock`) directly when echo cancellation is off,
/// so choosing a specific mic (e.g. MacBook Pro Microphone) never triggers `AVAudioEngine`
/// configuration-change loops or kicks Bluetooth headphones into low-quality headset mode.
/// Uses `AVAudioEngine` voice processing only when echo cancellation is enabled.
final class MicCapture: @unchecked Sendable {
    private let resampler = PCMResampler()
    private let ioQueue = DispatchQueue(label: "mic.capture", qos: .userInitiated)
    private let controlQueue = DispatchQueue(label: "mic.capture.control")

    private var onSamples: (@Sendable ([Int16]) -> Void)?
    private var echoCancellation = false
    private var deviceUID = ""
    private var isRunning = false

    // Core Audio path (!echoCancellation)
    private var activeDeviceID = AudioDeviceID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var systemListener: AudioObjectPropertyListenerBlock?
    private var systemListenerSelector: AudioObjectPropertySelector = 0
    private var deviceRateListener: AudioObjectPropertyListenerBlock?
    private var deviceAliveListener: AudioObjectPropertyListenerBlock?
    private var listenedDeviceID = AudioDeviceID(kAudioObjectUnknown)
    private var rebuildScheduled = false
    private var rebuildCount = 0

    // AVAudioEngine path (echoCancellation == true)
    private var engine: AVAudioEngine?
    private var observer: NSObjectProtocol?

    /// Echo cancellation removes the call audio that leaks from the speakers into the mic.
    /// Only needed without headphones.
    func start(echoCancellation: Bool, deviceUID: String = "", onSamples: @escaping @Sendable ([Int16]) -> Void) throws {
        self.onSamples = onSamples
        self.echoCancellation = echoCancellation
        self.deviceUID = deviceUID

        if echoCancellation {
            if !deviceUID.isEmpty {
                Diag.log("mic: echo cancellation uses macOS default input (ignoring custom mic)")
            }
            let engine = AVAudioEngine()
            self.engine = engine
            try engine.inputNode.setVoiceProcessingEnabled(true)
            // Don't make Zoom/Teams quieter while we record.
            engine.inputNode.voiceProcessingOtherAudioDuckingConfiguration =
                AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
            observer = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
            ) { [weak self] _ in
                Diag.log("mic: audio configuration changed, restarting engine")
                self?.restartEngine()
            }
            try startEngine(engine)
            isRunning = true
            return
        }

        try controlQueue.sync {
            try buildCoreAudio()
            isRunning = true
            listenForDeviceChanges()
        }
    }

    func stop() {
        if echoCancellation {
            isRunning = false
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            engine?.inputNode.removeTap(onBus: 0)
            engine?.stop()
            engine = nil
            ioQueue.sync {}
            return
        }

        controlQueue.sync {
            isRunning = false
            removeListeners()
            teardownCoreAudio()
        }
        ioQueue.sync {}
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        removeListeners()
        teardownCoreAudio()
    }

    // MARK: Core Audio path (!echoCancellation)

    private func resolveInputDevice() throws -> AudioInputDevice {
        if let chosen = AudioSystem.inputDevice(uid: deviceUID) {
            return chosen
        }
        if !deviceUID.isEmpty {
            Diag.log("mic: saved device '\(deviceUID)' not connected, falling back to system default")
        }
        guard let fallback = AudioSystem.defaultInputDevice() else {
            throw NSError(domain: "MicCapture", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "No microphone available"])
        }
        return fallback
    }

    private func buildCoreAudio() throws {
        let device = try resolveInputDevice()
        var asbd = AudioStreamBasicDescription()
        var addr = AudioSystem.address(kAudioDevicePropertyStreamFormat, scope: kAudioDevicePropertyScopeInput)
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try AudioSystem.check(
            AudioObjectGetPropertyData(device.deviceID, &addr, 0, nil, &size, &asbd),
            "Reading microphone format"
        )
        let nominalRate: Float64 = AudioSystem.read(device.deviceID, kAudioDevicePropertyNominalSampleRate, default: 0)
        if nominalRate > 0 { asbd.mSampleRate = nominalRate }

        guard let format = AVAudioFormat(streamDescription: &asbd),
              format.sampleRate > 0, format.channelCount > 0 else {
            throw NSError(domain: "MicCapture", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Unsupported microphone format"])
        }
        Diag.log("mic: starting '\(device.name)', format \(format.sampleRate) Hz × \(format.channelCount) ch")

        let resampler = self.resampler
        let onSamples = self.onSamples
        var newProcID: AudioDeviceIOProcID?
        try AudioSystem.check(
            AudioDeviceCreateIOProcIDWithBlock(&newProcID, device.deviceID, ioQueue) { _, inputData, _, _, _ in
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: inputData, deallocator: nil) else { return }
                let samples = resampler.convert(buffer)
                if !samples.isEmpty { onSamples?(samples) }
            },
            "Creating microphone IO proc"
        )
        do {
            try AudioSystem.check(AudioDeviceStart(device.deviceID, newProcID), "Starting microphone")
        } catch {
            if let newProcID { AudioDeviceDestroyIOProcID(device.deviceID, newProcID) }
            throw error
        }
        activeDeviceID = device.deviceID
        procID = newProcID
    }

    private func teardownCoreAudio() {
        if activeDeviceID != kAudioObjectUnknown {
            AudioDeviceStop(activeDeviceID, procID)
            if let procID { AudioDeviceDestroyIOProcID(activeDeviceID, procID) }
            activeDeviceID = AudioDeviceID(kAudioObjectUnknown)
            procID = nil
        }
    }

    private func listenForDeviceChanges() {
        let system = AudioObjectID(kAudioObjectSystemObject)
        let selector: AudioObjectPropertySelector = deviceUID.isEmpty
            ? kAudioHardwarePropertyDefaultInputDevice
            : kAudioHardwarePropertyDevices
        var sysAddr = AudioSystem.address(selector)
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            if self.deviceUID.isEmpty {
                self.scheduleRebuild(reason: "default input device changed")
            } else {
                // Only rebuild if the desired device changed (e.g. unplugged or reconnected).
                let resolved = try? self.resolveInputDevice()
                if resolved?.deviceID != self.activeDeviceID {
                    self.scheduleRebuild(reason: "input device list changed")
                }
            }
        }
        AudioObjectAddPropertyListenerBlock(system, &sysAddr, controlQueue, listener)
        systemListener = listener
        systemListenerSelector = selector
        listenToActiveDevice()
    }

    private func listenToActiveDevice() {
        removeDeviceListeners()
        let deviceID = activeDeviceID
        guard deviceID != kAudioObjectUnknown else { return }

        var rateAddr = AudioSystem.address(kAudioDevicePropertyNominalSampleRate)
        let rateListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.scheduleRebuild(reason: "microphone sample rate changed")
        }
        AudioObjectAddPropertyListenerBlock(deviceID, &rateAddr, controlQueue, rateListener)
        deviceRateListener = rateListener

        var aliveAddr = AudioSystem.address(kAudioDevicePropertyDeviceIsAlive)
        let aliveListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.scheduleRebuild(reason: "microphone disconnected")
        }
        AudioObjectAddPropertyListenerBlock(deviceID, &aliveAddr, controlQueue, aliveListener)
        deviceAliveListener = aliveListener
        listenedDeviceID = deviceID
    }

    private func removeDeviceListeners() {
        guard listenedDeviceID != kAudioObjectUnknown else { return }
        if let listener = deviceRateListener {
            var addr = AudioSystem.address(kAudioDevicePropertyNominalSampleRate)
            AudioObjectRemovePropertyListenerBlock(listenedDeviceID, &addr, controlQueue, listener)
            deviceRateListener = nil
        }
        if let listener = deviceAliveListener {
            var addr = AudioSystem.address(kAudioDevicePropertyDeviceIsAlive)
            AudioObjectRemovePropertyListenerBlock(listenedDeviceID, &addr, controlQueue, listener)
            deviceAliveListener = nil
        }
        listenedDeviceID = AudioDeviceID(kAudioObjectUnknown)
    }

    private func removeListeners() {
        if let listener = systemListener {
            var addr = AudioSystem.address(systemListenerSelector)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, controlQueue, listener)
            systemListener = nil
            systemListenerSelector = 0
        }
        removeDeviceListeners()
    }

    private func scheduleRebuild(reason: String) {
        guard isRunning, !rebuildScheduled, rebuildCount < 20 else { return }
        rebuildScheduled = true
        rebuildCount += 1
        Diag.log("mic: \(reason), rebuilding")
        controlQueue.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self else { return }
            self.rebuildScheduled = false
            guard self.isRunning else { return }
            self.removeDeviceListeners()
            self.teardownCoreAudio()
            self.ioQueue.sync {}
            do {
                try self.buildCoreAudio()
                self.listenToActiveDevice()
            } catch {
                Diag.log("mic: rebuild failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: AVAudioEngine path (echoCancellation == true)

    private func startEngine(_ engine: AVAudioEngine) throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        let activeName = AudioSystem.defaultInputDevice()?.name ?? "System default"
        Diag.log("mic: starting '\(activeName)' (echo cancellation), format \(format.sampleRate) Hz × \(format.channelCount) ch")
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw NSError(domain: "MicCapture", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "No microphone available"])
        }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [resampler, ioQueue, weak self] buffer, _ in
            // Copy is needed: the tap reuses its buffer after this block returns.
            guard let copy = buffer.copy() as? AVAudioPCMBuffer else { return }
            ioQueue.async {
                let samples = resampler.convert(copy)
                if !samples.isEmpty { self?.onSamples?(samples) }
            }
        }
        engine.prepare()
        try engine.start()
    }

    private func restartEngine() {
        guard isRunning, let engine else { return }
        engine.stop()
        // The device may still be settling; retry a few times.
        for attempt in 1...5 {
            do {
                try startEngine(engine)
                return
            } catch {
                Diag.log("mic: restart attempt \(attempt) failed: \(error.localizedDescription)")
                Thread.sleep(forTimeInterval: 0.3)
            }
        }
    }
}
