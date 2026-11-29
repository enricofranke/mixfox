import AppKit
import CoreAudio
import SwiftUI

/// `Mixfox --selftest <pid> <report path> [output device name]`
/// Taps one process, plays it back at half gain and writes down what the audio thread saw.
enum SelfTest {
    private static var session: TapSession?
    private static var lines: [String] = []
    private static var outPath = ""

    private static func finish(_ ok: Bool) -> Never {
        session?.stop()
        lines.append(ok ? "RESULT ok" : "RESULT fail")
        try? lines.joined(separator: "\n").appending("\n").write(toFile: outPath, atomically: true, encoding: .utf8)
        exit(ok ? 0 : 1)
    }

    static func run(pid: pid_t, outPath: String, deviceName: String?) {
        self.outPath = outPath
        lines.append("permission before: \(AudioCapturePermission.status.rawValue)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) {
            lines.append("timeout: no answer to the permission prompt")
            finish(false)
        }
        if AudioCapturePermission.status == .authorized {
            tap(pid: pid, deviceName: deviceName)
        } else {
            AudioCapturePermission.request { granted in
                lines.append("permission request: granted=\(granted)")
                if granted { tap(pid: pid, deviceName: deviceName) } else { finish(false) }
            }
        }
    }

    private static func tap(pid: pid_t, deviceName: String?) {
        guard let object = CA.processObject(pid: pid) else {
            lines.append("no audio process object for pid \(pid)")
            finish(false)
        }
        let used = CA.outputDevices(ofProcess: object)
        lines.append("process devices: \(used.map { CA.deviceName($0) ?? "?" })")
        var device = used.first ?? CA.defaultDevice(outputScope)
        if let deviceName {
            guard let match = CA.devices(outputScope).first(where: { $0.name == deviceName }) else {
                lines.append("no output device named \(deviceName)")
                finish(false)
            }
            device = match.id
        }
        guard let uid = CA.deviceUID(device) else {
            lines.append("no output device")
            finish(false)
        }
        let config = TapSession.Config(processObjects: [object],
                                       deviceID: device,
                                       deviceUID: uid,
                                       sampleRate: CA.sampleRate(device),
                                       outChannels: CA.channelCount(device, outputScope))
        lines.append("device: \(CA.deviceName(device) ?? "?") rate=\(config.sampleRate) outCh=\(config.outChannels) inCh=\(CA.channelCount(device, inputScope))")
        // "probe": stay silent and only report which input buffer carries what.
        let probe = CommandLine.arguments.contains("probe")
        do {
            session = try TapSession(config: config, gain: probe ? 0 : 0.5, label: "selftest", diagnostics: true)
        } catch {
            lines.append("tap error: \(error)")
            finish(false)
        }
        guard let session else { finish(false) }
        let format = session.tapFormat
        lines.append("tap format: rate=\(format.mSampleRate) ch=\(format.mChannelsPerFrame) flags=\(format.mFormatFlags) bits=\(format.mBitsPerChannel)")
        if probe {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                let stats = session.stats(reset: false)
                lines.append("probe: \(describe(stats))")
                finish(stats.callbacks > 0 && stats.outPeak == 0)
            }
            return
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            let half = session.stats(reset: true)
            lines.append("gain 0.5: \(describe(half))")
            session.setGain(0)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                _ = session.stats(reset: true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    let silent = session.stats(reset: true)
                    lines.append("gain 0.0: \(describe(silent))")
                    let ratio = half.inPeak > 0 ? half.outPeak / half.inPeak : 0
                    lines.append("ratio at 0.5: \(ratio)")
                    let ok = half.callbacks > 0 && half.inPeak > 0 && abs(ratio - 0.5) < 0.05
                        && silent.inPeak > 0 && silent.outPeak == 0 && session.isAlive()
                    finish(ok)
                }
            }
        }
    }

    private static func describe(_ stats: TapSession.Stats) -> String {
        "callbacks=\(stats.callbacks) frames=\(stats.frames) inBuffers=\(stats.inBuffers) outBuffers=\(stats.outBuffers) "
            + "outChannels=\(stats.outChannels) inPeak=\(stats.inPeak) outPeak=\(stats.outPeak) "
            + "bufferChannels=\(Array(stats.diagChannels.prefix(stats.inBuffers))) bufferPeaks=\(Array(stats.diagPeaks.prefix(stats.inBuffers)))"
    }
}

/// `Mixfox --snapshot <png path>`: renders the menu content off screen, without touching any audio.
enum Snapshot {
    private static var window: NSWindow?

    /// With `demo` the menu shows made-up devices and apps, for screenshots.
    static func run(path: String, demo: Bool) {
        let mixer = Mixer.shared
        mixer.dryRun = true
        if demo { mixer.loadDemo() } else { mixer.start() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            let view = NSHostingView(rootView: MixerView().environmentObject(mixer)
                .background(Color(nsColor: .windowBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 12)))
            let size = view.fittingSize
            let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: size.width, height: size.height),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isOpaque = false
            window.backgroundColor = .clear
            if demo { window.appearance = NSAppearance(named: .darkAqua) }
            window.contentView = view
            window.orderFrontRegardless()
            self.window = window
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                view.layoutSubtreeIfNeeded()
                guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(1) }
                view.cacheDisplay(in: view.bounds, to: rep)
                guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
                do {
                    try png.write(to: URL(fileURLWithPath: path))
                    exit(0)
                } catch {
                    exit(1)
                }
            }
        }
    }
}
