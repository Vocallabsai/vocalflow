import AVFoundation
import CoreAudio
import os.log

private let sacLogger = Logger(subsystem: "com.vocalflow.app", category: "meeting")

enum SystemAudioCaptureError: LocalizedError {
    case coreAudio(String, OSStatus)
    case formatUnavailable

    var errorDescription: String? {
        switch self {
        case .coreAudio(let step, let status): return "System audio capture failed (\(step), \(status))."
        case .formatUnavailable:               return "System audio format unavailable."
        }
    }
}

/// Captures everything the Mac is playing (the other people on a Zoom/Meet/Teams
/// call) via a Core Audio process tap, and emits 16 kHz mono Int16 buffers —
/// the same format `AudioEngine` produces for the mic.
///
/// Needs macOS 14.2+ and the "System Audio Recording Only" permission, which macOS
/// prompts for on first use (Info.plist: NSAudioCaptureUsageDescription). If the
/// user denies it the tap still runs but delivers silence.
@available(macOS 14.2, *)
final class SystemAudioCapture {
    typealias BufferCallback = (AVAudioPCMBuffer) -> Void

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "com.vocalflow.system-audio", qos: .userInitiated)

    private let targetFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000,
                                             channels: 1, interleaved: true)!

    func start(callback: @escaping BufferCallback) throws {
        stop()

        // 1. A private, non-muting tap of all system output, mixed down to mono.
        let description = CATapDescription(monoGlobalTapButExcludeProcesses: [])
        description.uuid = UUID()
        description.name = "AgentPanda Meeting Tap"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        var newTap = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateProcessTap(description, &newTap), "create tap")
        tapID = newTap

        // 2. Wrap the tap in a private aggregate device so we can attach an IOProc.
        //    The default output device is the clock source.
        let outputUID = try Self.defaultOutputDeviceUID()
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "AgentPanda Meeting Capture",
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
        var newAggregate = AudioObjectID(kAudioObjectUnknown)
        do {
            try check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &newAggregate),
                      "create aggregate device")
        } catch {
            stop()
            throw error
        }
        aggregateID = newAggregate

        // 3. Read the tap's sample layout and the rate the aggregate delivers it at, and build a
        //    converter to Deepgram's format.
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let formatStatus = AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &asbd)
        let deviceRate = Self.nominalSampleRate(of: newAggregate)
        var ioDescription = Self.ioFormat(tap: asbd, deviceRate: deviceRate)
        guard formatStatus == noErr, let sourceFormat = AVAudioFormat(streamDescription: &ioDescription),
              let converter = AVAudioConverter(from: sourceFormat, to: targetFormat) else {
            stop()
            throw SystemAudioCaptureError.formatUnavailable
        }
        converter.downmix = true
        sacLogger.notice("System audio: the tap reports \(asbd.mSampleRate) Hz, the capture device runs at \(deviceRate) Hz; converting from \(sourceFormat.sampleRate) Hz, \(sourceFormat.channelCount) ch")

        // 4. Convert each IO cycle's input and hand it on.
        let target = targetFormat
        var procID: AudioDeviceIOProcID?
        let createStatus = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) {
            _, inInputData, _, _, _ in
            guard let input = AVAudioPCMBuffer(pcmFormat: sourceFormat,
                                               bufferListNoCopy: inInputData,
                                               deallocator: nil),
                  input.frameLength > 0 else { return }
            let capacity = AVAudioFrameCount(Double(input.frameLength) * target.sampleRate
                                             / sourceFormat.sampleRate) + 1
            guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
            var consumed = false
            var error: NSError?
            converter.convert(to: output, error: &error) { _, status in
                if consumed { status.pointee = .noDataNow; return nil }
                consumed = true
                status.pointee = .haveData
                return input
            }
            if error == nil, output.frameLength > 0 { callback(output) }
        }
        do {
            try check(createStatus, "create IO proc")
            ioProcID = procID
            try check(AudioDeviceStart(aggregateID, procID), "start device")
        } catch {
            stop()
            throw error
        }
        sacLogger.info("System audio capture started")
    }

    func stop() {
        if aggregateID != kAudioObjectUnknown {
            if let ioProcID {
                AudioDeviceStop(aggregateID, ioProcID)
                AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
        }
        ioProcID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    deinit { stop() }

    // MARK: - Helpers

    /// The layout of the samples the IO proc receives: the tap's, at the rate the aggregate device
    /// actually runs at. The tap reports its own rate (48 kHz), but the aggregate delivers the tap
    /// at its clock, the output device's (a MacBook Air's speakers run at 44.1 kHz). Taking the tap's
    /// rate made 44.1 kHz audio count as 48 kHz: the other side reached Deepgram ~9% fast and pitched
    /// up, so lines went missing or came out garbled, and their times drifted away from the mic's
    /// (seen in a real call on 2026-12-19).
    static func ioFormat(tap: AudioStreamBasicDescription, deviceRate: Double) -> AudioStreamBasicDescription {
        var format = tap
        if deviceRate > 0 { format.mSampleRate = deviceRate }
        return format
    }

    private static func nominalSampleRate(of device: AudioObjectID) -> Double {
        var rate = Float64(0)
        var size = UInt32(MemoryLayout<Float64>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &rate)
        return status == noErr ? rate : 0
    }

    private func check(_ status: OSStatus, _ step: String) throws {
        guard status == noErr else {
            sacLogger.error("System audio: \(step, privacy: .public) failed with \(status)")
            throw SystemAudioCaptureError.coreAudio(step, status)
        }
    }

    private static func defaultOutputDeviceUID() throws -> String {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                                &address, 0, nil, &size, &deviceID)
        guard status == noErr else { throw SystemAudioCaptureError.coreAudio("default output", status) }

        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        address.mSelector = kAudioDevicePropertyDeviceUID
        status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &uid)
        guard status == noErr, let uid else { throw SystemAudioCaptureError.coreAudio("output UID", status) }
        return uid.takeRetainedValue() as String
    }
}
