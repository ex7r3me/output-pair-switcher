# UMC Output Switcher

<img src="Assets/AppIcon.png" alt="UMC Output Switcher icon" width="128" height="128">

A native, menu-bar-only macOS app for switching a compatible audio interface's preferred stereo output. The Behringer UMC404HD defaults are:

- **Headphones:** channels 1/2
- **Speakers:** channels 3/4

It updates and verifies both the preferred stereo channels and the preferred speaker layout, matching the configuration written by Audio MIDI Setup. It automatically notices device connection/disconnection and external changes to either setting.

## Build

Requirements: macOS 13 or later and Swift 6 or later via Xcode Command Line Tools or Xcode. The script builds for the Mac's native architecture. GitHub Actions checks the app bundle on both Apple Silicon and Intel macOS runners.

```sh
./scripts/build-app.sh
```

The app is created at `outputs/UMC Output Switcher.app` and ad-hoc signed. Copy it to `/Applications` if desired, then open it. For distribution without Gatekeeper warnings, use Developer ID signing and notarization.

## Use

Click the speaker/headphone icon in the menu bar and choose an output pair. The optional global shortcut **Control–Option–Command–U** toggles the pair and can be disabled from the menu. It uses macOS's global hot-key API and requires no Accessibility permission.

Open **Output Settings…** to select a connected interface and choose the left and right channel for each preset. The two assignments must differ, and left and right within a preset must be different channels. Saving remembers the selection and channel assignments for that interface. Choose a preset to apply it to playback.

The interface must expose at least three output channels and allow Core Audio to edit both stereo channels and speaker layout. Select that interface in **System Settings → Sound → Output** for normal macOS playback. The app requests no microphone, audio recording, Accessibility, or network permission.

For troubleshooting from Terminal, the executable inside the app supports `--diagnose`, `--set-headphones`, and `--set-speakers`. Each command prints the driver's readback value.

## Important DAW limitation

The Core Audio preferred stereo pair affects apps that use the device's default stereo output. A DAW such as Bitwig, Logic, or Ableton may explicitly route tracks/master output to named hardware channels. That explicit routing overrides this preference, so change the DAW's master/output routing (or use DAW presets) in that case.

## Troubleshooting

- If the app says the property is unsupported or read-only, the installed Behringer driver/firmware does not expose the same setting programmatically. Audio MIDI Setup may still be able to change it through a driver-specific path.
- If no device is found, connect and power on the interface, then reopen **Output Settings…** or choose **Rescan Audio Devices**.
- If the shortcut is already taken, the app leaves it disabled; menu switching still works.

## App icon

The icon source is `scripts/draw-app-icon.swift`. To regenerate the master image, run `swift scripts/draw-app-icon.swift Assets/AppIcon.png` from the repository root. The build script packages the image at macOS icon sizes.
