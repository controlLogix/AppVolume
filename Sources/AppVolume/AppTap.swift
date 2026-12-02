import CoreAudio
import Foundation

struct TapError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Mutes one app's own audio (Core Audio process tap, muted-when-tapped) and replays it,
/// scaled by `gain`, on the chosen output device through a private aggregate device.
/// Everything is torn down in `deinit`; private taps also vanish if this process dies.
final class AppTap {
    static let aggregatePrefix = "AppVolume-"

    let processObjects: Set<AudioObjectID>
    let outputUID: String

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private let gainBox = UnsafeMutablePointer<Float>.allocate(capacity: 1)

    var gain: Float {
        get { gainBox.pointee }
        set { gainBox.pointee = newValue }
    }

    init(processObjects: Set<AudioObjectID>, outputUID: String, gain: Float) throws {
        self.processObjects = processObjects
        self.outputUID = outputUID
        gainBox.pointee = gain
        do { try start() } catch { stop(); throw error }
    }

    deinit {
        stop()
        gainBox.deallocate()
    }

    private func start() throws {
        guard let outputDevice = CA.device(forUID: outputUID) else {
            throw TapError(message: "Output device not found")
        }

        let desc = CATapDescription(stereoMixdownOfProcesses: Array(processObjects))
        desc.uuid = UUID()
        desc.name = "AppVolume tap"
        desc.muteBehavior = .mutedWhenTapped
        desc.isPrivate = true

        var err = AudioHardwareCreateProcessTap(desc, &tapID)
        guard err == noErr else { throw TapError(message: "Could not create tap (\(err))") }

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "AppVolume",
            kAudioAggregateDeviceUIDKey: AppTap.aggregatePrefix + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: desc.uuid.uuidString,
            ]],
        ]
        err = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID)
        guard err == noErr else { throw TapError(message: "Could not create aggregate device (\(err))") }

        // Aggregate inputs = the output device's own inputs (e.g. a headset mic) first, then the tap.
        let skip = CA.channelCount(outputDevice, scope: kAudioObjectPropertyScopeInput)
        let gainBox = self.gainBox

        err = AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, nil) { _, input, _, output, _ in
            AppTap.render(input: UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)),
                          output: UnsafeMutableAudioBufferListPointer(output),
                          gain: gainBox.pointee, skipChannels: skip)
        }
        guard err == noErr, let ioProcID else { throw TapError(message: "Could not create IO proc (\(err))") }

        err = AudioDeviceStart(aggregateID, ioProcID)
        guard err == noErr else { throw TapError(message: "Could not start audio (\(err))") }
    }

    private func stop() {
        if let ioProcID {
            AudioDeviceStop(aggregateID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
            self.ioProcID = nil
        }
        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    /// Real-time thread: no allocation, no locks. Copies the tap's stereo signal (Float32)
    /// to the first two output channels with gain and a hard clip; other channels are silenced.
    private static func render(input: UnsafeMutableAudioBufferListPointer,
                               output: UnsafeMutableAudioBufferListPointer,
                               gain: Float, skipChannels: Int) {
        var left: UnsafeMutablePointer<Float>?
        var right: UnsafeMutablePointer<Float>?
        var leftStride = 1, rightStride = 1
        var frames = Int.max
        var flat = 0

        for buffer in input {
            let channels = Int(buffer.mNumberChannels)
            defer { flat += channels }
            guard flat >= skipChannels, channels > 0,
                  let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            frames = min(frames, Int(buffer.mDataByteSize) / (4 * channels))
            if left == nil {
                left = data; leftStride = channels
                if channels >= 2 { right = data + 1; rightStride = channels }
            } else if right == nil {
                right = data; rightStride = channels
            }
            if right != nil { break }
        }

        let totalOut = output.reduce(0) { $0 + Int($1.mNumberChannels) }
        var outFlat = 0
        for buffer in output {
            let channels = Int(buffer.mNumberChannels)
            defer { outFlat += channels }
            guard channels > 0, let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let outFrames = Int(buffer.mDataByteSize) / (4 * channels)
            memset(data, 0, Int(buffer.mDataByteSize))
            guard let left else { continue }
            let n = min(frames, outFrames)
            for c in 0..<channels {
                let channel = outFlat + c
                guard channel < 2 else { break }
                for i in 0..<n {
                    let l = left[i * leftStride]
                    let r = right?[i * rightStride] ?? l
                    let sample: Float
                    if totalOut == 1 { sample = (l + r) * 0.5 }
                    else { sample = channel == 0 ? l : r }
                    data[i * channels + c] = max(-1, min(1, sample * gain))
                }
            }
        }
    }
}
