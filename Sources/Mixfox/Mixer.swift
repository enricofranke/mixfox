import AppKit
import CoreAudio
import Foundation
import ServiceManagement

@_silgen_name("responsibility_get_pid_responsible_for_pid")
private func responsibility_get_pid_responsible_for_pid(_ pid: pid_t) -> pid_t

enum Log {
    private static let url = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Logs/Mixfox.log")
    private static let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func write(_ message: String) {
        let line = "\(formatter.string(from: Date())) \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        if let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int, size > 1_000_000 {
            try? FileManager.default.removeItem(at: url)
        }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }
}

/// Everything the menu shows and the taps that make the per-app sliders work. Main thread only.
final class Mixer: ObservableObject {
    static let shared = Mixer()

    struct AppRow: Identifiable, Equatable {
        let id: String
        var name: String
        var volume: Double
        var muted: Bool
        var playing: Bool
        var failed: Bool
    }

    private struct AppSetting: Codable, Equatable {
        var volume: Double = 1
        var muted = false
        var adjusted: Bool { muted || volume < 0.995 }
        /// Squared taper: half-way on the slider is about half as loud.
        var gain: Float { muted ? 0 : Float(volume * volume) }
    }

    private struct Owner {
        let key: String
        let name: String
        let icon: NSImage?
    }

    private struct Group {
        var name: String
        var objects: [AudioObjectID] = []
        var running = false
        var devices: [AudioDeviceID] = []
    }

    @Published private(set) var rows: [AppRow] = []
    @Published private(set) var outputs: [AudioDevice] = []
    @Published private(set) var inputs: [AudioDevice] = []
    @Published private(set) var defaultOutput = unknownObject
    @Published private(set) var defaultInput = unknownObject
    @Published private(set) var outputVolume: Double?
    @Published private(set) var inputVolume: Double?
    @Published private(set) var outputMuted = false
    @Published private(set) var permission = AudioCapturePermission.Status.unknown

    /// Snapshot mode: show the UI without asking for permission or touching any app.
    var dryRun = false

    /// How long a tap stays up after its app went quiet. Keeping it forever would hold the
    /// output device open and stop the Mac from going to sleep on its own.
    private let linger: TimeInterval = 120
    private let settingsKey = "apps"

    private var settings: [String: AppSetting] = [:]
    private var icons: [String: NSImage] = [:]
    private var owners: [pid_t: Owner?] = [:]
    private var lastActive: [String: Date] = [:]
    private var sessions: [String: TapSession] = [:]
    private var failures: [String: (count: Int, retryAt: Date)] = [:]
    private var processListeners: [AudioObjectID: AudioObjectPropertyListenerBlock] = [:]
    private var timer: Timer?
    private var started = false

    // MARK: Lifecycle

    func start() {
        guard !started else { return }
        started = true
        loadSettings()
        permission = AudioCapturePermission.status
        Log.write("start, permission=\(permission.rawValue)")

        for selector in [kAudioHardwarePropertyDevices,
                         kAudioHardwarePropertyDefaultOutputDevice,
                         kAudioHardwarePropertyDefaultInputDevice,
                         kAudioHardwarePropertyProcessObjectList] {
            var address = addr(selector)
            AudioObjectAddPropertyListenerBlock(systemObject, &address, .main) { [weak self] _, _ in
                self?.refresh()
            }
        }

        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refresh()

        if permission == .unknown, !dryRun { requestPermission() }
    }

