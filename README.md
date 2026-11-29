<p align="center">
  <img src="docs/icon.png" width="112" alt="Mixfox icon">
</p>

<h1 align="center">Mixfox</h1>

<p align="center">
  Per-app volume for macOS, in the menu bar. No audio driver.<br>
  <a href="https://mixfox.enricofranke.com/">mixfox.enricofranke.com</a>
</p>

<p align="center">
  <img src="docs/screenshot.png" width="340" alt="The Mixfox menu: output and input device with their volume, and one volume slider per app">
</p>

macOS has one volume for everything. Mixfox gives every app its own slider, so you can turn a call down while a video keeps playing, or mute one app without touching the rest.

## What it does

- A volume slider and a mute button for every app that plays sound
- Output and input device, and their volume, in the same menu
- Remembers the volume you set for each app
- Installs nothing into the system: no audio driver, no virtual device. Your output device stays what it is.
- If Mixfox quits or crashes, every app is back at its normal volume
- English and German

## Requirements

macOS 14.2 or later. Developed and tested on macOS 26 on Apple silicon. The download also contains an Intel build, which is untested.

## Install

With [Homebrew](https://brew.sh):

```sh
brew install --cask enricofranke/tap/mixfox
```

Or [download Mixfox.zip](https://github.com/enricofranke/mixfox/releases/latest/download/Mixfox.zip), unpack it and move `Mixfox.app` to your Applications folder. The app is signed with a Developer ID and notarized by Apple.

Or build it yourself, which needs Xcode and takes about a minute:

```sh
git clone https://github.com/enricofranke/mixfox.git
cd mixfox
./build.sh install
```

Start Mixfox and look for the slider icon in the menu bar. If the menu bar is full and the icon ends up hidden behind the notch, open Mixfox again (Spotlight, Finder or `open -a Mixfox`): while it is running, that shows the same mixer as a small window.

On the first start macOS asks whether Mixfox may record system audio. That permission is what allows one app to take over the sound of another. Mixfox records nothing and stores nothing; it passes the audio straight on to your speakers at the volume you set.

To remove it: quit Mixfox and move `Mixfox.app` to the Trash, or run `brew uninstall --cask mixfox`.

## How it works

Mixfox uses Core Audio process taps, which macOS has had since 14.2. For every app you turn down it:

1. creates a tap on the app's audio processes. The tap mutes the app's own output, but only while someone is reading it.
2. creates a private aggregate device made of the app's output device plus that tap.
3. copies the tapped audio to the output device on the audio thread, multiplied by the gain from the slider.

Apps at 100% are not touched at all. Helper processes, such as a browser's audio service or the hosts a call app starts, count towards the app that owns them. Two minutes after an app goes quiet its tap is removed again, so the Mac can still go to sleep on its own.

## Good to know

- While an app is turned down, macOS shows its audio recording indicator. That is the tap.
- An app you turned down plays about one audio buffer later than it otherwise would.
- The sliders only turn apps down. There is no boost above 100%.
- When a turned-down app starts playing after more than two minutes of silence, a brief moment can come through at full volume before the tap is back.
- Mixfox uses two private macOS calls: one to check the audio permission, one to find the app a helper process belongs to. That rules out the Mac App Store.
- Not tested on Intel Macs. Bluetooth headsets in call mode (mono output) are handled in the code but untested.

## Development

```
Sources/Mixfox/
  CoreAudioHelpers.swift   property access, devices, audio processes
  TapSession.swift         one app's tap, aggregate device and render function
  Mixer.swift              app grouping, settings, which taps should exist
  MixfoxApp.swift          the menu
  Permission.swift         system audio recording permission
  Tools.swift              self-test and screenshot modes
```

`./build.sh` builds `build/Mixfox.app`. If the keychain holds an Apple Development or Developer ID certificate, the app is signed with it and keeps its audio permission across rebuilds. Without one it is signed ad hoc and macOS asks again after every build.

Two modes help when changing the audio code:

```sh
# Tap one process, play it back at half volume, write what the audio thread saw
open -n -W build/Mixfox.app --args --selftest <pid> /tmp/report.txt

# Render the menu to a PNG without touching any audio ("demo" uses made-up devices and apps)
open -n -W build/Mixfox.app --args --snapshot /tmp/menu.png demo
```

The running app logs when taps start and stop to `~/Library/Logs/Mixfox.log`.

`tools/release.sh` makes the download: a universal build, signed with a Developer ID and notarized. The website in `site/` is plain HTML and CSS, served by Cloudflare; `npx wrangler deploy` publishes it.

## License

[MIT](LICENSE)
