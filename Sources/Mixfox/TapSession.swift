import CoreAudio
import Foundation

/// State shared with the audio thread. Plain values only: the render function must not allocate or lock.
struct RenderState {
    var targetGain: Float = 1
    var currentGain: Float = 1
    var callbacks: UInt64 = 0
    /// How many of the trailing input buffers belong to the tap (1 when interleaved, else one per channel).
    var tapBufferCount: Int32 = 1
    /// Zero-based output channels that carry left and right.
    var leftIndex: Int32 = 0
    var rightIndex: Int32 = 1
    var inPeak: Float = 0
    var outPeak: Float = 0
    var inBuffers: Int32 = 0
    var outBuffers: Int32 = 0
    var outChannels: Int32 = 0
    var frames: Int32 = 0
    var diagnostics = false
    var diagChannels: UnsafeMutablePointer<Int32>
    var diagPeaks: UnsafeMutablePointer<Float>
}

let diagSlots = 8

/// Runs on the audio thread: copies the tapped app's audio to the output device, scaled by the gain.
func renderTap(_ state: UnsafeMutablePointer<RenderState>,
               _ inData: UnsafePointer<AudioBufferList>,
               _ outData: UnsafeMutablePointer<AudioBufferList>) {
    state.pointee.callbacks &+= 1
    let outList = UnsafeMutableAudioBufferListPointer(outData)
    let inList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inData))
    let sampleSize = MemoryLayout<Float>.size

    var outChannels = 0
    for i in 0..<outList.count {
        let buffer = outList[i]
        if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
        outChannels += Int(buffer.mNumberChannels)
    }
    state.pointee.inBuffers = Int32(inList.count)
    state.pointee.outBuffers = Int32(outList.count)
    state.pointee.outChannels = Int32(outChannels)

    if state.pointee.diagnostics {
        for i in 0..<min(inList.count, diagSlots) {
            let buffer = inList[i]
            state.pointee.diagChannels[i] = Int32(buffer.mNumberChannels)
            guard let samples = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            var peak = state.pointee.diagPeaks[i]
            for j in 0..<(Int(buffer.mDataByteSize) / sampleSize) {
                let value = abs(samples[j])
                if value > peak { peak = value }
            }
            state.pointee.diagPeaks[i] = peak
        }
    }

    let tapBuffers = Int(state.pointee.tapBufferCount)
    guard tapBuffers > 0, inList.count >= tapBuffers, outChannels > 0 else { return }
    // Sub-device input streams come first, the tap's streams last.
    let first = inList.count - tapBuffers
    let firstBuffer = inList[first]
    let leftStride = Int(firstBuffer.mNumberChannels)
    guard leftStride > 0, let left = firstBuffer.mData?.assumingMemoryBound(to: Float.self) else { return }
    let frames = Int(firstBuffer.mDataByteSize) / (sampleSize * leftStride)
    guard frames > 0 else { return }
    state.pointee.frames = Int32(frames)

    var right = left
    var rightStride = leftStride
    if tapBuffers >= 2 {
        let second = inList[first + 1]
        let channels = Int(second.mNumberChannels)
        if channels > 0, let samples = second.mData?.assumingMemoryBound(to: Float.self),
           Int(second.mDataByteSize) / (sampleSize * channels) >= frames {
            right = samples
            rightStride = channels
        }
    } else if leftStride >= 2 {
        right = left + 1
    }

    let startGain = state.pointee.currentGain
    let endGain = state.pointee.targetGain
    let step = (endGain - startGain) / Float(frames)

    var leftIndex = Int(state.pointee.leftIndex)
    var rightIndex = Int(state.pointee.rightIndex)
    if leftIndex < 0 || rightIndex < 0 || leftIndex >= outChannels || rightIndex >= outChannels {
        leftIndex = 0
        rightIndex = min(1, outChannels - 1)
    }

    var inPeak = state.pointee.inPeak
    var outPeak = state.pointee.outPeak
    var base = 0
    for i in 0..<outList.count {
        let buffer = outList[i]
        let channels = Int(buffer.mNumberChannels)
        defer { base += channels }
        guard channels > 0, let out = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
        let count = min(frames, Int(buffer.mDataByteSize) / (sampleSize * channels))
        for channel in 0..<channels {
            let global = base + channel
            let mono = outChannels == 1
            let useLeft = global == leftIndex
            guard mono || useLeft || global == rightIndex else { continue }
            var gain = startGain
            for frame in 0..<count {
                let source: Float
                if mono {
                    source = 0.5 * (left[frame * leftStride] + right[frame * rightStride])
                } else if useLeft {
                    source = left[frame * leftStride]
                } else {
                    source = right[frame * rightStride]
                }
                let value = source * gain
                out[frame * channels + channel] = value
                gain += step
                let absIn = abs(source)
                if absIn > inPeak { inPeak = absIn }
                let absOut = abs(value)
                if absOut > outPeak { outPeak = absOut }
            }
        }
    }
    state.pointee.inPeak = inPeak
    state.pointee.outPeak = outPeak
    state.pointee.currentGain = endGain
}

struct TapError: Error, CustomStringConvertible {
    let step: String
    let status: OSStatus
    var description: String { "\(step) failed (\(status))" }
}