    /// Made-up devices and apps for screenshots. Never touches audio.
    func loadDemo() {
        dryRun = true
        permission = .authorized
        outputs = [AudioDevice(id: 1, uid: "demo-speakers", name: "MacBook Air Speakers"),
                   AudioDevice(id: 2, uid: "demo-headphones", name: "Headphones")]
        inputs = [AudioDevice(id: 3, uid: "demo-microphone", name: "MacBook Air Microphone")]
        defaultOutput = 2
        defaultInput = 3
        outputVolume = 0.8
        inputVolume = 0.6
        let apps: [(key: String, name: String, path: String, volume: Double, muted: Bool, playing: Bool)] = [
            ("com.hnc.Discord", "Discord", "/Applications/Discord.app", 1, true, false),
            ("com.apple.Music", "Music", "/System/Applications/Music.app", 0.65, false, true),
            ("com.apple.Safari", "Safari", "/Applications/Safari.app", 1, false, true),
            ("us.zoom.xos", "Zoom", "/Applications/zoom.us.app", 0.3, false, true),
        ]
        rows = apps.filter { FileManager.default.fileExists(atPath: $0.path) }.map { app in
            icons[app.key] = NSWorkspace.shared.icon(forFile: URL(fileURLWithPath: app.path).resolvingSymlinksInPath().path)
            return AppRow(id: app.key, name: app.name, volume: app.volume, muted: app.muted,
                          playing: app.playing, failed: false)
        }
    }

    /// Moves the demo rows, for the frames of an animation.
    func setDemo(zoom: Double, music: Double, discordMuted: Bool) {
        for index in rows.indices {
            switch rows[index].id {
            case "us.zoom.xos": rows[index].volume = zoom
            case "com.apple.Music": rows[index].volume = music
            case "com.hnc.Discord": rows[index].muted = discordMuted
            default: break
            }
        }
    }

    func shutdown() {
        for session in sessions.values { session.stop() }
        sessions.removeAll()
    }

    func requestPermission() {
        AudioCapturePermission.request { [weak self] granted in
            guard let self else { return }
            self.permission = granted ? .authorized : .denied
            Log.write("permission request: granted=\(granted)")
            self.refresh()
        }
    }

    func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: User actions

    func icon(for key: String) -> NSImage? { icons[key] }

    func setVolume(_ key: String, _ volume: Double) {
        var setting = settings[key] ?? AppSetting()
        setting.volume = min(1, max(0, volume))
        setting.muted = false
        apply(setting, to: key)
    }

    func toggleMute(_ key: String) {
        var setting = settings[key] ?? AppSetting()
        setting.muted.toggle()
        apply(setting, to: key)
    }

    private func apply(_ setting: AppSetting, to key: String) {
        settings[key] = setting
        saveSettings()
        failures[key] = nil
        if let index = rows.firstIndex(where: { $0.id == key }) {
            rows[index].volume = setting.volume
            rows[index].muted = setting.muted
        }
        if setting.adjusted, let session = sessions[key] {
            session.setGain(setting.gain)
        } else {
            refreshApps()
        }
    }

    func setDefaultOutput(_ device: AudioDeviceID) {
        CA.setDefaultDevice(device, outputScope)
        refresh()
    }

    func setDefaultInput(_ device: AudioDeviceID) {
        CA.setDefaultDevice(device, inputScope)
        refresh()
    }

    func setOutputVolume(_ volume: Double) {
        guard defaultOutput != unknownObject else { return }
        CA.setVolume(defaultOutput, outputScope, Float(volume))
        if volume > 0, outputMuted {
            CA.setMuted(defaultOutput, outputScope, false)
            outputMuted = false
        }
        outputVolume = volume
    }

    func setInputVolume(_ volume: Double) {
        guard defaultInput != unknownObject else { return }
        CA.setVolume(defaultInput, inputScope, Float(volume))
        inputVolume = volume
    }

