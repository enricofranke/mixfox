import AppKit
import CoreAudio
import SwiftUI

@main
struct MixfoxApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ObservedObject private var mixer = Mixer.shared

    var body: some Scene {
        MenuBarExtra("Mixfox", systemImage: "slider.horizontal.3") {
            MixerView().environmentObject(mixer)
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Posted by a second launch so the running instance shows its window.
    private static let showNotification = Notification.Name("ai.ezfox.mixfox.show")
    private var window: NSWindow?

    /// Opening the app again while it runs shows the mixer as a window. The menu bar icon
    /// can end up hidden behind the notch when the menu bar is full.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return false
    }

    private func showWindow() {
        if window == nil {
            let controller = NSHostingController(rootView: MixerView().environmentObject(Mixer.shared))
            controller.sizingOptions = [.preferredContentSize]
            let window = NSWindow(contentViewController: controller)
            window.title = "Mixfox"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.level = .floating
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        Log.write("window shown")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        if let index = args.firstIndex(of: "--selftest"), args.count > index + 2, let pid = pid_t(args[index + 1]) {
            SelfTest.run(pid: pid, outPath: args[index + 2], deviceName: args.count > index + 3 ? args[index + 3] : nil)
            return
        }
        if let index = args.firstIndex(of: "--snapshot-frames"), args.count > index + 1 {
            let scale = args.dropFirst(index + 2).compactMap { Double($0) }.first.map { CGFloat(min(max($0, 1), 8)) }
            Snapshot.runFrames(directory: args[index + 1], scale: scale)
            return
        }
        if let index = args.firstIndex(of: "--snapshot"), args.count > index + 1 {
            let scale = args.dropFirst(index + 2).compactMap { Double($0) }.first.map { CGFloat(min(max($0, 1), 8)) }
            Snapshot.run(path: args[index + 1], demo: args.contains("demo"), scale: scale)
            return
        }
        if let bundleID = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).count > 1 {
            DistributedNotificationCenter.default().postNotificationName(Self.showNotification, object: nil,
                                                                         userInfo: nil, deliverImmediately: true)
            NSApp.terminate(nil)
            return
        }
        DistributedNotificationCenter.default().addObserver(forName: Self.showNotification, object: nil,
                                                            queue: .main) { [weak self] _ in
            self?.showWindow()
        }
        Mixer.shared.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        Mixer.shared.shutdown()
    }
}

// User-facing text is written in English and used as the lookup key; translations live in
// Resources/<language>.lproj/Localizable.strings.

struct MixerView: View {
    @EnvironmentObject private var mixer: Mixer

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if mixer.permission != .authorized {
                PermissionBanner()
            }

            DeviceSection(title: "Output",
                          symbol: mixer.outputMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                          devices: mixer.outputs,
                          selection: Binding(get: { mixer.defaultOutput }, set: { mixer.setDefaultOutput($0) }),
                          volume: mixer.outputVolume.map { value in
                              Binding(get: { value }, set: { mixer.setOutputVolume($0) })
                          },
                          symbolAction: { mixer.toggleOutputMute() })

            DeviceSection(title: "Input",
                          symbol: "mic.fill",
                          devices: mixer.inputs,
                          selection: Binding(get: { mixer.defaultInput }, set: { mixer.setDefaultInput($0) }),
                          volume: mixer.inputVolume.map { value in
                              Binding(get: { value }, set: { mixer.setInputVolume($0) })
                          },
                          symbolAction: nil)

            Divider()

            SectionTitle("Apps")
            if mixer.rows.isEmpty {
                Text("No app is playing audio right now.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(mixer.rows) { row in
                    AppRowView(row: row)
                }
            }

            Divider()

            HStack {
                Toggle("Launch at login", isOn: Binding(get: { mixer.launchAtLogin },
                                                        set: { mixer.launchAtLogin = $0 }))
                    .toggleStyle(.checkbox)
                    .font(.callout)
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
                    .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 340)
    }
}

private struct SectionTitle: View {
    let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
    }
}

private struct PermissionBanner: View {
    @EnvironmentObject private var mixer: Mixer

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Mixfox is not allowed to tap app audio yet")
                .font(.callout.weight(.semibold))
            Text("Without the System Audio Recording permission the app sliders have no effect. Nothing is recorded or stored.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if mixer.permission == .denied {
                Button("Open System Settings") { mixer.openPrivacySettings() }
                    .controlSize(.small)
            } else {
                Button("Allow") { mixer.requestPermission() }
                    .controlSize(.small)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct DeviceSection: View {
    let title: LocalizedStringKey
    let symbol: String
    let devices: [AudioDevice]
    let selection: Binding<AudioDeviceID>
    let volume: Binding<Double>?
    let symbolAction: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionTitle(title)
            Picker(title, selection: selection) {
                if !devices.contains(where: { $0.id == selection.wrappedValue }) {
                    Text("No device").tag(selection.wrappedValue)
                }
                ForEach(devices) { device in
                    Text(verbatim: device.name).tag(device.id)
                }
            }
            .labelsHidden()

            HStack(spacing: 8) {
                if let symbolAction {
                    Button(action: symbolAction) { symbolImage }
                        .buttonStyle(.borderless)
                        .help(Text("Mute"))
                } else {
                    symbolImage
                }
                if let volume {
                    Slider(value: volume, in: 0...1)
                    Text(verbatim: percent(volume.wrappedValue))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 38, alignment: .trailing)
                } else {
                    Text("Volume is set on the device itself")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
        }
    }

    private var symbolImage: some View {
        Image(systemName: symbol)
            .foregroundStyle(.secondary)
            .frame(width: 20)
    }
}

private struct AppRowView: View {
    @EnvironmentObject private var mixer: Mixer
    let row: Mixer.AppRow

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if let icon = mixer.icon(for: row.id) {
                    Image(nsImage: icon).resizable()
                } else {
                    Image(systemName: "app.dashed").resizable().foregroundStyle(.secondary)
                }
            }
            .frame(width: 26, height: 26)
            .opacity(row.playing ? 1 : 0.5)

            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(verbatim: row.name)
                        .font(.callout)
                        .lineLimit(1)
                        .foregroundStyle(row.playing ? .primary : .secondary)
                    if row.failed {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .help(Text("This app's audio could not be tapped. It keeps playing unchanged."))
                    }
                    Spacer()
                    Text(verbatim: row.muted ? String(localized: "muted") : percent(row.volume))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(value: Binding(get: { row.volume }, set: { mixer.setVolume(row.id, $0) }), in: 0...1)
                    .controlSize(.small)
                    .opacity(row.muted ? 0.5 : 1)
            }

            Button { mixer.toggleMute(row.id) } label: {
                Image(systemName: row.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .frame(width: 20)
            }
            .buttonStyle(.borderless)
            .help(row.muted ? Text("Unmute") : Text("Mute"))
        }
    }
}

private func percent(_ value: Double) -> String {
    value.formatted(.percent.precision(.fractionLength(0)))
}