/// One app's audio, taken off its normal path and played back through its output device at our gain.
///
/// The tap mutes the app only while we are actually reading it, so if this process dies or the
/// IO stops, the app is simply back at full volume.
final class TapSession {
    struct Config: Equatable {
        var processObjects: [AudioObjectID]
        var deviceID: AudioDeviceID
        var deviceUID: String
        var sampleRate: Double
        var outChannels: Int
    }

    struct Stats {
        var callbacks: UInt64
        var inPeak: Float
        var outPeak: Float
        var inBuffers: Int
        var outBuffers: Int
        var outChannels: Int
        var frames: Int
        var diagChannels: [Int32]
        var diagPeaks: [Float]
    }

    let config: Config
    private(set) var tapFormat = AudioStreamBasicDescription()
    private var tapID = unknownObject
    private var aggregateID = unknownObject
    private var procID: AudioDeviceIOProcID?
    private let state: UnsafeMutablePointer<RenderState>
    private var seenCallbacks: UInt64 = 0
    private var lastProgress = Date()
    private var stopped = false

    init(config: Config, gain: Float, label: String, diagnostics: Bool = false) throws {
        self.config = config
        let channels = UnsafeMutablePointer<Int32>.allocate(capacity: diagSlots)
        channels.initialize(repeating: 0, count: diagSlots)
        let peaks = UnsafeMutablePointer<Float>.allocate(capacity: diagSlots)
        peaks.initialize(repeating: 0, count: diagSlots)
        state = .allocate(capacity: 1)
        state.initialize(to: RenderState(diagChannels: channels, diagPeaks: peaks))
        state.pointee.targetGain = gain
        state.pointee.currentGain = gain
        state.pointee.diagnostics = diagnostics
        do {
            try start(label: label)
        } catch {
            stop()
            throw error
        }
    }

    deinit {
        stop()
        // The audio thread may still be inside its last callback: free the memory a little later.
        let state = self.state
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            state.pointee.diagChannels.deallocate()
            state.pointee.diagPeaks.deallocate()
            state.deallocate()
        }
    }

    private func start(label: String) throws {
        let description = CATapDescription(stereoMixdownOfProcesses: config.processObjects)
        description.uuid = UUID()
        description.name = "Mixfox \(label)"
        description.muteBehavior = .mutedWhenTapped
        description.isPrivate = true

        var tap = unknownObject
        var err = AudioHardwareCreateProcessTap(description, &tap)
        guard err == noErr, tap != unknownObject else { throw TapError(step: "create tap", status: err) }
        tapID = tap

        if let format = CA.get(tap, addr(kAudioTapPropertyFormat), AudioStreamBasicDescription()) {
            tapFormat = format
        }
        let nonInterleaved = tapFormat.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        state.pointee.tapBufferCount = nonInterleaved ? Int32(max(1, tapFormat.mChannelsPerFrame)) : 1

        let stereo = CA.array(config.deviceID,
                              addr(kAudioDevicePropertyPreferredChannelsForStereo, outputScope),
                              UInt32.self)
        if stereo.count == 2, stereo[0] >= 1, stereo[1] >= 1 {
            state.pointee.leftIndex = Int32(stereo[0]) - 1
            state.pointee.rightIndex = Int32(stereo[1]) - 1
        }

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Mixfox \(label)",
            kAudioAggregateDeviceUIDKey: mixfoxUIDPrefix + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: config.deviceUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: config.deviceUID]
            ],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: description.uuid.uuidString,
                ]
            ],
        ]
        var device = unknownObject
        err = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &device)
        guard err == noErr, device != unknownObject else { throw TapError(step: "create aggregate device", status: err) }
        aggregateID = device

        let state = self.state
        var proc: AudioDeviceIOProcID?
        err = AudioDeviceCreateIOProcIDWithBlock(&proc, device, nil) { _, inData, _, outData, _ in
            renderTap(state, inData, outData)
        }
        guard err == noErr, let proc else { throw TapError(step: "create IO proc", status: err) }
        procID = proc

        err = AudioDeviceStart(device, proc)
        guard err == noErr else { throw TapError(step: "start device", status: err) }
        lastProgress = Date()
    }

    func setGain(_ gain: Float) {
        state.pointee.targetGain = gain
    }

    /// False once the audio thread has stopped calling us for two seconds.
    func isAlive() -> Bool {
        let callbacks = state.pointee.callbacks
        let now = Date()
        if callbacks != seenCallbacks {
            seenCallbacks = callbacks
            lastProgress = now
        }
        return now.timeIntervalSince(lastProgress) < 2
    }

    func stats(reset: Bool) -> Stats {
        let s = state.pointee
        let result = Stats(callbacks: s.callbacks,
                           inPeak: s.inPeak,
                           outPeak: s.outPeak,
                           inBuffers: Int(s.inBuffers),
                           outBuffers: Int(s.outBuffers),
                           outChannels: Int(s.outChannels),
                           frames: Int(s.frames),
                           diagChannels: Array(UnsafeBufferPointer(start: s.diagChannels, count: diagSlots)),
                           diagPeaks: Array(UnsafeBufferPointer(start: s.diagPeaks, count: diagSlots)))
        if reset {
            state.pointee.inPeak = 0
            state.pointee.outPeak = 0
            for i in 0..<diagSlots { s.diagPeaks[i] = 0 }
        }
        return result
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        if aggregateID != unknownObject {
            if let procID {
                AudioDeviceStop(aggregateID, procID)
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != unknownObject {
            AudioHardwareDestroyProcessTap(tapID)
        }
    }
}