    func toggleOutputMute() {
        guard defaultOutput != unknownObject else { return }
        CA.setMuted(defaultOutput, outputScope, !outputMuted)
        outputMuted = CA.isMuted(defaultOutput, outputScope)
    }

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                Log.write("launch at login: \(error.localizedDescription)")
            }
            objectWillChange.send()
        }
    }

    // MARK: Refresh

    func refresh() {
        if permission != .authorized {
            let current = AudioCapturePermission.status
            if current != permission { permission = current }
        }
        refreshDevices()
        refreshApps()
    }

    private func refreshDevices() {
        let newOutputs = CA.devices(outputScope)
        if newOutputs != outputs { outputs = newOutputs }
        let newInputs = CA.devices(inputScope)
        if newInputs != inputs { inputs = newInputs }

        let output = CA.defaultDevice(outputScope)
        if output != defaultOutput { defaultOutput = output }
        let input = CA.defaultDevice(inputScope)
        if input != defaultInput { defaultInput = input }

        publish(volume: CA.volumeSettable(output, outputScope) ? CA.volume(output, outputScope) : nil, to: \.outputVolume)
        publish(volume: CA.volumeSettable(input, inputScope) ? CA.volume(input, inputScope) : nil, to: \.inputVolume)
        let muted = output != unknownObject && CA.isMuted(output, outputScope)
        if muted != outputMuted { outputMuted = muted }
    }

    private func publish(volume: Float?, to keyPath: ReferenceWritableKeyPath<Mixer, Double?>) {
        let new = volume.map(Double.init)
        let old = self[keyPath: keyPath]
        switch (old, new) {
        case let (old?, new?) where abs(old - new) < 0.005: return
        case (nil, nil): return
        default: self[keyPath: keyPath] = new
        }
    }

    private func refreshApps() {
        let processes = CA.processes()
        syncProcessListeners(processes)

        let livePIDs = Set(processes.map(\.pid))
        owners = owners.filter { livePIDs.contains($0.key) }

        var groups: [String: Group] = [:]
        for process in processes {
            guard let owner = owner(of: process) else { continue }
            var group = groups[owner.key] ?? Group(name: owner.name)
            group.objects.append(process.objectID)
            if process.isRunningOutput {
                group.running = true
                group.devices.append(contentsOf: CA.outputDevices(ofProcess: process.objectID))
            }
            groups[owner.key] = group
            if icons[owner.key] == nil, let icon = owner.icon { icons[owner.key] = icon }
        }

        let now = Date()
        for (key, group) in groups where group.running {
            if lastActive[key] == nil { Log.write("playing: \(key) (\(group.name))") }
            lastActive[key] = now
        }

        // An app shows up once it has made a sound, or when it has a saved setting.
        var newRows: [AppRow] = []
        for (key, group) in groups {
            let setting = settings[key] ?? AppSetting()
            guard lastActive[key] != nil || setting.adjusted else { continue }
            newRows.append(AppRow(id: key,
                                  name: group.name,
                                  volume: setting.volume,
                                  muted: setting.muted,
                                  playing: group.running,
                                  failed: (failures[key]?.count ?? 0) >= 3))
        }
        newRows.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if newRows != rows { rows = newRows }

        guard !dryRun else { return }
        syncSessions(groups: groups, now: now)
    }

    private func syncSessions(groups: [String: Group], now: Date) {
        var wanted: [String: (config: TapSession.Config, gain: Float, name: String)] = [:]
        if permission == .authorized {
            for (key, group) in groups {
                guard let setting = settings[key], setting.adjusted,
                      let last = lastActive[key], now.timeIntervalSince(last) < linger else { continue }
                let existing = sessions[key]?.config
                // While the app is quiet it reports no device, so stay on the one we already use.
                let device = group.running ? targetDevice(for: group) : (existing?.deviceID ?? targetDevice(for: group))
                guard device != unknownObject, let uid = CA.deviceUID(device) else { continue }
                let config = TapSession.Config(processObjects: group.objects.sorted(),
                                               deviceID: device,
                                               deviceUID: uid,
                                               sampleRate: CA.sampleRate(device),
                                               outChannels: CA.channelCount(device, outputScope))
                wanted[key] = (config, setting.gain, group.name)
            }
        }

        for (key, session) in sessions where wanted[key] == nil {
            session.stop()
            sessions[key] = nil
            Log.write("tap stopped: \(key)")
        }

        for (key, want) in wanted {
            if let session = sessions[key] {
                if session.config == want.config, session.isAlive() {
                    session.setGain(want.gain)
                    continue
                }
                Log.write("tap rebuild: \(key) (\(session.config == want.config ? "stalled" : "config changed"))")
                session.stop()
                sessions[key] = nil
            }
            if let failure = failures[key], failure.retryAt > now { continue }
            do {
                let session = try TapSession(config: want.config, gain: want.gain, label: want.name)
                sessions[key] = session
                let format = session.tapFormat
                Log.write("tap started: \(key) objects=\(want.config.processObjects.count) device=\(CA.deviceName(want.config.deviceID) ?? "?") "
                    + "rate=\(Int(want.config.sampleRate)) outCh=\(want.config.outChannels) "
                    + "tap=\(Int(format.mSampleRate))Hz/\(format.mChannelsPerFrame)ch gain=\(want.gain)")
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self, weak session] in
                    guard let self, let session, self.sessions[key] === session else { return }
                    let stats = session.stats(reset: false)
                    Log.write("tap stats: \(key) callbacks=\(stats.callbacks) in=\(stats.inBuffers)buf out=\(stats.outBuffers)buf/\(stats.outChannels)ch "
                        + "frames=\(stats.frames) inPeak=\(stats.inPeak) outPeak=\(stats.outPeak)")
                    if stats.callbacks > 0 { self.failures[key] = nil }
                }
            } catch {
                let count = (failures[key]?.count ?? 0) + 1
                failures[key] = (count, now.addingTimeInterval(min(60, Double(count) * 5)))
                Log.write("tap failed: \(key): \(error)")
            }
        }
    }

    /// Play the app back where it was playing: its own device if it picked one, else the system output.
    private func targetDevice(for group: Group) -> AudioDeviceID {
        let system = CA.defaultDevice(outputScope)
        let used = group.devices.filter { device in
            guard CA.channelCount(device, outputScope) > 0, let uid = CA.deviceUID(device) else { return false }
            return !uid.hasPrefix(mixfoxUIDPrefix)
        }
        if used.isEmpty || used.contains(system) { return system }
        return used[0]
    }

    // MARK: Processes

    /// Helper processes (browser audio services, WebKit, Zoom's hosts) count towards the app that owns them.
    private func owner(of process: AudioProcess) -> Owner? {
        if let cached = owners[process.pid] { return cached }
        let owner = resolveOwner(process)
        owners[process.pid] = owner
        return owner
    }

    private func resolveOwner(_ process: AudioProcess) -> Owner? {
        let me = getpid()
        guard process.pid != me else { return nil }
        let responsible = responsibility_get_pid_responsible_for_pid(process.pid)
        guard responsible != me else { return nil }
        for pid in [responsible, process.pid] where pid > 0 {
            if let app = NSRunningApplication(processIdentifier: pid), let bundleID = app.bundleIdentifier {
                return Owner(key: bundleID, name: app.localizedName ?? bundleID, icon: app.icon)
            }
        }
        var path = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(process.pid, &path, UInt32(path.count))
        let name = length > 0 ? (String(cString: path) as NSString).lastPathComponent
                              : (process.bundleID ?? "PID \(process.pid)")
        return Owner(key: process.bundleID.flatMap { $0.isEmpty ? nil : $0 } ?? "proc:\(name)", name: name, icon: nil)
    }

    /// React the moment an app starts playing instead of waiting for the next timer tick.
    private func syncProcessListeners(_ processes: [AudioProcess]) {
        let current = Set(processes.map(\.objectID))
        for (object, block) in processListeners where !current.contains(object) {
            var address = addr(kAudioProcessPropertyIsRunningOutput)
            AudioObjectRemovePropertyListenerBlock(object, &address, .main, block)
            processListeners[object] = nil
        }
        for object in current where processListeners[object] == nil {
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.refreshApps() }
            var address = addr(kAudioProcessPropertyIsRunningOutput)
            if AudioObjectAddPropertyListenerBlock(object, &address, .main, block) == noErr {
                processListeners[object] = block
            }
        }
    }

    // MARK: Settings

    private func loadSettings() {
        guard let data = UserDefaults.standard.data(forKey: settingsKey),
              let decoded = try? JSONDecoder().decode([String: AppSetting].self, from: data) else { return }
        settings = decoded
    }

    private func saveSettings() {
        let kept = settings.filter { $0.value.adjusted }
        if let data = try? JSONEncoder().encode(kept) {
            UserDefaults.standard.set(data, forKey: settingsKey)
        }
    }
}
