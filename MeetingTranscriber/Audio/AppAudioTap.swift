@preconcurrency import AVFoundation
import AudioToolbox
import CoreAudio

/// Captures what a call app plays (= the other participants) with a Core Audio
/// process tap (macOS 14.4+). No virtual audio driver needed.
/// Based on the approach in https://github.com/insidegui/AudioCap.
///
/// Bluetooth headsets switch format when a mic opens (e.g. 44.1 kHz → 16 kHz), and the
/// default output can change mid-call. The tap is rebuilt whenever that happens.
final class AppAudioTap: @unchecked Sendable {
    /// Process objects to tap. Empty = all system audio except this app.
    private let processObjects: [AudioObjectID]
    private let resampler = PCMResampler()
    private let ioQueue = DispatchQueue(label: "app.audio.tap.io", qos: .userInitiated)
    private let controlQueue = DispatchQueue(label: "app.audio.tap.control")

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var onSamples: (@Sendable ([Int16]) -> Void)?
    private var isRunning = false
    private var rebuildScheduled = false
    private var rebuildCount = 0

    private var outputDeviceListener: AudioObjectPropertyListenerBlock?
    private var sampleRateListener: AudioObjectPropertyListenerBlock?
    private var listenedDevice = AudioObjectID(kAudioObjectUnknown)

    init(processObjects: [AudioObjectID]) {
        self.processObjects = processObjects
    }

    func start(onSamples: @escaping @Sendable ([Int16]) -> Void) throws {
        try controlQueue.sync {
            self.onSamples = onSamples
            try build()
            isRunning = true
            listenForDeviceChanges()
        }
    }

    func stop() {
        controlQueue.sync {
            isRunning = false
            removeListeners()
            teardown()
        }
        ioQueue.sync {}
    }

    deinit {
        removeListeners()
        teardown()
    }

    // MARK: Build / teardown (on controlQueue)

    private func build() throws {
        let description: CATapDescription
        if processObjects.isEmpty {
            let exclude = AudioSystem.ownProcessObject().map { [$0] } ?? []
            description = CATapDescription(stereoGlobalTapButExcludeProcesses: exclude)
        } else {
            description = CATapDescription(stereoMixdownOfProcesses: processObjects)
        }
        description.uuid = UUID()
        description.muteBehavior = .unmuted
        description.isPrivate = true

        try AudioSystem.check(AudioHardwareCreateProcessTap(description, &tapID), "Creating process tap")

        let outputUID = try AudioSystem.defaultOutputDeviceUID()
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "MeetingTranscriber Tap",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: description.uuid.uuidString,
            ]],
        ]
        try AudioSystem.check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID),
                              "Creating aggregate device")

        var asbd = AudioStreamBasicDescription()
        var addr = AudioSystem.address(kAudioTapPropertyFormat)
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try AudioSystem.check(AudioObjectGetPropertyData(tapID, &addr, 0, nil, &size, &asbd), "Reading tap format")
        // The tap can report a different rate than the device really runs at
        // (e.g. 48 kHz while Bluetooth headphones run at 16 kHz). Trust the device.
        let deviceRate: Float64 = AudioSystem.read(aggregateID, kAudioDevicePropertyNominalSampleRate, default: 0)
        let tapRate = asbd.mSampleRate
        if deviceRate > 0 { asbd.mSampleRate = deviceRate }
        guard let format = AVAudioFormat(streamDescription: &asbd) else {
            throw CoreAudioError.status("Unsupported tap format", -1)
        }
        Diag.log("tap: \(processObjects.isEmpty ? "all system audio" : "\(processObjects.count) process objects"), output \(outputUID), tap \(tapRate) Hz, device \(deviceRate) Hz, \(format.channelCount) ch")

        let resampler = self.resampler
        let onSamples = self.onSamples
        try AudioSystem.check(AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, ioQueue) { _, inputData, _, _, _ in
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: inputData, deallocator: nil) else { return }
            let samples = resampler.convert(buffer)
            if !samples.isEmpty { onSamples?(samples) }
        }, "Creating IO proc")

        try AudioSystem.check(AudioDeviceStart(aggregateID, procID), "Starting audio device")
    }

    private func teardown() {
        if aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateID, procID)
            if let procID { AudioDeviceDestroyIOProcID(aggregateID, procID) }
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
            procID = nil
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    // MARK: Device changes

    private func listenForDeviceChanges() {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var outputAddr = AudioSystem.address(kAudioHardwarePropertyDefaultSystemOutputDevice)
        let outputListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.scheduleRebuild(reason: "default output device changed")
        }
        AudioObjectAddPropertyListenerBlock(system, &outputAddr, controlQueue, outputListener)
        outputDeviceListener = outputListener
        listenToOutputSampleRate()
    }

    /// Watches the current output device's sample rate (Bluetooth profile switches).
    private func listenToOutputSampleRate() {
        removeSampleRateListener()
        let device: AudioDeviceID = AudioSystem.read(AudioObjectID(kAudioObjectSystemObject),
                                                     kAudioHardwarePropertyDefaultSystemOutputDevice,
                                                     default: AudioDeviceID(kAudioObjectUnknown))
        guard device != kAudioObjectUnknown else { return }
        var addr = AudioSystem.address(kAudioDevicePropertyNominalSampleRate)
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.scheduleRebuild(reason: "output sample rate changed")
        }
        AudioObjectAddPropertyListenerBlock(device, &addr, controlQueue, listener)
        sampleRateListener = listener
        listenedDevice = device
    }

    private func removeSampleRateListener() {
        guard let listener = sampleRateListener, listenedDevice != kAudioObjectUnknown else { return }
        var addr = AudioSystem.address(kAudioDevicePropertyNominalSampleRate)
        AudioObjectRemovePropertyListenerBlock(listenedDevice, &addr, controlQueue, listener)
        sampleRateListener = nil
        listenedDevice = AudioObjectID(kAudioObjectUnknown)
    }

    private func removeListeners() {
        if let listener = outputDeviceListener {
            var addr = AudioSystem.address(kAudioHardwarePropertyDefaultSystemOutputDevice)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, controlQueue, listener)
            outputDeviceListener = nil
        }
        removeSampleRateListener()
    }

    /// Called on controlQueue. Waits a moment so a burst of changes causes one rebuild.
    private func scheduleRebuild(reason: String) {
        guard isRunning, !rebuildScheduled, rebuildCount < 20 else { return }
        rebuildScheduled = true
        rebuildCount += 1
        Diag.log("tap: \(reason), rebuilding")
        controlQueue.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            guard let self else { return }
            self.rebuildScheduled = false
            guard self.isRunning else { return }
            self.teardown()
            self.ioQueue.sync {}
            do {
                try self.build()
                self.listenToOutputSampleRate()
            } catch {
                Diag.log("tap: rebuild failed: \(error.localizedDescription)")
            }
        }
    }
}
