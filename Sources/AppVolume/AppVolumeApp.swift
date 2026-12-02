import SwiftUI

@main
struct AppVolumeApp: App {
    @StateObject private var mixer = Mixer()

    var body: some Scene {
        MenuBarExtra("App Volume", systemImage: "slider.horizontal.3") {
            MixerView().environmentObject(mixer)
        }
        .menuBarExtraStyle(.window)
    }
}

struct MixerView: View {
    @EnvironmentObject var mixer: Mixer

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("App Volume").font(.headline)

            if mixer.permission == .denied {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Allow AppVolume under System Audio Recording to control app volumes.")
                        .font(.caption)
                    HStack {
                        Button("Open Settings") { AudioCapturePermission.openSettings() }
                        Button("Check again") { mixer.recheckPermission() }
                    }
                }
                .padding(8)
                .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
            }

            if mixer.apps.isEmpty {
                Text("No apps using audio yet.").foregroundStyle(.secondary).font(.callout)
            } else {
                ScrollView {
                    VStack(spacing: 12) {
                        ForEach(mixer.apps) { AppRow(app: $0) }
                    }
                }
                // A ScrollView has no ideal height in a MenuBarExtra window, so size it explicitly.
                .frame(height: min(CGFloat(mixer.apps.count) * 62, 440))
            }

            Divider()
            HStack {
                Button("Reset all") { mixer.resetAll() }
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }
            }
        }
        .padding(12)
        .frame(width: 340)
    }
}

struct AppRow: View {
    @EnvironmentObject var mixer: Mixer
    let app: AudioApp

    var body: some View {
        let s = mixer.setting(for: app.id)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if let icon = app.icon {
                    Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                } else {
                    Image(systemName: "app").frame(width: 18, height: 18)
                }
                Text(app.name).lineLimit(1)
                if app.isPlaying {
                    Circle().fill(.green).frame(width: 6, height: 6).help("Playing")
                }
                Spacer()
                Menu {
                    Button("System default") { mixer.setDevice(nil, for: app.id) }
                    Divider()
                    ForEach(mixer.devices) { device in
                        Button(device.name) { mixer.setDevice(device.uid, for: app.id) }
                    }
                } label: {
                    Text(deviceName(s.deviceUID)).font(.caption)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            HStack(spacing: 6) {
                Button { mixer.toggleMute(app.id) } label: {
                    Image(systemName: s.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .frame(width: 18)
                }
                .buttonStyle(.borderless)
                Slider(value: Binding(get: { Double(s.muted ? 0 : s.volume) },
                                      set: { mixer.setVolume(Float($0), for: app.id) }),
                       in: 0...2)
                Button("\(Int((s.muted ? 0 : s.volume) * 100))%") { mixer.reset(app.id) }
                    .buttonStyle(.borderless)
                    .monospacedDigit()
                    .frame(width: 44, alignment: .trailing)
                    .help("Reset to 100%")
            }
            if let error = mixer.errors[app.id] {
                Text(error).font(.caption2).foregroundStyle(.red)
            }
        }
    }

    private func deviceName(_ uid: String?) -> String {
        guard let uid else { return "Default output" }
        return mixer.devices.first { $0.uid == uid }?.name ?? "Missing device"
    }
}
