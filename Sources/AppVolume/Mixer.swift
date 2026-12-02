import AppKit
import CoreAudio
import Foundation

struct AppSetting: Codable, Equatable {
    var volume: Float = 1
    var muted = false
    /// nil = follow the system default output.
    var deviceUID: String?

    var isPassthrough: Bool { !muted && volume == 1 && deviceUID == nil }
}

struct AudioApp: Identifiable {
    let id: String          // bundle id, or "pid:<n>"
    let name: String
    let icon: NSImage?
    let processObjects: Set<AudioObjectID>
    let isPlaying: Bool
}

@MainActor
final class Mixer: ObservableObject {
    @Published private(set) var apps: [AudioApp] = []
    @Published private(set) var devices: [OutputDevice] = []
    @Published private(set) var settings: [String: AppSetting] = [:]
    @Published private(set) var errors: [String: String] = [:]
    @Published private(set) var permission: AudioCapturePermission.State = .unknown

    private var taps: [String: AppTap] = [:]
    private var defaultUID: String?
    private var timer: Timer?
    private let defaultsKey = "appSettings"

    init() {
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let saved = try? JSONDecoder().decode([String: AppSetting].self, from: data) {
            settings = saved
        }
        permission = AudioCapturePermission.preflight()
        if permission != .granted {
            AudioCapturePermission.request { [weak self] granted in
                self?.permission = granted ? .granted : .denied
                self?.refresh()
            }
        }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.taps.removeAll() }
        }
    }

    // MARK: Settings

    func setting(for id: String) -> AppSetting { settings[id] ?? AppSetting() }

    func setVolume(_ value: Float, for id: String) {
        var s = setting(for: id)
        s.volume = abs(value - 1) < 0.03 ? 1 : value   // snap to 100% so the tap can be released
        s.muted = false
        update(id, s)
    }

    func toggleMute(_ id: String) {
        var s = setting(for: id)
        s.muted.toggle()
        update(id, s)
    }

    func setDevice(_ uid: String?, for id: String) {
        var s = setting(for: id)
        s.deviceUID = uid
        update(id, s)
    }

    func reset(_ id: String) { update(id, AppSetting()) }

    func resetAll() {
        for id in Array(settings.keys) { update(id, AppSetting()) }
    }

    func recheckPermission() {
        permission = AudioCapturePermission.preflight()
        refresh()
    }

    private func update(_ id: String, _ s: AppSetting) {
        if s.isPassthrough { settings[id] = nil } else { settings[id] = s }
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
        apply(id)
    }

    // MARK: Discovery

    func refresh() {
        devices = OutputDevice.all()
        let newDefault = CA.defaultOutputDeviceUID()
        let defaultChanged = newDefault != defaultUID
        defaultUID = newDefault

        let myPID = getpid()
        var groups: [String: (name: String, icon: NSImage?, objects: Set<AudioObjectID>, playing: Bool, regular: Bool)] = [:]

        for proc in AudioProcess.all() where proc.pid != myPID {
            let owner = Responsibility.responsiblePID(for: proc.pid)
            guard owner != myPID else { continue }
            let app = NSRunningApplication(processIdentifier: owner) ?? NSRunningApplication(processIdentifier: proc.pid)
            let key = app?.bundleIdentifier ?? proc.bundleID ?? "pid:\(proc.pid)"
            var g = groups[key] ?? (name: app?.localizedName ?? proc.bundleID ?? "PID \(proc.pid)",
                                    icon: app?.icon, objects: [], playing: false,
                                    regular: app?.activationPolicy == .regular)
            g.objects.insert(proc.objectID)
            g.playing = g.playing || proc.isPlaying
            groups[key] = g
        }

        apps = groups
            .filter { $0.value.regular || $0.value.playing || settings[$0.key] != nil }
            .map { AudioApp(id: $0.key, name: $0.value.name, icon: $0.value.icon,
                            processObjects: $0.value.objects, isPlaying: $0.value.playing) }
            .sorted { ($0.isPlaying ? 0 : 1, $0.name.lowercased()) < ($1.isPlaying ? 0 : 1, $1.name.lowercased()) }

        // Drop taps for apps that went away, then (re)apply every app with a setting.
        for id in taps.keys where !apps.contains(where: { $0.id == id }) {
            taps[id] = nil
        }
        for app in apps where settings[app.id] != nil || taps[app.id] != nil {
            if defaultChanged { taps[app.id] = nil }
            apply(app.id)
        }
    }

    // MARK: Taps

    private func apply(_ id: String) {
        guard let app = apps.first(where: { $0.id == id }) else { taps[id] = nil; return }
        let s = setting(for: id)
        guard !s.isPassthrough else { taps[id] = nil; errors[id] = nil; return }
        guard permission != .denied else {
            taps[id] = nil
            errors[id] = "Audio capture permission is off"
            return
        }

        let wanted = s.deviceUID.flatMap { uid in devices.contains { $0.uid == uid } ? uid : nil } ?? defaultUID
        guard let outputUID = wanted else { errors[id] = "No output device"; return }
        let gain: Float = s.muted ? 0 : s.volume

        if let tap = taps[id], tap.outputUID == outputUID, tap.processObjects == app.processObjects {
            tap.gain = gain
            return
        }
        taps[id] = nil
        do {
            taps[id] = try AppTap(processObjects: app.processObjects, outputUID: outputUID, gain: gain)
            errors[id] = nil
        } catch {
            errors[id] = error.localizedDescription
        }
    }
}
