<p align="center">
  <img src="docs/icon.png" width="112" alt="Mixfox icon">
</p>

<h1 align="center">Mixfox</h1>

<p align="center">
  <b>A volume mixer for your Mac, with a slider for every app.</b><br>
  Turn the call down and keep the video loud. In the menu bar, without an audio driver.
</p>

<p align="center">
  <a href="https://github.com/enricofranke/mixfox/releases/latest"><img src="https://img.shields.io/github/v/release/enricofranke/mixfox?style=flat-square&label=release&color=c4dd24" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-14.2%2B-c4dd24?style=flat-square" alt="macOS 14.2 or later">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/enricofranke/mixfox?style=flat-square&color=c4dd24" alt="MIT license"></a>
  <a href="https://github.com/enricofranke/mixfox/actions/workflows/build.yml"><img src="https://img.shields.io/github/actions/workflow/status/enricofranke/mixfox/build.yml?style=flat-square&label=build" alt="Build status"></a>
</p>

<p align="center">
  <a href="https://mixfox.enricofranke.com/"><b>Website</b></a> ·
  <a href="https://github.com/enricofranke/mixfox/releases/latest/download/Mixfox.zip"><b>Download</b></a> ·
  <a href="#install">Install</a> ·
  <a href="#how-it-works">How it works</a> ·
  <a href="https://mixfox.enricofranke.com/de/">Deutsch</a>
</p>

<p align="center">
  <img src="docs/demo.gif" width="400" alt="The Mixfox menu: Zoom is turned down to 30 percent, Music to 65 percent and Discord is muted, while Safari stays at 100 percent">
</p>

<p align="center"><sub>The menu, rendered by the app itself with example devices and apps.</sub></p>

macOS has one volume for everything. If the call is too loud and the video next to it is too quiet, the volume keys change both. Mixfox adds the missing mixer to the menu bar: every app that plays sound gets its own slider and a mute button.

## Install

```sh
brew install --cask enricofranke/tap/mixfox
```

Or [download Mixfox.zip](https://github.com/enricofranke/mixfox/releases/latest/download/Mixfox.zip), unpack it and move `Mixfox.app` to your Applications folder. The app is signed with a Developer ID and notarized by Apple, and it runs on Apple silicon and Intel.

Then:

1. Start Mixfox. A slider icon appears in the menu bar.
2. macOS asks whether Mixfox may record system audio. Allow it: that permission is what lets one app change the volume of another. Mixfox records nothing and stores nothing.
3. Open the menu and drag the slider of the app that is too loud.

If the menu bar is full and the icon ends up hidden behind the notch, open Mixfox again (Spotlight, Finder or `open -a Mixfox`): while it is running, that shows the same mixer as a small window.

To remove it, quit Mixfox and move `Mixfox.app` to the Trash, or run `brew uninstall --cask mixfox`. Nothing else was installed.

## What it does

- **A slider for every app.** Every app that plays sound shows up with its own volume and a mute button.
- **Devices in the same menu.** Switch the output and input device and set their volume.
- **Remembers your levels.** The volume you set for an app is applied again the next time it plays.
- **No audio driver.** Nothing is installed into the system, and no virtual device appears. Your output device stays what it is.
- **Fails safe.** If Mixfox quits or crashes, every app is back at its normal volume right away.
- **Small and open.** About 1,500 lines of Swift, no dependencies, MIT license.
- **English and German.** The app follows the language of your Mac.

## Requirements

macOS 14.2 or later. Developed and tested on macOS 26 on Apple silicon. The download also contains an Intel build, which is untested.

## How it works

Mixfox uses Core Audio process taps, which macOS has had since 14.2. Older volume mixers install a virtual audio device and route all sound through it; taps make that unnecessary.

```mermaid
flowchart LR
    zoom["Zoom<br>turned down"] --> tap["Process tap<br>mutes Zoom's own output"]
    tap --> gain["Mixfox<br>scales it to your level"]
    gain --> out["Your output device"]
    safari["Safari<br>at 100%"] -- not tapped --> out
```

For every app you turn down, Mixfox:

1. creates a tap on the app's audio processes. The tap mutes the app's own output, but only while someone is reading it.
2. creates a private aggregate device made of the app's output device plus that tap.
3. copies the tapped audio to the output device on the audio thread, multiplied by the gain from the slider.

Apps at 100% are not touched at all. Helper processes, such as a browser's audio service or the hosts a call app starts, count towards the app that owns them. Two minutes after an app goes quiet its tap is removed again, so the Mac can still go to sleep on its own.

## Good to know

- While an app is turned down, macOS shows its audio recording indicator. That is the tap.
- An app you turned down plays about one audio buffer later than it otherwise would.
- The sliders only turn apps down. There is no boost above 100%.
- A browser counts as one app, so all of its tabs share one slider.
- When a turned-down app starts playing after more than two minutes of silence, a brief moment can come through at full volume before the tap is back.
- Mixfox uses two private macOS calls: one to check the audio permission, one to find the app a helper process belongs to. That rules out the Mac App Store.
- Not tested on Intel Macs. Bluetooth headsets in call mode (mono output) are handled in the code but untested.

More questions are answered on the [website](https://mixfox.enricofranke.com/#faq).

## Development

Build it yourself with Xcode installed; it takes about a minute:

```sh
git clone https://github.com/enricofranke/mixfox.git
cd mixfox
./build.sh install
```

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

Three modes help when changing the code. None of them needs your ears or your screen:

```sh
# Tap one process, play it back at half volume, write what the audio thread saw
open -n -W build/Mixfox.app --args --selftest <pid> /tmp/report.txt

# Render the menu to a PNG without touching any audio ("demo" uses made-up devices and apps)
open -g -n -W build/Mixfox.app --args --snapshot /tmp/menu.png demo

# Render the frames of the demo animation above
open -g -n -W build/Mixfox.app --args --snapshot-frames /tmp/frames
```

The running app logs when taps start and stop to `~/Library/Logs/Mixfox.log`.

| Script | What it does |
| --- | --- |
| `tools/make-demo.sh` | Renders the screenshots and the animation in this README and on the website |
| `tools/make-icon.swift` | Draws the app icon |
| `tools/release.sh` | Makes the download: a universal build, signed with a Developer ID and notarized |

The website in `site/` is plain HTML and CSS, served by Cloudflare; `npx wrangler deploy` publishes it.

## Contributing

Issues and pull requests are welcome. For larger changes please open an issue first, so we can agree on the direction before you spend time on it.

## Author

Made by [Enrico Franke](https://enricofranke.com/en/). I'm a founder from the Lake Constance region and I build software products. When a tool I need doesn't exist the way I want it, I build it and put it online. More of my open source is listed on [enricofranke.com](https://enricofranke.com/en/#opensource).

## License

[MIT](LICENSE)
