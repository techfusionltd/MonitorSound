# MonitorSound

<img width="344" height="360" alt="Snapzy_clipboard_B9D2FEC8-9355-4F92-B6B5-84A54014307A" src="https://github.com/user-attachments/assets/73dfb6bc-6b01-40f9-88a7-c6e7a4113c28" />


A small macOS menu bar app for monitor speakers on Apple Silicon Macs.

- **Pick the audio output** from a list that shows how each device is connected (Built-in, HDMI,
  DisplayPort, Bluetooth…), so two monitors with the same name are easy to tell apart.
- **Change the volume of the selected output.** macOS greys out the volume for HDMI and
  DisplayPort speakers; MonitorSound sets the monitor's own speaker volume over DDC/CI instead.
  Other outputs use the normal macOS volume.
- **Fix silent monitor audio.** HDMI/DisplayPort audio sometimes gets stuck: you switch to a
  monitor (or the Mac wakes) and there's no sound, and videos freeze. MonitorSound detects the
  stuck output and revives it, and after wake it returns to the output you last chose.

## Requirements

- Mac with Apple Silicon (M1 or later). DDC on Intel Macs uses a different API and isn't supported.
- macOS 13 Ventura or later.
- For monitor volume: a monitor that supports DDC/CI, with DDC/CI turned on in its on-screen menu.

## Install

### From a release

1. Download `MonitorSound-<version>.zip` from the
   [latest release](https://github.com/techfusionltd/MonitorSound/releases/latest).
2. Unzip it and move `MonitorSound.app` to `/Applications`.
3. The app isn't notarized, so macOS blocks it the first time. Right-click the app and choose
   **Open**, or run:

   ```bash
   xattr -dr com.apple.quarantine /Applications/MonitorSound.app
   ```

### From source

Needs Xcode or the Xcode command line tools:

```bash
git clone https://github.com/techfusionltd/MonitorSound.git
cd MonitorSound
scripts/build-app.sh --install
open /Applications/MonitorSound.app
```

Either way, turn on **Launch at Login** from the app's menu to keep it running.

## Using it

Click the speaker icon in the menu bar:

- **Sound** controls the selected output's volume. For monitor speakers the slider talks to the
  monitor; if the monitor doesn't answer DDC, a note under the slider says so.
- **Output** lists every output with its connection type; click one to switch to it. Whenever a
  monitor becomes the output (from here, System Settings or the Sound menu), MonitorSound checks
  that it actually plays and revives it if it's stuck. Clicking the current monitor again does
  the same check.
- **Restore Output After Wake** (on by default) switches back to the output you last chose after
  wake, even if macOS moved to another one while the displays were asleep.

You can hide the macOS Sound menu (System Settings → Control Center → Sound) and use this instead.

### Command line

The app binary has a few helpers for troubleshooting:

```bash
/Applications/MonitorSound.app/Contents/MacOS/MonitorSound --list
/Applications/MonitorSound.app/Contents/MacOS/MonitorSound --set-volume <serial> 30
/Applications/MonitorSound.app/Contents/MacOS/MonitorSound --select HDMI
/Applications/MonitorSound.app/Contents/MacOS/MonitorSound --check
```

`--list` shows the audio outputs, the monitors found over DDC, their serials and current volume.
`--select` switches output by connection type or UID, the same way the menu does.
`--check` tells you whether the current output is playing and revives it if it's stuck.

## How it works

- **Matching speakers to monitors.** macOS gives a monitor's audio device the same UID as the
  display's EDID UUID, so the selected output can be tied to the right display even when both are
  called the same thing.
- **DDC on Apple Silicon** goes through the private `IOAVService` I2C calls on each external
  `DCPAVServiceProxy`. On M1 Pro/Max MacBook Pros the built-in HDMI port sits behind an MCDP29xx
  bridge that forwards DDC on I2C address `0xB7` instead of `0x37`.
- **Stuck display audio.** A stuck HDMI/DisplayPort output is still listed and selectable, but
  macOS can't start it (`kAudioHardwareNotRunningError`), so apps play into nothing and videos
  wait forever for the audio clock. Switching to another output and back doesn't fix it.
  MonitorSound checks the output by starting a silent audio callback; if no audio cycle arrives,
  it changes the device's sample rate and back (48 kHz → 44.1 kHz → 48 kHz), which makes the
  driver set the link up again. The check gives up after 0.3 s, because starting a stuck device
  can block for about 10 seconds before it fails.
- **Reviving before switching.** A monitor tends to get stuck a few seconds after apps stop using
  it. An app that opens a stuck device (Chrome, for one) stalls and doesn't recover, and YouTube
  gives up on the video, so MonitorSound gets a monitor ready *before* switching to it. Switches
  take up to about a second when the monitor needs reviving. MonitorSound never touches the
  other monitors' audio, because starting audio on one display can silence the one that's playing.
- **After wake**, MonitorSound waits for the display link, returns to the output you last chose
  and runs the same check. Output changes macOS makes while the displays are asleep, or because
  a device disappeared, are not treated as your choice.

## Troubleshooting

- **"no DDC response"**: turn on DDC/CI in the monitor's menu. Some monitors only expose
  volume over DDC on certain inputs, and some docks and adapters block DDC.
- **Volume changes the wrong monitor**: run `--list` and check that the HDMI and DisplayPort
  entries show different serials.

## Building and testing

```bash
swift build
swift test
```

Sources:

- `Sources/MonitorSoundCore`: DDC packets, monitor discovery and Core Audio helpers.
- `Sources/MonitorSound`: the menu bar app.

## Credits

- [m1ddc](https://github.com/waydabber/m1ddc) (MIT), whose source showed the MCDP29xx `0xB7`
  address for the M1 Pro/Max HDMI port.
- [MonitorControl](https://github.com/MonitorControl/MonitorControl) for documenting DDC on Apple Silicon.

## License

[MIT](LICENSE)

## Copyright
Copyright © 2026 [Techfusion Company Limited](https://tf.io.vn)
