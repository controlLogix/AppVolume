# AppVolume

A small macOS menu-bar app for per-app sound control: volume (0–200%), mute and output device
for each app, with no virtual audio driver to install.

## How it works

It uses Core Audio process taps (macOS 14.2+). When you move an app away from 100% or give it
its own output device, AppVolume:

1. creates a private process tap on all of that app's audio processes (helpers are grouped
   under the app the user sees, e.g. every Chrome renderer counts as Chrome), with
   `muteBehavior = .mutedWhenTapped` so the app's own output is silenced;
2. creates a private aggregate device with the chosen output device and that tap;
3. copies the tapped audio to the output with the gain applied, in a real-time IO proc.

At 100% on the default output the tap is removed, so the app plays natively with no added
latency. Private taps and aggregate devices disappear with the process, so a crash never leaves
an app muted. Settings are saved per app and reapplied when it starts playing again.

## Requirements

- macOS 14.4 or later
- Swift 5.9+ toolchain (Xcode or Command Line Tools)

## Build and install

```bash
./build.sh            # builds build/AppVolume.app (ad-hoc signed)
./build.sh --install  # also copies it to ~/Applications
```

On first use macOS asks for **System Audio Recording** permission (System Settings → Privacy &
Security). Because the build is ad-hoc signed, macOS may ask again after a rebuild.

To start it at login:

```bash
osascript -e 'tell application "System Events" to make login item at end with properties {path:"'"$HOME"'/Applications/AppVolume.app", hidden:false}'
```

## Limits

- Volumes above 100% are hard-clipped, so 200% can distort on loud material.
- The tap is a stereo mixdown, played on the first two channels of the output device.
- Helper processes are mapped to their app with the private
  `responsibility_get_pid_responsible_for_pid`; the permission check uses the private TCC
  framework. Both are looked up at run time and degrade gracefully if missing.

## Layout

| File | Purpose |
|---|---|
| `Sources/AppVolume/AppTap.swift` | Tap, aggregate device and real-time gain/copy |
| `Sources/AppVolume/Mixer.swift` | App discovery, settings, default-device changes |
| `Sources/AppVolume/AppVolumeApp.swift` | Menu-bar UI (SwiftUI `MenuBarExtra`) |
| `Sources/AppVolume/CoreAudioHelpers.swift` | Core Audio property helpers, devices, processes, permission |
| `build.sh`, `Info.plist` | App bundle assembly and signing |

## License

MIT. See [LICENSE](LICENSE).
