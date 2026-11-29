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

/// `Mixfox --snapshot <png path> [demo] [scale]` renders the menu content off screen, without touching any audio.
/// `Mixfox --snapshot-frames <directory> [scale]` renders a short demo sequence as numbered PNGs, for an animation.
enum Snapshot {
    /// Reports itself as the key window, so the controls draw in their active look
    /// without the app having to come to the front.
    private final class ActiveLookWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
    }

    private static let cornerRadius: CGFloat = 12
    private static var window: NSWindow?

    /// With `demo` the menu shows made-up devices and apps, for screenshots.
    /// `scale` is pixels per point; nil means the scale of the screen.
    static func run(path: String, demo: Bool, scale: CGFloat? = nil) {
        let mixer = Mixer.shared
        mixer.dryRun = true
        if demo { mixer.loadDemo() } else { mixer.start() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            let view = show(mixer: mixer, demo: demo)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                exit(write(view, scale: scale, to: path) ? 0 : 1)
            }
        }
    }

    /// Six seconds at 20 frames per second: Zoom goes down, Music goes down, Discord is muted, everything returns.
    static func runFrames(directory: String, scale: CGFloat? = nil) {
        let mixer = Mixer.shared
        mixer.loadDemo()

        typealias State = (zoom: Double, music: Double, discordMuted: Bool)
        var states: [State] = []
        func hold(_ state: State, frames: Int) { states += Array(repeating: state, count: frames) }
        func glide(from a: State, to b: State, frames: Int) {
            for frame in 1...frames {
                let t = Double(frame) / Double(frames)
                let eased = t * t * (3 - 2 * t)
                states.append((a.zoom + (b.zoom - a.zoom) * eased, a.music + (b.music - a.music) * eased, b.discordMuted))
            }
        }
        let start: State = (1, 1, false), zoomDown: State = (0.3, 1, false)
        let musicDown: State = (0.3, 0.65, false), muted: State = (0.3, 0.65, true)
        hold(start, frames: 14)
        glide(from: start, to: zoomDown, frames: 22)
        hold(zoomDown, frames: 12)
        glide(from: zoomDown, to: musicDown, frames: 16)
        hold(musicDown, frames: 10)
        hold(muted, frames: 32)
        glide(from: muted, to: start, frames: 14)

        mixer.setDemo(zoom: start.zoom, music: start.music, discordMuted: start.discordMuted)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            let view = show(mixer: mixer, demo: true)
            func step(_ index: Int) {
                guard index < states.count else { exit(0) }
                mixer.setDemo(zoom: states[index].zoom, music: states[index].music, discordMuted: states[index].discordMuted)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    let path = String(format: "%@/frame-%03d.png", directory, index)
                    guard write(view, scale: scale, to: path) else { exit(1) }
                    step(index + 1)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { step(0) }
        }
    }

    private static func show(mixer: Mixer, demo: Bool) -> NSView {
        let view = NSHostingView(rootView: MixerView().environmentObject(mixer)
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius)))
        let size = view.fittingSize
        let window = ActiveLookWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: size.width, height: size.height),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        if demo { window.appearance = NSAppearance(named: .darkAqua) }
        window.contentView = view
        window.orderFrontRegardless()
        self.window = window
        return view
    }

    private static func write(_ view: NSView, scale: CGFloat?, to path: String) -> Bool {
        view.layoutSubtreeIfNeeded()
        let cached: NSBitmapImageRep?
        if let scale {
            cached = NSBitmapImageRep(bitmapDataPlanes: nil,
                                      pixelsWide: Int((view.bounds.width * scale).rounded()),
                                      pixelsHigh: Int((view.bounds.height * scale).rounded()),
                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
            cached?.size = view.bounds.size
        } else {
            cached = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        }
        guard let rep = cached else { return false }
        view.cacheDisplay(in: view.bounds, to: rep)
        makeOpaque(rep, inset: Int((cornerRadius * CGFloat(rep.pixelsWide) / view.bounds.width).rounded(.up)))
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: URL(fileURLWithPath: path))) != nil
    }

    /// The off-screen capture leaves the slider knobs half transparent, where a real window shows them solid.
    /// Inside the rounded corners the menu has no see-through parts, so that area is laid over white.
    private static func makeOpaque(_ rep: NSBitmapImageRep, inset: Int) {
        guard rep.bitsPerSample == 8, rep.samplesPerPixel == 4, !rep.isPlanar, let data = rep.bitmapData,
              rep.pixelsWide > 2 * inset, rep.pixelsHigh > 2 * inset else { return }
        let alphaFirst = rep.bitmapFormat.contains(.alphaFirst)
        let premultiplied = !rep.bitmapFormat.contains(.alphaNonpremultiplied)
        let alphaIndex = alphaFirst ? 0 : 3
        let colorIndexes = alphaFirst ? [1, 2, 3] : [0, 1, 2]
        for y in inset..<(rep.pixelsHigh - inset) {
            let row = data + y * rep.bytesPerRow
            for x in inset..<(rep.pixelsWide - inset) {
                let pixel = row + x * 4
                let alpha = Int(pixel[alphaIndex])
                if alpha == 255 { continue }
                for index in colorIndexes {
                    let value = Int(pixel[index])
                    let solid = premultiplied ? value + 255 - alpha : (value * alpha + 255 * (255 - alpha)) / 255
                    pixel[index] = UInt8(min(255, solid))
                }
                pixel[alphaIndex] = 255
            }
        }
    }
}
