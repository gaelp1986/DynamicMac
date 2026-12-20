# DynamicMac

A Dynamic Island for the Mac notch, written in Swift. On Macs without a notch it sits at the top of the screen instead.

For people who don't want to pay for [Canopy](https://getcanopy.pro/) :)

*Not affiliated with Canopy.*

- **Now Playing:** whatever Control Center shows, from Music and Spotify to videos in Safari, Chrome, Arc or Firefox: cover art, play/pause/skip and a draggable progress bar, with bars colored from the cover
- **Timer:** presets from 1 to 60 minutes, with the countdown beside the notch
- **Battery:** percentage, plus an alert when you connect or disconnect the charger

Macs without a notch have not been tested on real setups yet. Reports are welcome.

## Build and run

Needs macOS 14 or later and Apple's command line tools (`xcode-select --install`). Xcode is not required.

    ./build.sh --run

Hover over the notch to open it. Quit and Launch at Login are in the capsule icon in the menu bar. No permissions are needed.

### How Now Playing works

Since macOS 15.4, apps can no longer read what's playing from the private MediaRemote framework, but Apple's own `/usr/bin/perl` still can. So DynamicMac starts one `perl` process that loads a small library from the app (`Helper/NowPlaying.m`). It tells DynamicMac about each change as a line of JSON and takes play, pause, skip and seek commands back. It sleeps between changes, uses no CPU while idle and about 15 MB of memory, and quits with DynamicMac. The idea comes from [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter). If a macOS update closes this gap, the island says Now Playing is unavailable.

## Code

Everything is in `Sources/DynamicMac`:

- `IslandController.swift`: window position, hover, click-through
- `IslandModel.swift`: what is showing, sizes and animations
- `IslandView.swift`: all the UI
- `Cover.swift`: cover art and its colors
- `MusicService`, `CountdownService`, `BatteryService`: data sources
- `NowPlayingHelper.swift` and `Helper/NowPlaying.m`: the Now Playing helper

## Contributing

Issues and pull requests are welcome. To work on the UI with sample content, quit the running copy first:

    DYNAMICMAC_DEMO=expanded build/DynamicMac.app/Contents/MacOS/DynamicMac   # or =compact

SwiftUI's `@State` needs a plugin that the command line tools may lack, so shared state lives in the services to keep the project building without Xcode.

## License

[MIT](LICENSE)
