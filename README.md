# MonitorSound

A small macOS menu bar app for monitor speakers on Apple Silicon Macs.

- **Pick the audio output** from a list that shows how each device is connected (Built-in, HDMI,
  DisplayPort, Bluetooth…), so two monitors with the same name are easy to tell apart.
- **Change the volume of the selected output.** macOS greys out the volume for HDMI and
  DisplayPort speakers; MonitorSound sets the monitor's own speaker volume over DDC/CI instead.
  Other outputs use the normal macOS volume.
- **Fix silent audio after sleep.** HDMI/DisplayPort audio often comes back silent after the Mac
  or the displays wake, until you switch outputs back and forth. MonitorSound does that switch
  for you and returns to the output you last chose.

## Requirements

- Mac with Apple Silicon (M1 or later). DDC on Intel Macs uses a different API and isn't supported.
- macOS 13 Ventura or later.
- For monitor volume: a monitor that supports DDC/CI, with DDC/CI turned on in its on-screen menu.

## Install

Build from source (needs Xcode or the Xcode command line tools):

```bash
git clone https://github.com/techfusionltd/MonitorSound.git
cd MonitorSound
scripts/build-app.sh --install
open /Applications/MonitorSound.app
```

The build is ad-hoc signed. Turn on **Launch at Login** from the app's menu to keep it running.

## Using it

Click the speaker icon in the menu bar:

- **Output** lists every output with its connection type; click one to switch to it.
- **Volume** controls the selected output. For monitor speakers the slider talks to the monitor;
  if the monitor doesn't answer DDC, the header says so.
- **Reconnect Audio Now** re-opens the current output if it has gone silent.
- **Restore Output After Wake** (on by default) re-opens HDMI/DisplayPort audio after wake and
  switches back to the output you last chose, even if macOS moved to another one while the
  displays were asleep.

You can hide the macOS Sound menu (System Settings → Control Center → Sound) and use this instead.

### Command line

The app binary has a few helpers for troubleshooting:

```bash
/Applications/MonitorSound.app/Contents/MacOS/MonitorSound --list
/Applications/MonitorSound.app/Contents/MacOS/MonitorSound --set-volume <serial> 30
/Applications/MonitorSound.app/Contents/MacOS/MonitorSound --reconnect
```

`--list` shows the audio outputs, the monitors found over DDC, their serials and current volume.

## How it works

- **Matching speakers to monitors.** macOS gives a monitor's audio device the same UID as the
  display's EDID UUID, so the selected output can be tied to the right display even when both are
  called the same thing.
- **DDC on Apple Silicon** goes through the private `IOAVService` I2C calls on each external
  `DCPAVServiceProxy`. On M1 Pro/Max MacBook Pros the built-in HDMI port sits behind an MCDP29xx
  bridge that forwards DDC on I2C address `0xB7` instead of `0x37`.
- **Wake fix.** After a wake, MonitorSound waits for the display link, switches to another output
  for half a second and back. Output changes macOS makes while the displays are asleep, or because a
  device disappeared, are not treated as your choice.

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
